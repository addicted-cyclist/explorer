# frozen_string_literal: true

require "test_helper"

# Unit tests for the climb detector (app/services/climbs/detector.rb,
# technote.CLIMBS-RATING.md §3.2). Tracks are synthesised by walking a
# piecewise-linear elevation profile northward — 1° of latitude is a fixed
# 111,320 m, so ground distances in the assertions stay exact.
class Climbs::DetectorTest < ActiveSupport::TestCase
  M_PER_DEG = 111_320.0
  START_ELE = 100.0

  # [length_m, grade_pct] pairs -> [lon, lat, ele] triplets sampled every
  # 10 m (the detector's resample step, so each sample lands on its own
  # grid point).
  def track_from_segments(segments, step: 10)
    points = []
    distance = 0.0
    elevation = START_ELE
    segments.each do |length_m, grade|
      (length_m / step).to_i.times do
        distance += step
        elevation += step * grade / 100.0
        points << [ 8.0, 47.0 + distance / M_PER_DEG, elevation.round(2) ]
      end
    end
    points
  end

  test "detects a single sustained climb with correct statistics" do
    # 1 km flat, 3 km at 8% (+240 m), 1 km flat.
    points = track_from_segments([ [ 1000, 0.0 ], [ 3000, 8.0 ], [ 1000, 0.0 ] ])

    climbs = Climbs::Detector.detect(points)

    assert_equal 1, climbs.size
    climb = climbs.first
    assert_equal "Climb 1", climb[:name]
    # The refined start sits on the valley bottom, the end on the summit.
    assert_in_delta 1.0, climb[:start_distance], 0.15
    assert_in_delta 4.0, climb[:end_distance], 0.15
    assert_in_delta 3.0, climb[:length], 0.3
    assert_in_delta START_ELE, climb[:start_elevation], 1.0
    assert_in_delta 340.0, climb[:peak_elevation], 1.0
    assert_in_delta 240.0, climb[:elevation_gain], 5.0
    assert_in_delta 8.0, climb[:average_gradient], 0.4
    assert_operator climb[:maximum_gradient], :>=, climb[:average_gradient]
    # Start and end elevations of every segment are monotonic here, and
    # each segment covers exactly length/count kilometres.
    segments = climb[:profile_data]["segments"]
    assert_equal [ [ 3.0.ceil, 5 ].max, 15 ].min, segments.size
    segment_length = climb[:length] / segments.size
    segments.each do |segment|
      assert_in_delta segment_length, segment["end_distance_km"] - segment["start_distance_km"], 0.02
    end
    assert_in_delta START_ELE, segments.first["start_elevation_m"], 1.0
  end

  test "categorizes steeper climbs higher at equal gain" do
    gentle = track_from_segments([ [ 1000, 0.0 ], [ 3000, 5.0 ], [ 1000, 0.0 ] ])
    steep = track_from_segments([ [ 1000, 0.0 ], [ 3000, 11.0 ], [ 1000, 0.0 ] ])
    big = track_from_segments([ [ 1000, 0.0 ], [ 10_000, 9.0 ], [ 1000, 0.0 ] ])

    # The score (net gain × steepness factor) orders a punchy ramp above a
    # gentle grind with identical metres climbed, and a long high-mountain
    # ascent reaches the top category.
    assert_operator RouteClimb.climb_score(330, 11.0), :>, RouteClimb.climb_score(330, 5.0)
    assert_equal "CAT 4", Climbs::Detector.detect(gentle).first[:category]
    assert_equal "CAT 3", Climbs::Detector.detect(steep).first[:category]
    assert_equal "CAT 1", Climbs::Detector.detect(big).first[:category]
  end

  test "merges climbs separated by a short descent into one" do
    # 2 km at 6%, 150 m descent, 2 km at 7% — one continuous mountain.
    points = track_from_segments(
      [ [ 1000, 0.0 ], [ 2000, 6.0 ], [ 150, -4.0 ], [ 2000, 7.0 ], [ 1000, 0.0 ] ]
    )

    climbs = Climbs::Detector.detect(points)

    assert_equal 1, climbs.size
    climb = climbs.first
    # Gain keeps the dip honest: +120 - 6 + 140.
    assert_in_delta 254.0, climb[:elevation_gain], 6.0
    assert_operator climb[:length], :>, 3.5
  end

  test "keeps two climbs apart across a long valley" do
    # 800 m of flat between two 2 km climbs: beyond the 200 m merge gap.
    points = track_from_segments(
      [ [ 1000, 0.0 ], [ 2000, 7.0 ], [ 800, 0.0 ], [ 2000, 7.0 ], [ 1000, 0.0 ] ]
    )

    climbs = Climbs::Detector.detect(points)

    assert_equal 2, climbs.size
    assert_operator climbs[0][:end_distance], :<, climbs[1][:start_distance]
    assert_equal [ "Climb 1", "Climb 2" ], climbs.map { |climb| climb[:name] }
  end

  test "filters out short and low-gain bumps" do
    # 300 m at 10% (below the 500 m length floor)...
    short = track_from_segments([ [ 1000, 0.0 ], [ 300, 10.0 ], [ 1000, 0.0 ] ])
    assert_empty Climbs::Detector.detect(short)

    # ...and 4 km at 0.2% (+8 m, below the 10 m gain floor).
    flat = track_from_segments([ [ 1000, 0.0 ], [ 4000, 0.2 ], [ 1000, 0.0 ] ])
    assert_empty Climbs::Detector.detect(flat)
  end

  test "ignores an entirely flat track" do
    points = track_from_segments([ [ 5000, 0.0 ] ])

    assert_empty Climbs::Detector.detect(points)
  end

  test "survives single-point elevation spikes" do
    points = track_from_segments([ [ 1000, 0.0 ], [ 3000, 8.0 ], [ 1000, 0.0 ] ])
    spiked = points.dup
    spiked[120] = [ spiked[120][0], spiked[120][1], spiked[120][2] + 500 ]

    climbs = Climbs::Detector.detect(spiked)

    assert_equal 1, climbs.size
    assert_in_delta 240.0, climbs.first[:elevation_gain], 6.0
  end

  test "bridges a sustained run of garbage elevation readings" do
    # A tunnel: 30 consecutive points (~300 m) shot 400 m into the sky. No
    # single-point spike and no 50 m median can undo a run this long — the
    # trend-outlier pass must flatten it back into the surrounding slope.
    points = track_from_segments([ [ 1000, 0.0 ], [ 3000, 8.0 ], [ 1000, 0.0 ] ])
    points[120..149].each do |point|
      point[2] += 400
    end

    climbs = Climbs::Detector.detect(points)

    assert_equal 1, climbs.size
    climb = climbs.first
    assert_in_delta 240.0, climb[:elevation_gain], 12.0
    assert_operator climb[:maximum_gradient], :<, 45.0
  end

  test "returns empty for tracks without usable data" do
    assert_empty Climbs::Detector.detect([])
    assert_empty Climbs::Detector.detect([ [ 8.0, 47.0, 100.0 ] ])
    assert_empty Climbs::Detector.detect([ [ 8.0, 47.0, nil ], [ 8.0001, 47.0, nil ] ])
    # Parked device: no ground distance, nothing to analyse.
    assert_empty Climbs::Detector.detect(Array.new(50) { [ 8.0, 47.0, 100.0 ] })
  end

  test "gradient categories follow the documented thresholds" do
    assert_equal "gentle", Climbs::Detector.gradient_category(4.9)
    assert_equal "moderate", Climbs::Detector.gradient_category(5.0)
    assert_equal "moderate", Climbs::Detector.gradient_category(10.0)
    assert_equal "steep", Climbs::Detector.gradient_category(10.1)
    assert_equal "descent", Climbs::Detector.gradient_category(-2.0)
  end

  test "detect wraps failures in its own error type" do
    error = assert_raises(Climbs::Detector::Error) do
      Climbs::Detector.detect(nil)
    end

    assert_match(/climb detection failed/, error.message)
  end
end
