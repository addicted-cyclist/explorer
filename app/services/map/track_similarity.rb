# frozen_string_literal: true

module Map
  # Track-shape similarity behind review sharing between saved copies of one
  # route (config/initializers/route_similarity.rb): a route belongs to its
  # review family — and shows the family's reviews — as long as its track
  # stays within the similarity coefficient of the family's founding track.
  #
  # Metric: the fraction of the SHORTER track's length that lies within the
  # tolerance distance of the other track — the better of the two directed
  # coverages. Riders routinely reshape only a route's start/finish lead-in
  # (everyone starts and finishes at their own home), so:
  #   * a copy that adds its own home legs around the founding loop keeps
  #     the family — the founding track is fully covered by the copy;
  #   * a copy that strips the founder's lead-in legs keeps it too — the
  #     copy is fully covered by the founding track;
  #   * a mid-ride reroute beyond the coefficient drops BOTH directed
  #     coverages and the route leaves the family.
  # Taking the better (not the worse) direction is deliberate: the test
  # guards against "a different ride", not against "a longer or shorter ride
  # around the same core".
  class TrackSimilarity
    # Both lines are probed at a fixed ground spacing, small next to the
    # tolerance, so a covered probe means the underlying ride segment is
    # covered — independent of how coarsely each stored line happens to be
    # downsampled (map_geometry caps at 400 points, i.e. up to ~150 m vertex
    # spacing on a 60 km ride).
    SAMPLE_SPACING_M = 25.0
    # Probe budget per line: longer rides stretch the spacing instead of
    # growing the cost (the per-probe lookup is a coarse-grid hit test).
    MAX_SAMPLES = 2_000

    class << self
      # Similarity in 0..1: the better directed coverage of the two lines.
      # Unusable input (fewer than two points on either line) returns nil —
      # callers pick the fallback policy (Route keeps the family on nil).
      def similarity(line_a, line_b)
        probes_a = sample_points(line_a)
        probes_b = sample_points(line_b)
        return if probes_a.nil? || probes_b.nil?

        [
          directed_coverage(probes_a, probes_b),
          directed_coverage(probes_b, probes_a)
        ].max
      end

      # The review-family membership test: at least the configured
      # coefficient of the shorter track lies within the tolerance of the
      # other one.
      def similar?(line_a, line_b)
        value = similarity(line_a, line_b)
        !value.nil? && value >= Rails.application.config.x.route_similarity[:coefficient]
      end

      private

      # Fraction of +probes+ (evenly spaced along one line) that sit within
      # the tolerance distance of the other line's sampled points.
      def directed_coverage(probes, targets)
        grid = ProbeGrid.new(targets, cell_m: Rails.application.config.x.route_similarity[:tolerance_m])
        covered = probes.count { |probe| grid.within?(probe) }
        covered / probes.size.to_f
      end

      # Evenly spaced [lon, lat] probes along +line+ every SAMPLE_SPACING_M
      # of ground distance (stretched past MAX_SAMPLES points), so coverage
      # is a length fraction regardless of how coarsely each stored line is
      # downsampled. Nil for lines with fewer than two points — nothing to
      # measure.
      def sample_points(line)
        return if line.blank? || line.size < 2

        points = line.map { |point| [ point[0].to_f, point[1].to_f ] }
        cumulative = Map::TrackGeometry.cumulative_distance_m(points)
        total = cumulative.last
        return points if total <= 0 # degenerate: coincident points

        spacing = [ SAMPLE_SPACING_M, total / (MAX_SAMPLES - 1) ].max
        count = (total / spacing).floor + 1
        (0...count).map do |index|
          point_at_distance(points, cumulative, [ index * spacing, total ].min)
        end
      end

      # The interpolated point +distance+ metres along the line: bsearch the
      # cumulative distances, then lerp inside the containing segment.
      def point_at_distance(points, cumulative, distance)
        index = cumulative.bsearch_index { |value| value >= distance } || (points.size - 1)
        return points[index] if index.zero?

        from_value = cumulative[index - 1]
        span = cumulative[index] - from_value
        return points[index] if span <= 0 # duplicate coordinates under the probe

        fraction = (distance - from_value) / span
        from, to = points[index - 1], points[index]
        [ from[0] + (to[0] - from[0]) * fraction, from[1] + (to[1] - from[1]) * fraction ]
      end
    end

    # Coarse bucket index over one line's sampled points: each probe
    # inspects a 3x3 cell neighbourhood (cell edge = the tolerance) instead
    # of every point, keeping the coverage check near-linear in practice.
    # Points are compared in local projected metres; a track is assumed
    # continuous in longitude (antimeridian-crossing rides are out of
    # scope, as everywhere else in the app's geometry math).
    class ProbeGrid
      DEG = Math::PI / 180.0
      EARTH_RADIUS_M = 6_371_000.0

      def initialize(points, cell_m:)
        @cell_m = cell_m
        # Equirectangular anchor: scaling longitudes by cos(mean latitude)
        # keeps the metres-per-degree conversion honest across the line's
        # lat span (residual error is a fraction of a percent at ride
        # scales — noise next to the tolerance).
        @anchor_lat = points.sum { |_lon, lat| lat } / points.size
        @buckets = Hash.new { |hash, key| hash[key] = [] }
        points.each { |point| @buckets[cell_key(point)] << project(point) }
      end

      # True when +probe+ ([lon, lat]) sits within the tolerance of at
      # least one indexed point.
      def within?(probe)
        x, y = project(probe)
        cell_x = (x / @cell_m).floor
        cell_y = (y / @cell_m).floor
        (-1..1).each do |dx|
          (-1..1).each do |dy|
            @buckets[[ cell_x + dx, cell_y + dy ]].each do |point_x, point_y|
              return true if (point_x - x)**2 + (point_y - y)**2 <= @cell_m**2
            end
          end
        end
        false
      end

      private

      # Local-metre projection: x east, y north (no longitude anchor — x is
      # only ever compared to other projected x values).
      def project(point)
        lon, lat = point
        x = lon * DEG * EARTH_RADIUS_M * Math.cos(@anchor_lat * DEG)
        y = lat * DEG * EARTH_RADIUS_M
        [ x, y ]
      end

      def cell_key(point)
        x, y = project(point)
        [ (x / @cell_m).floor, (y / @cell_m).floor ]
      end
    end
  end
end
