# frozen_string_literal: true

require "test_helper"

# Persistence for the Route Planner (technote.ROUTE-DRAW.md §6.1/§9): the
# editor state becomes a first-class Route — stats/bounds/map-geometry/GPX
# recomputed server-side, RW/POI collections persisted separately, all in
# one transaction. The trust boundary (segment count + endpoint tolerance)
# is pinned here.
class Planner::RouteSaverTest < ActiveSupport::TestCase
  setup do
    @user = User.create!(valid_user_attributes)
  end

  # A small valid two-waypoint route: RW 49.41,8.71 → RW 49.42,8.72 with a
  # two-point geometry whose endpoints sit exactly on the RWs.
  def valid_state(overrides = {})
    {
      "title" => "Test drawn route",
      "profile" => "road",
      "loop" => false,
      "waypoints" => [ { "lat" => 49.4100, "lon" => 8.7100 }, { "lat" => 49.4200, "lon" => 8.7200 } ],
      "pois" => [],
      "segments" => [ { "points" => [ [ 8.7100, 49.4100, 110.0 ], [ 8.7200, 49.4200, 130.0 ] ], "time_s" => 600 } ]
    }.deep_merge(overrides)
  end

  test "persists a drawn route as a first-class library member" do
    route = Planner::RouteSaver.call(user: @user, route: nil, state: valid_state)

    assert route.persisted?
    assert_equal "drawn", route.source
    assert_equal "road", route.routing_profile
    assert_equal "road", route.sport_type
    assert_equal "Test drawn route", route.title
    # Stats recomputed from the geometry, never taken from the client.
    assert_in_delta 1327.0, route.distance * 1000, 2.0
    assert_in_delta 20.0, route.elevation_gain, 0.1
    assert_equal 600, route.duration
    assert_equal 110.0, route.min_elevation
    assert_equal 130.0, route.max_elevation
    assert_equal [ 8.71, 49.41, 8.72, 49.42 ], route.bounds_array
    # §9: calculated geometry + generated GPX both persisted.
    assert_equal 1, route.planner_geometry["segments"].size
    assert_equal "road", route.planner_geometry["profile"]
    assert route.gpx_file.attached?
    assert_equal "application/gpx+xml", route.gpx_file.content_type
    # RW/POI collections stay separate (§9); shaping points no longer exist
    # as a collection at all (§12).
    assert_equal 2, route.routing_waypoints.count
    assert_equal [ 49.41, 8.71 ], route.routing_waypoints.first.coordinates
  end

  test "stray shaping_points in the payload are ignored, never persisted (§12)" do
    state = valid_state(
      "shaping_points" => [
        { "segment_index" => 0, "position" => 0, "lat" => 49.4150, "lon" => 8.7150 }
      ]
    )

    route = Planner::RouteSaver.call(user: @user, route: nil, state: state)

    # The legacy key carries no meaning anymore: the save succeeds, the
    # route keeps exactly its plotted waypoints, and nothing hidden remains
    # that could phantom-reshape the geometry later.
    assert_equal 2, route.routing_waypoints.count
    assert_not route.respond_to?(:shaping_points)
  end

  test "loop routes persist the closing segment" do
    state = valid_state(
      "loop" => true,
      "segments" => [
        { "points" => [ [ 8.7100, 49.4100, 110.0 ], [ 8.7200, 49.4200, 130.0 ] ], "time_s" => 600 },
        { "points" => [ [ 8.7200, 49.4200, 130.0 ], [ 8.7100, 49.4100, 110.0 ] ], "time_s" => 900 }
      ]
    )

    route = Planner::RouteSaver.call(user: @user, route: nil, state: state)

    assert route.planner_geometry["loop"]
    assert_equal 2, route.planner_geometry["segments"].size
    assert_equal 1500, route.duration
  end

  test "POIs persist with metadata, optional RW link and image" do
    blob = ActiveStorage::Blob.create_and_upload!(
      io: StringIO.new("png-bytes"), filename: "poi.png", content_type: "image/png"
    )
    state = valid_state(
      "pois" => [
        { "lat" => 49.4105, "lon" => 8.7105, "title" => "Viewpoint",
          "description" => "Regroup here", "external_url" => "https://example.com/view",
          "waypoint_index" => 0, "image_signed_id" => blob.signed_id }
      ]
    )

    route = Planner::RouteSaver.call(user: @user, route: nil, state: state)

    poi = route.pois.sole
    assert_equal "Viewpoint", poi.title
    assert_equal route.routing_waypoints.first.id, poi.routing_waypoint_id
    assert poi.image.attached?
  end

  test "segment count and endpoints are validated (the trust boundary)" do
    assert_raises(Planner::RouteSaver::ValidationError) do
      Planner::RouteSaver.call(user: @user, route: nil, state: valid_state("segments" => []))
    end
    # Endpoints within tolerance pass...
    state = valid_state(
      "segments" => [ { "points" => [ [ 8.7100, 49.4101, 110.0 ], [ 8.7200, 49.4200, 130.0 ] ] } ]
    )
    assert Planner::RouteSaver.call(user: @user, route: nil, state: state)
    # ...but a segment starting kilometres away does not.
    far = valid_state(
      "segments" => [ { "points" => [ [ 8.9000, 49.6000, 110.0 ], [ 8.7200, 49.4200, 130.0 ] ] } ]
    )
    error = assert_raises(Planner::RouteSaver::ValidationError) do
      Planner::RouteSaver.call(user: @user, route: nil, state: far)
    end
    assert_match /does not start at its waypoints/, error.errors.first
  end

  test "editing an existing route replaces collections wholesale" do
    route = Planner::RouteSaver.call(user: @user, route: nil, state: valid_state)
    old_waypoint_id = route.routing_waypoints.first.id

    edited = Planner::RouteSaver.call(user: @user, route: route, state: valid_state(
      "title" => "Edited drawn route",
      "waypoints" => [ { "lat" => 49.4100, "lon" => 8.7100 }, { "lat" => 49.4300, "lon" => 8.7300 } ],
      "segments" => [ { "points" => [ [ 8.7100, 49.4100, 110.0 ], [ 8.7300, 49.4300, 150.0 ] ] } ]
    ))

    assert_equal route.id, edited.id
    assert_equal "Edited drawn route", edited.title
    assert_equal 2, edited.routing_waypoints.count
    assert_not_equal old_waypoint_id, edited.routing_waypoints.first.id
  end

  test "editing keeps the rider's pace — moving time scales with the length" do
    # First save of a fresh drawing: no rider pace exists yet, so the
    # BRouter estimate seeds the moving time.
    route = Planner::RouteSaver.call(user: @user, route: nil, state: valid_state)
    assert_equal 600, route.duration

    # The rider's own time (GPX-measured or set via the detail page's
    # pace/duration editor): 100 km in 5 h = 20 km/h.
    route.update!(distance: 100.0, duration: 18_000)
    pace = route.moving_pace

    # An edit that redraws the track longer must keep that pace and scale
    # the moving time — never fall back to BRouter's guess (90 s here).
    longer = valid_state(
      "waypoints" => [ { "lat" => 49.4100, "lon" => 8.7100 }, { "lat" => 49.4300, "lon" => 8.7300 } ],
      "segments" => [ { "points" => [ [ 8.7100, 49.4100, 110.0 ], [ 8.7300, 49.4300, 150.0 ] ], "time_s" => 90 } ]
    )
    edited = Planner::RouteSaver.call(user: @user, route: route, state: longer)

    assert_equal (18_000 * edited.distance / 100.0).round, edited.duration
    assert_in_delta pace, edited.moving_pace, 0.05
  end

  test "editing a route without a duration seeds the moving time from BRouter" do
    route = Planner::RouteSaver.call(user: @user, route: nil, state: valid_state)
    route.update_columns(duration: nil) # e.g. a GPX without usable timestamps

    edited = Planner::RouteSaver.call(user: @user, route: route, state: valid_state)

    assert_equal 600, edited.duration
  end

  test "garbage never crashes the saver — it becomes validation errors" do
    assert_raises(Planner::RouteSaver::ValidationError) do
      Planner::RouteSaver.call(user: @user, route: nil, state: valid_state("waypoints" => [ { "lat" => 49.41, "lon" => 8.71 } ]))
    end
    assert_raises(Planner::RouteSaver::ValidationError) do
      Planner::RouteSaver.call(user: @user, route: nil, state: valid_state("profile" => "skate"))
    end
  end

  test "javascript: URLs are dropped, never stored beside a clickable link" do
    state = valid_state(
      "pois" => [ { "lat" => 49.4105, "lon" => 8.7105, "title" => "Sneaky",
                    "external_url" => "javascript:alert(1)" } ]
    )

    route = Planner::RouteSaver.call(user: @user, route: nil, state: state)

    assert_nil route.pois.first.external_url
  end

  # ---- review families (Map::TrackSimilarity membership re-check) ------------

  test "saving a family member with a rerouted track detaches it from the review family" do
    route = Planner::RouteSaver.call(user: @user, route: nil, state: valid_state)
    copy = route.deep_copy_for(@user)
    copy.save!
    group_id = route.reload.route_group_id
    assert_not_nil group_id

    # The same shape shifted ~22 m south stays within the tolerance: the
    # route keeps its family (and its shared reviews).
    similar_state = valid_state(
      "waypoints" => [ { "lat" => 49.4098, "lon" => 8.7100 }, { "lat" => 49.4198, "lon" => 8.7200 } ],
      "segments" => [ { "points" => [ [ 8.7100, 49.4098, 110.0 ], [ 8.7200, 49.4198, 130.0 ] ], "time_s" => 600 } ]
    )
    Planner::RouteSaver.call(user: @user, route: route, state: similar_state)
    assert_equal group_id, route.reload.route_group_id

    # A reroute ~1.1 km north is a different ride: the route detaches while
    # the copy keeps the family (and its founding reference) on its own.
    diverged_state = valid_state(
      "waypoints" => [ { "lat" => 49.4200, "lon" => 8.7100 }, { "lat" => 49.4300, "lon" => 8.7200 } ],
      "segments" => [ { "points" => [ [ 8.7100, 49.4200, 110.0 ], [ 8.7200, 49.4300, 130.0 ] ], "time_s" => 600 } ]
    )
    Planner::RouteSaver.call(user: @user, route: route, state: diverged_state)
    assert_nil route.reload.route_group_id
    assert_equal group_id, copy.reload.route_group_id
  end
end
