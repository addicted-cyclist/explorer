# frozen_string_literal: true

module Climbs
  # Climb detection (technote.CLIMBS-RATING.md §3.2): finds the significant
  # uphill segments of a track and computes every statistic the detail
  # page's climb cards render. Runs once per GPX (upload / re-parse), never
  # on page requests — Route#replace_climbs_from persists the result.
  #
  # Pipeline (all thresholds are module constants, i.e. configurable):
  #   1. Prepare — drop points without elevation, remove single-point
  #      elevation spikes, apply a distance-based moving median
  #      (SMOOTHING_WINDOW_M) to kill GPS/barometric noise, then resample
  #      the profile at regular RESAMPLE_STEP_M intervals.
  #   2. Detect — a rolling gradient over GRADIENT_WINDOW_M marks sustained
  #      uphill at >= MIN_UPHILL_GRADIENT; runs separated by <=
  #      MAX_MERGE_GAP_M of flat/descent merge into one climb; the region
  #      ends are then refined to the local elevation minimum/maximum.
  #   3. Filter — keep climbs strictly longer than MIN_CLIMB_LENGTH_M with
  #      a net gain of at least MIN_CLIMB_GAIN_M (noise filters).
  #   4. Stats — start distance, length, start/peak elevation, net gain,
  #      average and maximum (GRADIENT_WINDOW_M rolling) gradients.
  #   5. Segments — the card chart's equal-length gradient breakdown
  #      (Segment Count = min(15, max(5, ceil(length_km)))).
  #
  # Road-surface data (§3.2 step 5) is not present in any GPX this app
  # ingests today, so paved_percentage stays nil and the card renders
  # "Unknown" — the hook exists so a surface source can populate it later
  # without touching the view contract.
  class Detector
    class Error < StandardError; end

    # ---- step 1: preparation ------------------------------------------------
    RESAMPLE_STEP_M = 10.0          # profile grid resolution
    SMOOTHING_WINDOW_M = 50.0       # moving-median half-window either side
    SPIKE_DROP_M = 100.0            # a point this far off BOTH neighbours is a spike
    # Outlier pass: a point is sensor garbage (tunnel, multipath) when it
    # sits farther than ELEVATION_OUTLIER_M from its neighbourhood's median
    # elevation (median over ±TREND_HALF_WINDOW_M of ground distance) or
    # when the ~50 m rolling gradient through it exceeds GRADIENT_CEILING —
    # steeper than the steepest recorded road (~35%). The pass runs BEFORE
    # the median smoothing and on the raw series (repairing first means the
    # narrow median never sees a 400 m discontinuity to smear), and iterates
    # a bounded number of times so a garbage pocket dissolves from its edges
    # even when its own interior reads flat. The trend window must stay
    # comfortably wider than any real bad run (a 1 km trend tolerates ~500 m
    # of garbage), and monotone terrain never deviates far from its own
    # median (a 15% gorge road stays under ~40 m), so real climbs, descents
    # and terraces — short 30-40% ramps included — pass untouched.
    TREND_HALF_WINDOW_M = 500.0
    ELEVATION_OUTLIER_M = 50.0
    GRADIENT_CEILING = 45.0
    MAX_OUTLIER_PASSES = 4

    # ---- step 2: detection ---------------------------------------------------
    GRADIENT_WINDOW_M = 50.0        # rolling window behind every gradient
    MIN_UPHILL_GRADIENT = 0.5       # sustained positive gradient threshold (%)
    MAX_MERGE_GAP_M = 200.0         # flats/descents up to this merge climbs
    REFINE_WINDOW_M = 200.0         # local min/max search around run ends
    MIN_RUN_M = 20.0                # shorter runs are GPS fluctuation, dropped

    # ---- step 3: filters -----------------------------------------------------
    MIN_CLIMB_LENGTH_M = 500.0      # strictly greater than
    MIN_CLIMB_GAIN_M = 10.0         # at least

    # ---- step 5: card chart --------------------------------------------------
    MIN_SEGMENTS = 5
    MAX_SEGMENTS = 15

    class << self
      # Array of RouteClimb attribute hashes (everything but route_id) for
      # +points+ ([lon, lat, ele] triplets), ordered by start position.
      # Empty (not nil) when the track cannot yield climbs.
      def detect(points)
        profile = prepare(points)
        return [] if profile.nil?

        regions = climb_regions(profile)
        climbs = regions.filter_map { |range| build_climb(profile, range) }
        climbs.each_with_index { |climb, index| climb[:name] = "Climb #{index + 1}" }
        climbs
      rescue StandardError => e
        raise Error, "climb detection failed: #{e.class}: #{e.message}"
      end

      # Chart category for one segment's average gradient (technote §3.3:
      # gentle below 5%, moderate 5–10% inclusive, steep above 10%).
      def gradient_category(gradient_pct)
        return "descent" if gradient_pct.negative?
        return "gentle" if gradient_pct < 5.0
        return "moderate" if gradient_pct <= 10.0

        "steep"
      end

      private

      # ---- step 1: prepare -----------------------------------------------------

      # The processed elevation profile: { elevations:, total_m: } with the
      # elevations on a uniform RESAMPLE_STEP_M distance grid — or nil when
      # the track has nothing to analyse (fewer than two elevated points,
      # or no ground distance at all).
      def prepare(points)
        elevated = points.select { |point| !point[2].nil? }
        return nil if elevated.size < 2

        distances = cumulative_distances(elevated)
        total = distances.last
        return nil if total <= 0

        elevations = remove_spikes(elevated.map { |point| point[2].to_f })
        elevations = remove_elevation_outliers(elevations, distances)
        elevations = moving_median(elevations, distances)
        resample(distances, elevations, total)
      end

      # Cumulative ground distance (m) per point — the haversine math the
      # map geometry already uses, so every feature agrees on track length.
      def cumulative_distances(points)
        distances = [ 0.0 ]
        points.each_cons(2).with_index do |(from, to), i|
          distances << distances[i] + Map::TrackGeometry.haversine_m(
            [ from[0], from[1] ], [ to[0], to[1] ]
          )
        end
        distances
      end

      # Replace points that jump far off BOTH neighbours (and whose
      # neighbours agree with each other) with the neighbours' mean — the
      # classic single-point GPS altitude spike. Repeats until stable,
      # bounded, so a pathological file cannot spin.
      def remove_spikes(elevations)
        passes = 0
        loop do
          changed = false
          (1...(elevations.size - 1)).each do |i|
            previous, value, following = elevations[i - 1], elevations[i], elevations[i + 1]
            next unless (value - previous).abs > SPIKE_DROP_M &&
                        (value - following).abs > SPIKE_DROP_M &&
                        (following - previous).abs <= SPIKE_DROP_M

            elevations[i] = (previous + following) / 2.0
            changed = true
          end
          passes += 1
          break unless changed && passes < 10
        end
        elevations
      end

      # Distance-based moving median: each point's elevation becomes the
      # median of the elevations within SMOOTHING_WINDOW_M / 2 of ground
      # distance (technote §3.2 step 1). A median — unlike a mean — keeps
      # real ledges and switchback terraces intact while flattening
      # symmetric jitter. Binary-searched window bounds keep it
      # O(n log n) on dense tracks.
      def moving_median(elevations, distances)
        half = SMOOTHING_WINDOW_M / 2.0
        elevations.each_index.map do |i|
          low = distances.bsearch_index { |distance| distance >= distances[i] - half } || 0
          high = distances.bsearch_index { |distance| distance > distances[i] + half } || elevations.size
          window = elevations[low...high].sort
          middle = window.size / 2
          window.size.odd? ? window[middle] : (window[middle - 1] + window[middle]) / 2.0
        end
      end

      # Linear interpolation of the median-filtered series onto a uniform
      # RESAMPLE_STEP_M distance grid — every later computation walks this.
      def resample(distances, elevations, total_m)
        count = (total_m / RESAMPLE_STEP_M).floor + 1
        elevations_grid = Array.new(count) do |k|
          target = [ k * RESAMPLE_STEP_M, total_m ].min
          elevation_at(distances, elevations, target)
        end
        { elevations: elevations_grid, total_m: total_m }
      end

      # Elevation at +target+ metres along the track, linearly interpolated
      # between the surrounding raw points.
      def elevation_at(distances, elevations, target)
        return elevations.last if target >= distances.last

        index = distances.bsearch_index { |distance| distance >= target } || distances.size - 1
        return elevations[index] if index.zero? || distances[index] == target

        from_d, to_d = distances[index - 1], distances[index]
        from_e, to_e = elevations[index - 1], elevations[index]
        from_e + (to_e - from_e) * (target - from_d) / (to_d - from_d)
      end

      # Flatten garbage by iterated flag-and-bridge (see the pass constants
      # above): each round flags outlier points, bridges flagged runs
      # linearly between their nearest sane neighbours, and repeats — the
      # trend grows cleaner every round, so pockets and their smears
      # dissolve within a few bounded passes.
      def remove_elevation_outliers(elevations, distances)
        passes = 0
        loop do
          bad = outlier_flags(elevations, distances)
          break if bad.none? || (passes += 1) > MAX_OUTLIER_PASSES

          run_start = nil
          bad.each_with_index do |is_bad, k|
            if is_bad
              run_start ||= k
            elsif run_start
              bridge_run(elevations, run_start, k - 1)
              run_start = nil
            end
          end
          bridge_run(elevations, run_start, elevations.size - 1) if run_start
        end
        elevations
      end

      # A raw point is garbage when it deviates from the wide median trend
      # (catches sustained bad runs) or when the ~50 m rolling gradient
      # through it is physically impossible (catches short spikes the
      # robust trend tolerates).
      def outlier_flags(elevations, distances)
        elevations.each_index.map do |i|
          trend_outlier?(elevations, distances, i) || gradient_outlier?(elevations, distances, i)
        end
      end

      def trend_outlier?(elevations, distances, i)
        low = distances.bsearch_index { |distance| distance >= distances[i] - TREND_HALF_WINDOW_M } || 0
        high = distances.bsearch_index { |distance| distance > distances[i] + TREND_HALF_WINDOW_M } || elevations.size
        window = elevations[low...high].sort
        middle = window.size / 2
        trend = window.size.odd? ? window[middle] : (window[middle - 1] + window[middle]) / 2.0
        (elevations[i] - trend).abs > ELEVATION_OUTLIER_M
      end

      def gradient_outlier?(elevations, distances, i)
        half = GRADIENT_WINDOW_M / 2
        low = distances.bsearch_index { |distance| distance >= distances[i] - half } || 0
        high = distances.bsearch_index { |distance| distance > distances[i] + half } || elevations.size
        metres = distances[high - 1] - distances[low]
        return false if metres <= 0

        ((elevations[high - 1] - elevations[low]) / metres * 100).abs > GRADIENT_CEILING
      end

      # Replace elevations[from..to] with the straight line between the
      # nearest sane neighbours (a run touching the track end flat-lines
      # from the one sane side it has; a track that is garbage throughout
      # stays as-is — nothing sane exists to bridge to).
      def bridge_run(elevations, from, to)
        left = from.positive? ? elevations[from - 1] : nil
        right = to < elevations.size - 1 ? elevations[to + 1] : nil
        if left && right
          (from..to).each do |k|
            share = (k - from + 1.0) / (to - from + 2.0)
            elevations[k] = left + (right - left) * share
          end
        elsif left || right
          value = left || right
          (from..to).each { |k| elevations[k] = value }
        end
      end

      # ---- step 2: detect --------------------------------------------------------

      # Rolling gradient (%) at grid index +k+: elevation change across
      # GRADIENT_WINDOW_M centred on the index (clamped at the array
      # edges), nil where no positive window fits.
      def gradients(profile)
        elevations = profile[:elevations]
        span = gradient_span
        elevations.each_index.map do |k|
          from = [ k - span, 0 ].max
          to = [ k + span, elevations.size - 1 ].min
          metres = (to - from) * RESAMPLE_STEP_M
          next nil if metres.zero?

          (elevations[to] - elevations[from]) / metres * 100
        end
      end

      # Half-window in grid points for a GRADIENT_WINDOW_M rolling span.
      def gradient_span
        [ (GRADIENT_WINDOW_M / RESAMPLE_STEP_M).round / 2, 1 ].max
      end

      # Consecutive uphill runs as [first_index, last_index] pairs — a run
      # breaks as soon as the rolling gradient dips under the threshold
      # (or becomes undefined at the array edges). Runs shorter than
      # MIN_RUN_M never satisfied the "sustained" condition and are
      # dropped as fluctuation noise before merging.
      def uphill_runs(profile)
        runs = []
        run_start = nil
        gradients(profile).each_with_index do |gradient, k|
          uphill = !gradient.nil? && gradient >= MIN_UPHILL_GRADIENT
          if uphill && run_start.nil?
            run_start = k
          elsif !uphill && run_start
            runs << [ run_start, k - 1 ]
            run_start = nil
          end
        end
        runs << [ run_start, profile[:elevations].size - 1 ] if run_start
        runs.reject { |from, to| (to - from) * RESAMPLE_STEP_M < MIN_RUN_M }
      end

      # Merge runs separated by <= MAX_MERGE_GAP_M of flat/descent
      # (technote §3.2: "avoid splitting a single climb into multiple
      # smaller climbs"). Runs in order, so one fold suffices; merges
      # cascade because each comparison sees the already-extended region.
      def climb_regions(profile)
        runs = uphill_runs(profile)
        merged = []
        runs.each do |run|
          previous = merged.last
          if previous && (run[0] - previous[1]) * RESAMPLE_STEP_M <= MAX_MERGE_GAP_M
            previous[1] = run[1]
          else
            merged << run.dup
          end
        end
        merged
      end

      # ---- steps 2b/3/4: refine, filter, build -----------------------------------

      # One RouteClimb attribute hash from a merged uphill region, or nil
      # when the region fails the §3.2 step 3 filters.
      def build_climb(profile, region)
        elevations = profile[:elevations]
        last_index = elevations.size - 1
        back = (REFINE_WINDOW_M / RESAMPLE_STEP_M).round
        # Refine the ends to the local elevation minimum/maximum (§3.2).
        # The start searches back from where the gradient turned positive —
        # ties prefer the point nearest the run, so a perfectly flat
        # approach cannot drag the start the whole window away. The end is
        # the summit: the first occurrence of the region's maximum (ties
        # again prefer the earliest, so a flat summit ridge ends the climb
        # where it is first reached, not wherever the window runs out).
        search_from = (region[0] - back).clamp(0, last_index)
        from = (search_from..region[0]).min_by { |k| [ elevations[k], -k ] }
        search_to = (region[1] + back).clamp(0, last_index)
        to = (region[0]..search_to).max_by { |k| [ elevations[k], -k ] }

        length_m = (to - from) * RESAMPLE_STEP_M
        gain_m = elevations[to] - elevations[from]
        return nil unless length_m > MIN_CLIMB_LENGTH_M && gain_m >= MIN_CLIMB_GAIN_M

        start_m = from * RESAMPLE_STEP_M
        length_km = length_m / 1000.0
        average_gradient = gain_m / length_m * 100

        {
          category: RouteClimb.categorize(gain_m, average_gradient),
          start_distance: (start_m / 1000.0).round(2),
          end_distance: (to * RESAMPLE_STEP_M / 1000.0).round(2),
          length: length_km.round(2),
          start_elevation: elevations[from].round(1),
          peak_elevation: elevations[from..to].max.round(1),
          elevation_gain: gain_m.round(1),
          average_gradient: average_gradient.round(2),
          # Barometric re-zeroing (a datum step that persists for the rest of
          # the track) survives every local filter — bridging its jump would
          # itself draw an impossible ramp. The card therefore never claims a
          # gradient beyond the physical ceiling: real pitches (≤ ~35% roads)
          # pass through untouched, corrupt ramps are bounded.
          maximum_gradient: max_gradient(elevations, from, to).round(2)
                                                              .clamp(0.0, GRADIENT_CEILING),
          paved_percentage: nil, # §3.2 step 5: no surface source yet → "Unknown"
          profile_data: { "segments" => gradient_segments(elevations, from, to, length_m) }
        }
      end

      # Maximum rolling gradient inside the climb (§3.2 step 4: 50 m
      # window). Falls back to the overall gradient when the climb is
      # shorter than one full window.
      def max_gradient(elevations, from, to)
        span = gradient_span
        best = nil
        (from..(to - span)).each do |k|
          gradient = (elevations[k + span] - elevations[k]) / (span * RESAMPLE_STEP_M) * 100
          best = gradient if best.nil? || gradient > best
        end
        return best unless best.nil?

        metres = (to - from) * RESAMPLE_STEP_M
        metres.positive? ? (elevations[to] - elevations[from]) / metres * 100 : 0.0
      end

      # ---- step 5: equal-length gradient segments (card chart) -------------------

      # Segment Count = min(15, max(5, ceil(length_km))); every segment
      # covers exactly the same horizontal distance, and its gradient is
      # the elevation delta across its span (smoothed profile values at
      # the boundaries, per technote §3.3).
      def gradient_segments(elevations, from, to, length_m)
        count = [ [ (length_m / 1000.0).ceil, MIN_SEGMENTS ].max, MAX_SEGMENTS ].min
        segment_m = length_m / count
        base_m = from * RESAMPLE_STEP_M

        count.times.map do |i|
          start_m = base_m + segment_m * i
          end_m = start_m + segment_m
          start_ele = elevation_on_grid(elevations, start_m)
          end_ele = elevation_on_grid(elevations, end_m)
          gradient = (end_ele - start_ele) / segment_m * 100
          {
            "start_distance_km" => (start_m / 1000.0).round(2),
            "end_distance_km" => (end_m / 1000.0).round(2),
            "start_elevation_m" => start_ele.round(1),
            "end_elevation_m" => end_ele.round(1),
            "gradient" => gradient.round(1),
            "category" => gradient_category(gradient)
          }
        end
      end

      # Elevation at an arbitrary point of the uniform resampled grid
      # (interpolated between the two surrounding grid values).
      def elevation_on_grid(elevations, metres)
        position = metres / RESAMPLE_STEP_M
        low = position.floor.clamp(0, elevations.size - 1)
        high = (low + 1).clamp(0, elevations.size - 1)
        return elevations[low] if low == high

        elevations[low] + (elevations[high] - elevations[low]) * (position - low)
      end
    end
  end
end
