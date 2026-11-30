# frozen_string_literal: true

require "test_helper"

class RouteTest < ActiveSupport::TestCase
  setup do
    @user = User.create!(valid_user_attributes)
    @gpx_path = Rails.root.join("test/fixtures/files/exploration.gpx")
    @named_gpx_path = Rails.root.join("test/fixtures/files/named_route.gpx")
  end

  # ---- validations -------------------------------------------------------

  test "requires a title" do
    route = @user.routes.build(source: "upload", title: "")
    assert_not route.valid?
    assert_includes route.errors[:title], "can't be blank"
  end

  test "caps the title at 200 characters" do
    assert_not @user.routes.build(source: "upload", title: "a" * 201).valid?
    assert @user.routes.build(source: "upload", title: "a" * 200).valid?
  end

  test "only accepts known sources" do
    route = @user.routes.build(source: "strava", title: "Ride")
    assert_not route.valid?
    assert_includes route.errors[:source], "is not included in the list"
  end

  test "only accepts known tiers" do
    route = @user.routes.build(source: "upload", title: "Ride", tier: "Impossible")
    assert_not route.valid?
    assert_includes route.errors[:tier], "is not included in the list"
  end

  # ---- source predicates ---------------------------------------------------

  test "google_drive? and upload? reflect the route source" do
    drive_route = @user.routes.build(source: "google_drive", title: "Drive route")
    uploaded_route = @user.routes.build(source: "upload", title: "Uploaded route")

    assert_predicate drive_route, :google_drive?
    assert_not_predicate drive_route, :upload?
    assert_predicate uploaded_route, :upload?
    assert_not_predicate uploaded_route, :google_drive?
  end

  # ---- public visibility (Phase 9 share) -----------------------------------

  test "publicly_viewable? is true for a route scheduled on a public calendar" do
    @user.update!(calendar_public: true)
    route = @user.routes.create!(source: "upload", title: "Shared loop")
    @user.calendar_entries.create!(route: route, scheduled_on: Date.current + 2,
                                   start_time: "08:00", end_time: "09:00")

    assert_predicate route, :publicly_viewable?
  end

  test "publicly_viewable? is false while the owner's calendar is private" do
    route = @user.routes.create!(source: "upload", title: "Private loop")
    @user.calendar_entries.create!(route: route, scheduled_on: Date.current + 2,
                                   start_time: "08:00", end_time: "09:00")

    assert_not_predicate route, :publicly_viewable?
  end

  test "publicly_viewable? is false for an unscheduled library route even on a public calendar" do
    @user.update!(calendar_public: true)
    route = @user.routes.create!(source: "upload", title: "Shelf loop")

    assert_not_predicate route, :publicly_viewable?
  end

  test "publicly_viewable? flips false when the ride is unscheduled" do
    @user.update!(calendar_public: true)
    route = @user.routes.create!(source: "upload", title: "Shared loop")
    entry = @user.calendar_entries.create!(route: route, scheduled_on: Date.current + 2,
                                           start_time: "08:00", end_time: "09:00")

    assert_predicate route, :publicly_viewable?
    entry.destroy!
    assert_not_predicate route.reload, :publicly_viewable?
  end

  # ---- parse_gpx! --------------------------------------------------------

  test "parse_gpx! fills stats while keeping an existing title" do
    route = @user.routes.create!(source: "upload", title: "exploration")
    route.gpx_file.attach(io: File.open(@gpx_path), filename: "exploration.gpx", content_type: "application/gpx+xml")

    route.parse_gpx!
    route.reload

    assert_operator route.distance, :>, 0
    assert_operator route.distance, :<, 5_000
    assert_equal 1_800, route.duration
    # The 3-point track is shorter than the 5-point smoothing window, so
    # every smoothed elevation collapses to the series mean (123.33) — the
    # once-raw deltas (100 -> 150 -> 120) flatten to zero gain/loss. Min/max
    # altitude stay on the raw readings.
    assert_in_delta 0.0, route.elevation_gain, 0.01
    assert_in_delta 0.0, route.elevation_loss, 0.01
    assert_in_delta 100.0, route.min_elevation, 0.01
    assert_in_delta 150.0, route.max_elevation, 0.01
    assert_equal "exploration", route.title
    # Thumbs are captured client-side (Step 2, after upload — see
    # app/javascript/map/route_thumb_capture.js): the parse itself never
    # attaches one, so a fresh parse leaves the fallback icon in place.
    assert_not route.static_map.attached?
  end

  test "parse_gpx! stores the downsampled line and profile as map geometry" do
    route = @user.routes.create!(source: "upload", title: "Stored geometry")
    route.gpx_file.attach(io: File.open(@gpx_path), filename: "exploration.gpx", content_type: "application/gpx+xml")

    route.parse_gpx!
    route.reload

    geometry = route.map_geometry
    assert_equal [ [ 8.5417, 47.3769 ], [ 8.5427, 47.3779 ], [ 8.5437, 47.3789 ] ],
                 geometry["coordinates"]
    # The profile is presentation data derived from the sampled line — never
    # a stats source (gain/loss stay full-series computations above).
    profile = geometry["profile"]
    assert_equal 3, profile.length
    assert_in_delta 100.0, profile.first[1], 0.01
    assert_in_delta 120.0, profile.last[1], 0.01
    profile.each_cons(2) { |(d1, _), (d2, _)| assert_operator d2, :>=, d1 }
  end

  test "track_coordinates streams the gpx into [lon, lat, ele] triplets" do
    route = @user.routes.create!(source: "upload", title: "Triplets")
    route.gpx_file.attach(io: File.open(@gpx_path), filename: "exploration.gpx", content_type: "application/gpx+xml")

    assert_equal [ [ 8.5417, 47.3769, 100.0 ], [ 8.5427, 47.3779, 150.0 ], [ 8.5437, 47.3789, 120.0 ] ],
                 route.track_coordinates
  end

  test "parse_gpx! smooths GPS jitter before summing elevation gain and loss" do
    route = @user.routes.create!(source: "upload", title: "Noisy climb")
    # 40 points climbing a steady 1 m per point with ±3 m alternating GPS
    # jitter — the noisy real-world profile that delta-summing the raw
    # series turns into phantom climb/descent.
    elevations = 40.times.map { |i| 100 + i + (i.even? ? 3 : -3) }
    route.gpx_file.attach(io: StringIO.new(gpx_with_elevations(elevations)),
                          filename: "noisy-climb.gpx", content_type: "application/gpx+xml")

    route.parse_gpx!
    route.reload

    # What the old, unsmoothed math would have reported for this track
    raw_gain = elevations.each_cons(2).sum { |a, b| [ b - a, 0 ].max }
    raw_loss = elevations.each_cons(2).sum { |a, b| [ a - b, 0 ].max }
    assert_operator raw_gain, :>, 120
    assert_operator raw_loss, :>, 90
    # Smoothed: gain hugs the true 39 m climb, the jitter-driven loss nearly
    # vanishes, while min/max altitude stay on the raw readings.
    assert_in_delta 39.0, route.elevation_gain, 3.0
    assert_operator route.elevation_loss, :<, 5.0
    assert_in_delta elevations.min, route.min_elevation, 0.01
    assert_in_delta elevations.max, route.max_elevation, 0.01
  end

  test "parse_gpx! falls back to the gpx metadata name when the title is blank" do
    route = @user.routes.create!(source: "upload", title: "provisional")
    route.gpx_file.attach(io: File.open(@named_gpx_path), filename: "alpine-loop.gpx", content_type: "application/gpx+xml")
    route.title = nil

    route.parse_gpx!

    assert_equal "Alpine Loop", route.title
  end

  test "parse_gpx! falls back to the filename when neither title nor metadata name is present" do
    route = @user.routes.create!(source: "upload", title: "provisional")
    route.gpx_file.attach(io: File.open(@gpx_path), filename: "exploration.gpx", content_type: "application/gpx+xml")
    route.title = nil

    route.parse_gpx!

    assert_equal "exploration", route.title
  end

  test "parse_gpx! is a no-op without an attached gpx file" do
    route = @user.routes.create!(source: "upload", title: "Manual entry")

    route.parse_gpx!

    assert_equal "Manual entry", route.title
    assert_nil route.distance
  end

  # ---- moving pace + duration (Phase 6 detail page) ------------------------

  test "moving_pace divides distance by duration (km/h)" do
    route = @user.routes.build(source: "upload", title: "Ride", distance: 30, duration: 3_600)
    assert_in_delta 30.0, route.moving_pace, 0.01

    route = @user.routes.build(source: "upload", title: "Ride", distance: 45, duration: 5_400)
    assert_in_delta 30.0, route.moving_pace, 0.01
  end

  test "moving_pace is nil without distance or duration" do
    assert_nil @user.routes.build(source: "upload", title: "Ride").moving_pace
    assert_nil @user.routes.build(source: "upload", title: "Ride", duration: 3_600).moving_pace
    assert_nil @user.routes.build(source: "upload", title: "Ride", distance: 30).moving_pace
  end

  test "duration must be a positive whole number of seconds" do
    route = @user.routes.build(source: "upload", title: "Ride")
    assert_predicate route, :valid? # duration stays optional

    route.duration = -100
    assert_not route.valid?
    route.duration = 1.5
    assert_not route.valid?
    route.duration = 1_800
    assert_predicate route, :valid?
    route.duration = 0
    assert_predicate route, :valid?
    route.duration = nil
    assert_predicate route, :valid?
  end

  test "moving_duration falls back to one hour for zero or nil durations" do
    assert_equal 1_800, @user.routes.build(source: "upload", title: "Ride", duration: 1_800).moving_duration
    assert_equal Route::DEFAULT_MOVING_DURATION,
                 @user.routes.build(source: "upload", title: "Ride", duration: nil).moving_duration
    assert_equal Route::DEFAULT_MOVING_DURATION,
                 @user.routes.build(source: "upload", title: "Ride", duration: 0).moving_duration
  end

  # ---- map page (technote.MYMAP-FEATURE.md §5) ----------------------------

  test "parse_gpx! records the track bounding box" do
    route = @user.routes.create!(source: "upload", title: "Bounded")
    route.gpx_file.attach(gpx_fixture_upload("exploration.gpx"))
    route.parse_gpx!

    # exploration.gpx spans lon 8.5417..8.5437, lat 47.3769..47.3789.
    assert_in_delta 8.5417, route.min_lon, 1e-6
    assert_in_delta 8.5437, route.max_lon, 1e-6
    assert_in_delta 47.3769, route.min_lat, 1e-6
    assert_in_delta 47.3789, route.max_lat, 1e-6
  end

  test "bounds_array returns [west, south, east, north] and nil before the parse" do
    route = @user.routes.create!(source: "upload", title: "Unparsed")
    assert_nil route.bounds_array

    route.update!(min_lon: 8.0, max_lon: 8.5, min_lat: 47.0, max_lat: 47.5)
    assert_equal [ 8.0, 47.0, 8.5, 47.5 ], route.bounds_array
  end

  test "track_coordinates yields [lon, lat, ele] triplets from the stored gpx" do
    route = @user.routes.create!(source: "upload", title: "Tracked")
    route.gpx_file.attach(gpx_fixture_upload("exploration.gpx"))

    coords = route.track_coordinates
    assert_equal 3, coords.size
    assert_equal [ 8.5417, 47.3769, 100.0 ], coords.first
    assert_equal [ 8.5437, 47.3789, 120.0 ], coords.last
  end

  test "track_coordinates is empty without a gpx file" do
    route = @user.routes.create!(source: "upload", title: "Empty")
    assert_equal [], route.track_coordinates
  end

  test "publicly_visible matches publicly_viewable? in SQL" do
    @user.update!(calendar_public: true)
    scheduled = @user.routes.create!(source: "upload", title: "Shared loop")
    @user.calendar_entries.create!(route: scheduled, scheduled_on: Date.current + 2,
                                   start_time: "08:00", end_time: "09:00")
    unscheduled = @user.routes.create!(source: "upload", title: "Private library ride")

    assert_includes Route.publicly_visible, scheduled
    assert_not_includes Route.publicly_visible, unscheduled

    # The same route stops being public when the owner's share goes dark.
    @user.update!(calendar_public: false)
    assert_not_includes Route.publicly_visible.reload, scheduled
  end

  test "with_track keeps only gpx-backed, bounds-carrying routes" do
    tracked = @user.routes.create!(source: "upload", title: "Tracked")
    tracked.gpx_file.attach(gpx_fixture_upload("exploration.gpx"))
    tracked.parse_gpx!
    unbounded = @user.routes.create!(source: "upload", title: "No parse yet")
    unbounded.gpx_file.attach(gpx_fixture_upload("named_route.gpx"))

    assert_includes Route.with_track, tracked
    assert_not_includes Route.with_track, unbounded
  end

  test "intersecting_viewport selects overlapping boxes and rejects disjoint ones" do
    inside = @user.routes.create!(min_lon: 8.0, max_lon: 8.5, min_lat: 47.0, max_lat: 47.5,
                                  source: "upload", title: "Inside")
    overlapping_edge = @user.routes.create!(min_lon: 8.4, max_lon: 9.0, min_lat: 47.4, max_lat: 48.0,
                                            source: "upload", title: "Edge overlap")
    outside = @user.routes.create!(min_lon: 0.0, max_lon: 1.0, min_lat: 10.0, max_lat: 11.0,
                                   source: "upload", title: "Far away")

    scope = Route.intersecting_viewport(8.2, 47.1, 8.6, 47.6)
    assert_includes scope, inside
    assert_includes scope, overlapping_edge
    assert_not_includes scope, outside
  end

  test "intersecting_viewport matches either side of an antimeridian-crossing viewport" do
    east_side = @user.routes.create!(min_lon: 172.0, max_lon: 178.0, min_lat: -20.0, max_lat: -10.0,
                                     source: "upload", title: "West of the line")
    west_side = @user.routes.create!(min_lon: -178.0, max_lon: -170.0, min_lat: -20.0, max_lat: -10.0,
                                     source: "upload", title: "East of the line")
    away = @user.routes.create!(min_lon: 0.0, max_lon: 1.0, min_lat: 10.0, max_lat: 11.0,
                                source: "upload", title: "Greenwich")

    # Viewport 175 → -170 crosses the dateline; both flanks must match.
    scope = Route.intersecting_viewport(175.0, -20.0, -170.0, -10.0)
    assert_includes scope, east_side
    assert_includes scope, west_side
    assert_not_includes scope, away
  end

  # ---- climbs & reviews (technote.CLIMBS-RATING.md) -------------------------

  test "parse_gpx! derives and stores the detected climbs" do
    # 400 m flat, 2 km at 8% (+160 m), 400 m flat: one modest climb. Points
    # step 10 m of ground distance northward (Δlat = 10 / 111,320).
    points = []
    ele = 100.0
    280.times do |i|
      ele += 0.8 if i.between?(40, 239)
      points << [ 8.5, (47.0 + i * 10 / 111_320.0).round(6), ele.round(2) ]
    end
    route = @user.routes.create!(source: "upload", title: "Climbed")
    route.gpx_file.attach(io: StringIO.new(gpx_from_points(points)),
                          filename: "climb.gpx", content_type: "application/gpx+xml")
    route.parse_gpx!

    assert_equal 1, route.route_climbs.count
    climb = route.route_climbs.first
    assert_equal "Climb 1", climb.name
    assert_equal "CAT 3", climb.category # 160 m × 1.3 factor = 208 > 200
    assert_in_delta 2000.0, climb.length * 1000, 120.0
    assert_in_delta 160.0, climb.elevation_gain, 10.0
    assert_in_delta 8.0, climb.average_gradient, 0.5
    assert_operator climb.maximum_gradient, :>=, climb.average_gradient
    # The card chart ships equal-length segments with categories.
    assert_not_empty climb.segments
    assert climb.segments.all? { |segment| segment["category"].present? }
    # No surface source in GPX: nil stored, "Unknown" rendered.
    assert_nil climb.paved_percentage
  end

  test "route_climbs read back hardest first (HC → CAT 2 → CAT 3 → CAT 4)" do
    route = @user.routes.create!(source: "upload", title: "Grand")
    add_climb = lambda do |name, category, start|
      route.route_climbs.create!(name: name, category: category, start_distance: start,
                                 end_distance: start + 1, length: 1, start_elevation: 100,
                                 peak_elevation: 200, elevation_gain: 100,
                                 average_gradient: 8, maximum_gradient: 10)
    end
    add_climb.call("Climb 1", "CAT 3", 1.0)
    add_climb.call("Climb 2", "CAT 4", 2.0)
    add_climb.call("Climb 3", "HC", 3.0)
    add_climb.call("Climb 4", "CAT 2", 4.0)
    add_climb.call("Climb 5", "HC", 5.0) # ties with Climb 3 → earlier start first

    climbs = route.route_climbs.reload
    assert_equal [ "HC", "HC", "CAT 2", "CAT 3", "CAT 4" ], climbs.map(&:category)
    assert_equal [ "Climb 3", "Climb 5", "Climb 4", "Climb 1", "Climb 2" ], climbs.map(&:name)
  end

  test "replace_climbs_from clears stale climbs when the track has none" do
    route = @user.routes.create!(source: "upload", title: "Stale")
    route.route_climbs.create!(name: "Climb 1", category: "CAT 3", start_distance: 1,
                               end_distance: 2, length: 1, start_elevation: 100,
                               peak_elevation: 200, elevation_gain: 100,
                               average_gradient: 10, maximum_gradient: 12)

    route.replace_climbs_from([ [ 8.0, 47.0, 100.0 ], [ 8.001, 47.0, 100.0 ] ])

    assert_empty route.route_climbs.reload
  end

  test "deep copy carries the detected climbs as its own rows" do
    route = @user.routes.create!(source: "upload", title: "Original")
    route.route_climbs.create!(name: "Climb 1", category: "CAT 2", start_distance: 3.2,
                               end_distance: 9.4, length: 6.2, start_elevation: 1200,
                               peak_elevation: 1815, elevation_gain: 615,
                               average_gradient: 9.9, maximum_gradient: 12.4)

    copy = route.deep_copy_for(@user)
    copy.save!

    assert_equal 1, copy.route_climbs.count
    copied = copy.route_climbs.first
    assert_equal "CAT 2", copied.category
    assert_in_delta 615, copied.elevation_gain, 0.01
    assert_not_equal route.route_climbs.first.id, copied.id
  end

  test "rating_summary aggregates in one round trip" do
    route = @user.routes.create!(source: "upload", title: "Rated")
    assert_equal [ 0, nil, nil, nil, nil ], route.rating_summary

    other = User.create!(valid_user_attributes(email: "other@example.com"))
    route.route_reviews.create!(user: other, scenery_rating: 5, traffic_rating: 3, surface_rating: 4)
    another = User.create!(valid_user_attributes(email: "another@example.com"))
    route.route_reviews.create!(user: another, scenery_rating: 3, traffic_rating: 3, surface_rating: 4)

    count, overall, scenery, traffic, surface = route.rating_summary
    assert_equal 2, count
    # Overalls: (5+3+4)/3 = 4.0 and (3+3+4)/3 = 10/3; mean = 11/3.
    assert_in_delta 11.0 / 3, overall, 0.001
    assert_in_delta 4.0, scenery, 0.001
    assert_in_delta 3.0, traffic, 0.001
    assert_in_delta 4.0, surface, 0.001
  end

  # ---- review family (saved copies share their reviews) ----------------------

  test "deep copy enrolls the copy and the original in one review family" do
    route = create_parsed_route("Family founder")

    copy = route.deep_copy_for(@user)
    copy.save!

    group = copy.reload.route_group
    assert_not_nil group
    assert_equal group.id, route.reload.route_group_id
    assert_equal [ route.id, copy.id ].sort, Route.where(route_group_id: group.id).ids.sort
    # The founding track is the original's stored map line.
    assert_equal route.map_geometry["coordinates"], group.reference_geometry["coordinates"]
  end

  test "a copy of a copy joins the same family" do
    route = create_parsed_route("Family founder")
    copy = route.deep_copy_for(@user)
    copy.save!

    copy_of_copy = copy.deep_copy_for(@user)
    copy_of_copy.save!

    assert_equal copy.route_group_id, copy_of_copy.route_group_id
    assert_equal 3, Route.where(route_group_id: route.reload.route_group_id).count
  end

  test "a route without a derivable track never forms a family" do
    route = @user.routes.create!(source: "upload", title: "No gpx yet")

    assert_no_difference -> { RouteGroup.count } do
      copy = route.deep_copy_for(@user)
      copy.save!
    end

    assert_nil route.reload.route_group_id
  end

  test "review_family_route_ids spans the family or falls back to the route alone" do
    route = create_parsed_route("Family founder")
    copy = route.deep_copy_for(@user)
    copy.save!
    loner = @user.routes.create!(source: "upload", title: "Loner")

    assert_equal [ route.id, copy.id ].sort, route.review_family_route_ids.sort
    assert_equal [ copy.id, route.id ].sort, copy.review_family_route_ids.sort
    assert_equal [ loner.id ], loner.review_family_route_ids
  end

  test "rating_summary aggregates across the review family" do
    route = create_parsed_route("Family founder")
    copy = route.deep_copy_for(@user)
    copy.save!
    reviewer = User.create!(valid_user_attributes(email: "reviewer@example.com"))
    route.route_reviews.create!(user: reviewer, scenery_rating: 5, traffic_rating: 3, surface_rating: 4)

    # The copy shows the original's review in its own aggregates.
    count, overall, scenery, traffic, surface = copy.rating_summary
    assert_equal 1, count
    assert_in_delta 4.0, overall, 0.001
    assert_in_delta 5.0, scenery, 0.001
    assert_in_delta 3.0, traffic, 0.001
    assert_in_delta 4.0, surface, 0.001
  end

  test "detach_from_review_group_unless_similar keeps a similar track and drops a diverged one" do
    route = create_parsed_route("Family founder")
    copy = route.deep_copy_for(@user)
    copy.save!
    reference = route.map_geometry["coordinates"]

    # A GPS-jitter-level rewrite (~8 m east) keeps the family...
    copy.detach_from_review_group_unless_similar(reference.map { |lon, lat| [ lon + 0.0001, lat ] })
    assert copy.reload.route_group_id.present?
    # ...a reroute kilometres away leaves it...
    copy.detach_from_review_group_unless_similar([ [ 9.5, 48.5 ], [ 9.6, 48.6 ] ])
    assert_nil copy.reload.route_group_id
    # ...detaching twice is a no-op...
    copy.detach_from_review_group_unless_similar(reference)
    assert_nil copy.reload.route_group_id
    # ...and a degenerate line fails open (never detaches).
    route.detach_from_review_group_unless_similar([])
    assert route.reload.route_group_id.present?

    # A group without a stored reference can never be judged — fail open.
    orphan = @user.routes.create!(source: "upload", title: "Orphan member",
                                  route_group: RouteGroup.create!(reference_geometry: nil))
    orphan.detach_from_review_group_unless_similar([ [ 9.5, 48.5 ], [ 9.6, 48.6 ] ])
    assert orphan.reload.route_group_id.present?
  end

  test "destroying a route destroys its climbs and reviews" do
    route = @user.routes.create!(source: "upload", title: "Doomed")
    other = User.create!(valid_user_attributes(email: "other@example.com"))
    route.route_climbs.create!(name: "Climb 1", category: "CAT 3", start_distance: 1,
                               end_distance: 2, length: 1, start_elevation: 100,
                               peak_elevation: 200, elevation_gain: 100,
                               average_gradient: 10, maximum_gradient: 12)
    route.route_reviews.create!(user: other, scenery_rating: 4, traffic_rating: 4, surface_rating: 4)

    assert_difference -> { RouteClimb.count }, -1 do
      assert_difference -> { RouteReview.count }, -1 do
        route.destroy
      end
    end
  end

  private

  # An uploaded route with its fixture GPX parsed — stats, bounds and the
  # downsampled map line all in place (the usual review-family founder).
  def create_parsed_route(title)
    route = @user.routes.create!(source: "upload", title: title)
    route.gpx_file.attach(io: File.open(@gpx_path), filename: "exploration.gpx", content_type: "application/gpx+xml")
    route.parse_gpx!
    route.reload
  end

  # Minimal GPX document whose single track carries the given elevations,
  # one trackpoint per reading a minute apart along a short line.
  def gpx_with_elevations(elevations)
    trackpoints = elevations.each_with_index.map do |ele, i|
      stamp = format("%02d", i)
      <<~POINT.squish
        <trkpt lat="47.37#{stamp}" lon="8.54#{stamp}">
          <ele>#{ele}</ele>
          <time>2026-09-09T08:#{stamp}:00Z</time>
        </trkpt>
      POINT
    end.join

    <<~GPX
      <?xml version="1.0" encoding="UTF-8"?>
      <gpx version="1.1" creator="explorer-test-suite" xmlns="http://www.topografix.com/GPX/1/1">
        <trk>
          <trkseg>
            #{trackpoints}
          </trkseg>
        </trk>
      </gpx>
    GPX
  end

  # Minimal GPX document from explicit [lon, lat, ele] points — the shape
  # Map::TrackExtractor hands every consumer (climbs included).
  def gpx_from_points(points)
    trackpoints = points.each_with_index.map do |(lon, lat, ele), i|
      stamp = format("%02d", i % 60)
      <<~POINT.squish
        <trkpt lat="#{lat}" lon="#{lon}">
          <ele>#{ele}</ele>
          <time>2026-09-09T08:#{stamp}:00Z</time>
        </trkpt>
      POINT
    end.join

    <<~GPX
      <?xml version="1.0" encoding="UTF-8"?>
      <gpx version="1.1" creator="explorer-test-suite" xmlns="http://www.topografix.com/GPX/1/1">
        <trk>
          <trkseg>
            #{trackpoints}
          </trkseg>
        </trk>
      </gpx>
    GPX
  end
end
