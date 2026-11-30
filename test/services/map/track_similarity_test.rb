# frozen_string_literal: true

require "test_helper"

# Track-shape similarity behind review sharing between saved copies of one
# route: the shorter track must lie within the tolerance of the other for at
# least the configured coefficient fraction of its length. The directed
# cases pin the start/finish lead-in contract — riders start and finish at
# their own home, so a reshaped lead-in must never split the family.
class Map::TrackSimilarityTest < ActiveSupport::TestCase
  # A straight northward line: +steps+ vertices 0.001° of latitude
  # (≈111 m) apart.
  def north_line(steps, lon: 8.0, lat: 47.0, step: 0.001)
    Array.new(steps) { |index| [ lon, lat + index * step ] }
  end

  test "identical lines are fully similar" do
    line = north_line(100)

    assert_in_delta 1.0, Map::TrackSimilarity.similarity(line, line), 0.001
    assert Map::TrackSimilarity.similar?(line, line)
  end

  test "disjoint lines share nothing" do
    line = north_line(100)

    assert_in_delta 0.0, Map::TrackSimilarity.similarity(line, north_line(100, lon: 8.1)), 0.001
    assert_not Map::TrackSimilarity.similar?(line, north_line(100, lon: 8.1))
  end

  test "a copy that adds its own home lead-in legs keeps the family" do
    founder = north_line(100)
    # The copy rides 30 steps to the founder's start and 30 past its
    # finish — the founding track is fully covered by the copy.
    home_legs = north_line(30, lat: 46.97) + founder + north_line(30, lat: 47.1)

    assert_operator Map::TrackSimilarity.similarity(founder, home_legs), :>=, 0.99
    assert Map::TrackSimilarity.similar?(founder, home_legs)
  end

  test "a copy that strips the founder's lead-in legs keeps the family" do
    founder = north_line(100)
    # The copy rides only the founder's core, skipping its first and last
    # 20 steps — the copy is fully covered by the founding track.
    core = north_line(60, lat: 47.02)

    assert_operator Map::TrackSimilarity.similarity(founder, core), :>=, 0.99
    assert Map::TrackSimilarity.similar?(founder, core)
  end

  test "riding the same roads in the opposite direction keeps the family" do
    founder = north_line(100)

    assert Map::TrackSimilarity.similar?(founder, founder.reverse)
  end

  test "truncating to the founding ride's core keeps the family (documented trade-off)" do
    founder = north_line(100)

    assert Map::TrackSimilarity.similar?(founder, north_line(50))
  end

  test "a mid-ride detour beyond the coefficient drops the family" do
    founder = north_line(100)
    # Steps 40..59 rerouted ~760 m east: ~20% of the ride off both tracks.
    detour = founder.each_with_index.map do |(lon, lat), index|
      index.between?(40, 59) ? [ lon + 0.01, lat ] : [ lon, lat ]
    end

    similarity = Map::TrackSimilarity.similarity(founder, detour)
    assert_operator similarity, :>, 0.7
    assert_operator similarity, :<, 0.9
    assert_not Map::TrackSimilarity.similar?(founder, detour)
  end

  test "GPS-level offsets stay inside the tolerance, road-level ones do not" do
    line = north_line(100)

    # ~8 m east: inside the 50 m tolerance.
    assert Map::TrackSimilarity.similar?(line, north_line(100, lon: 8.0001))
    # ~76 m east: outside it.
    assert_not Map::TrackSimilarity.similar?(line, north_line(100, lon: 8.001))
  end

  test "the configured tolerance drives the membership test" do
    line = north_line(100)
    offset = north_line(100, lon: 8.0001) # ~8 m east
    config = Rails.application.config.x
    original = config.route_similarity

    # The frozen boot config is swapped wholesale (never mutated) for a
    # tolerance tighter than the offset.
    config.route_similarity = { coefficient: 0.9, tolerance_m: 5.0 }
    assert_not Map::TrackSimilarity.similar?(line, offset)
  ensure
    config.route_similarity = original
  end

  test "lines too short to measure return nil" do
    assert_nil Map::TrackSimilarity.similarity([], north_line(100))
    assert_nil Map::TrackSimilarity.similarity([ [ 8.0, 47.0 ] ], north_line(100))
    assert_nil Map::TrackSimilarity.similarity(nil, nil)
  end
end
