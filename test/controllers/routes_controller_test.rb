# frozen_string_literal: true

require "test_helper"

class RoutesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = User.create!(valid_user_attributes)
    sign_in @user
  end

  test "create imports a gpx file without metadata and titles it from the filename" do
    assert_difference -> { Route.count }, +1 do
      post routes_path, params: {
        route: { gpx_files: [ gpx_fixture_upload("exploration.gpx") ] },
        commit: "Parse & Import"
      }
    end

    assert_redirected_to routes_path
    assert_equal "Imported route: exploration.", flash[:notice]

    route = Route.sole
    assert_equal "exploration", route.title
    assert_equal "upload", route.source
    assert route.gpx_file.attached?
    assert_operator route.distance, :>, 0
    assert_equal 1_800, route.duration
    # Thumbs are captured client-side after the redirect (library_thumbs
    # controller → POST static_map): the parse itself never attaches one, so
    # the fresh route keeps its fallback icon until the browser capture lands.
    assert_not route.static_map.attached?
  end

  test "create sends an empty upload back with a flash alert" do
    assert_no_difference -> { Route.count } do
      post routes_path, params: { route: { gpx_files: [ "" ] }, commit: "Parse & Import" }
    end

    assert_redirected_to routes_path
    assert_equal "Choose at least one GPX file to upload.", flash[:alert]
  end

  # technote.IMG-PERFORMANCE.md §2 — variant generation timing. Uploads do not
  # carry a static map yet (the browser captures it afterwards), so these tests
  # pin the branch decision itself: inside the threshold the warm-up runs in
  # the request, above it the work is queued.
  test "create warms thumb variants inline for a small batch" do
    assert_no_enqueued_jobs only: RouteImagesWarmupJob do
      post routes_path, params: {
        route: { gpx_files: [ gpx_fixture_upload("exploration.gpx") ] },
        commit: "Parse & Import"
      }
    end

    assert_redirected_to routes_path
  end

  test "create hands a large batch to a background warm-up job" do
    # One temp copy per file: the same IO cannot be uploaded twice in one
    # request.
    files = Array.new(ImageVariants::SYNC_BATCH_THRESHOLD + 1) do |i|
      gpx_fixture_upload("batch-#{i}.gpx", fixture: "named_route.gpx")
    end

    assert_enqueued_with(job: RouteImagesWarmupJob) do
      post routes_path, params: { route: { gpx_files: files }, commit: "Parse & Import" }
    end

    assert_redirected_to routes_path
    assert_operator Route.count, :>, ImageVariants::SYNC_BATCH_THRESHOLD
  end

  test "create opened from the calendar lands back on the visited week" do
    assert_difference -> { Route.count }, +1 do
      post routes_path, params: {
        route: { gpx_files: [ gpx_fixture_upload("exploration.gpx") ] },
        from_calendar: "1", week: "2026-01-05", commit: "Parse & Import"
      }
    end

    assert_redirected_to calendar_path(week: "2026-01-05")
    assert_equal "Imported route: exploration.", flash[:notice]
  end

  test "create keeps the calendar origin when the upload is empty" do
    assert_no_difference -> { Route.count } do
      post routes_path, params: {
        route: { gpx_files: [ "" ] },
        from_calendar: "1", week: "2026-01-05", commit: "Parse & Import"
      }
    end

    assert_redirected_to calendar_path(week: "2026-01-05")
    assert_equal "Choose at least one GPX file to upload.", flash[:alert]
  end

  # ---- v0.13 route prefix (design-refs/stitch_explorer_v0.13): the upload
  # ---- modal's "Route prefix" field lands the whole batch under one
  # ---- place/trip label baked into the title.
  test "create prepends the route prefix to the imported title" do
    assert_difference -> { Route.count }, +1 do
      post routes_path, params: {
        route: {
          gpx_files: [ gpx_fixture_upload("exploration.gpx") ],
          title_prefix: "[Da Nang]"
        },
        commit: "Parse & Import"
      }
    end

    assert_redirected_to routes_path
    assert_equal "Imported route: [Da Nang] exploration.", flash[:notice]
    assert_equal "[Da Nang] exploration", Route.sole.title
  end

  test "create applies one prefix to every file of a multi-file import" do
    assert_difference -> { Route.count }, +2 do
      post routes_path, params: {
        route: {
          gpx_files: [ gpx_fixture_upload("exploration.gpx"),
                       gpx_fixture_upload("coast-climb.gpx") ],
          title_prefix: "[Dolomites 2026]"
        },
        commit: "Parse & Import"
      }
    end

    assert_redirected_to routes_path
    assert_equal [ "[Dolomites 2026] coast-climb", "[Dolomites 2026] exploration" ],
                 Route.order(:title).pluck(:title)
  end

  test "create ignores a blank route prefix" do
    assert_difference -> { Route.count }, +1 do
      post routes_path, params: {
        route: {
          gpx_files: [ gpx_fixture_upload("exploration.gpx") ],
          title_prefix: "   "
        },
        commit: "Parse & Import"
      }
    end

    assert_redirected_to routes_path
    assert_equal "exploration", Route.sole.title
  end

  # Regression from the production log: when the first save! fails (here the
  # filename-derived title exceeds the 200 character limit), the attachment
  # only exists in memory. The cleanup used to call purge_later on that
  # unpersisted blob and 500'd with ActiveJob::SerializationError instead of
  # redirecting with a friendly alert.
  test "create fails gracefully when the filename-derived title is too long" do
    assert_no_difference -> { Route.count } do
      post routes_path, params: {
        route: { gpx_files: [ gpx_fixture_upload("#{"a" * 201}.gpx") ] },
        commit: "Parse & Import"
      }
    end

    assert_redirected_to routes_path
    assert_match(/No routes were imported/, flash[:alert])
    assert_equal 0, ActiveStorage::Blob.count
    assert_equal 0, ActiveStorage::Attachment.count
    assert_no_enqueued_jobs
  end

  test "create destroys a persisted route and purges its blob when parsing fails" do
    assert_no_difference -> { Route.count } do
      post routes_path, params: {
        route: { gpx_files: [ gpx_fixture_upload("broken.gpx", content: "<foo>not a gpx trace</foo>") ] },
        commit: "Parse & Import"
      }
    end

    assert_redirected_to routes_path
    assert_equal "No routes were imported. Failed: broken.gpx.", flash[:alert]

    # route.destroy has already removed the attachment; the blob row goes
    # away once the enqueued ActiveStorage::PurgeJob runs.
    perform_enqueued_jobs
    assert_equal 0, ActiveStorage::Blob.count
    assert_equal 0, ActiveStorage::Attachment.count
  end

  test "create reports every file in a mixed batch" do
    assert_difference -> { Route.count }, +1 do
      post routes_path, params: {
        route: {
          gpx_files: [
            gpx_fixture_upload("exploration.gpx"),
            gpx_fixture_upload("broken.gpx", content: "<foo>not a gpx trace</foo>")
          ]
        },
        commit: "Parse & Import"
      }
    end

    assert_redirected_to routes_path
    assert_equal "Imported route: exploration. Failed: broken.gpx.", flash[:notice]
  end

  # Regression: the library page used to 500 with NoMethodError
  # (undefined method `google_drive?') once any route card or the stats bar
  # rendered, because Route never defined the source predicates.
  test "index renders routes from both sources with library stats" do
    uploaded = @user.routes.create!(source: "upload", title: "Uploaded ride")
    @user.routes.create!(source: "google_drive", title: "Drive ride", google_drive_file_id: "abc123")

    get routes_path

    assert_response :success
    assert_match "Uploaded ride", response.body
    assert_match "Drive ride", response.body
    assert_match "Local GPX", response.body
    assert_match "Google Drive", response.body
    # The whole card is clickable (BUGS: make full card clickable): every
    # card stretches a cover link over its non-interactive areas
    assert_select %(article.route-card a.card-link-cover[href="#{route_path(uploaded)}"]), count: 1
    assert_select "article.route-card a.card-link-cover", count: 2
  end

  test "download streams the attached gpx file as an attachment" do
    post routes_path, params: {
      route: { gpx_files: [ gpx_fixture_upload("exploration.gpx") ] },
      commit: "Parse & Import"
    }
    route = Route.sole

    get download_route_path(route)

    assert_response :success
    assert_match(/attachment; filename="exploration\.gpx"/, response.headers["Content-Disposition"])
    assert_match(/<gpx/i, response.body)
  end

  test "download redirects with an alert when no gpx file is attached" do
    route = @user.routes.create!(source: "upload", title: "Bare route")

    get download_route_path(route)

    assert_redirected_to routes_path
    assert_equal "No GPX file is attached to \"Bare route\".", flash[:alert]
  end

  test "download 404s for another user's route" do
    other_user = User.create!(valid_user_attributes(email: "other@example.com"))
    route = other_user.routes.create!(source: "upload", title: "Not mine")

    # show_exceptions is :rescuable in the test env, so the scoped find
    # renders a 404 instead of raising ActiveRecord::RecordNotFound.
    get download_route_path(route)

    assert_response :not_found
  end

  # ---- Phase 6: route detail page ------------------------------------------

  test "show renders the editable owner view" do
    route = create_route_with_gpx(@user)
    route.update!(duration: 22_500) # parse_gpx! derives duration from the file

    get route_path(route)

    assert_response :success
    assert_match route.title, response.body
    assert_match "My Routes", response.body
    assert_match "Download GPX", response.body
    # Linked Est. Duration / Moving Pace inputs (pace-duration controller)
    assert_match "pace-duration", response.body
    assert_match 'value="6h 15m"', response.body
    # Editable tier select + calendar chip, both absent from the friend view
    assert_match 'name="route[tier]"', response.body
    assert_match "Add to calendar", response.body
    # Chip + remove forms report submit-end back to the calendar-picker
    # wrapper: the allocate/remove streams repaint wc-day-* columns, which
    # don't exist on the detail page — the chip label refreshes client-side
    assert_select "div.route-detail__calendar[data-controller~=calendar-picker]" do
      # Both forms must live INSIDE the wrapper: the submit-end handlers are
      # bound by the calendar-picker controller on it, so a form outside its
      # scope submits fine but never refreshes the chip label
      assert_select %(form[data-calendar-picker-target=form][data-action~="turbo:submit-end->calendar-picker#onScheduleSubmitEnd"])
      assert_select %(form[data-action~="turbo:submit-end->calendar-picker#onRemoveSubmitEnd"])
      assert_select %(span[data-calendar-picker-target=chipLabel])
    end
    # gpx.studio embed points at the public tokenized endpoint
    assert_match "gpx.studio/embed?options=", response.body
    # The embed survives full-page renders without reloading
    assert_match 'id="route-map-frame"', response.body
    assert_match "data-turbo-permanent", response.body
    # allowed only for loopback network. Any security change needs
    # a conscious, reviewed decision).
    assert_select "div.route-detail__map[data-controller~=map-fullscreen]"
    assert_select %(button[data-action~="map-fullscreen#toggle"][aria-label="View map full screen"])
    assert_select %(span[data-map-fullscreen-target=icon])
    assert_select "iframe#route-map-frame"
  end

  test "show renders the map empty state without a full-screen toggle" do
    route = @user.routes.create!(source: "upload", title: "Mapless walk")

    get route_path(route)

    assert_response :success
    assert_match "Mapless walk", response.body
    # Nothing to full-screen: the toggle stays off with the empty map state
    assert_select ".route-detail__map-empty"
    assert_select %(button[data-action~="map-fullscreen#toggle"]), count: 0
    assert_select "iframe#route-map-frame", count: 0
  end

  test "show renders the read-only friend view with save route" do
    owner = User.create!(valid_user_attributes(email: "owner@example.com"))
    Friendship.connect!(owner, @user)
    route = create_route_with_gpx(owner, attrs: { duration: 22_500, tier: "Alpine" })

    get route_path(route)

    assert_response :success
    assert_match "Save Route", response.body
    assert_match "Download GPX", response.body
    assert_match owner.name, response.body
    assert_match "gpx.studio/embed?options=", response.body
    assert_no_match(/name="route\[tier\]"/, response.body)
    assert_no_match(/pace-duration/, response.body)
    assert_no_match(/calendar-picker/, response.body)
  end

  test "show 404s for a stranger without a friendship" do
    owner = User.create!(valid_user_attributes(email: "owner@example.com"))
    route = owner.routes.create!(source: "upload", title: "Not mine")

    get route_path(route)

    assert_response :not_found
  end

  # ---- Phase 9: routes on a public calendar are publicly viewable --------------

  test "show renders the read-only view for a signed-in stranger on a public-calendar route" do
    owner, route = create_public_route("owner@example.com")

    get route_path(route)

    assert_response :success
    assert_match "Save Route", response.body
    assert_match "Download GPX", response.body
    assert_match owner.name, response.body
    # Still the OTHER read-only view: no inline editors, no calendar chip
    assert_no_match(/name="route\[tier\]"/, response.body)
    assert_no_match(/calendar-picker/, response.body)
    # The Calendar crumb returns to the shared calendar, not /calendar
    assert_select %(a[href="#{public_calendar_path(owner.public_token)}"])
  end

  # Regression: a friend arriving at a public-calendar route detail from the
  # owner's share (/c/:token) carries no username param — the crumb used to
  # read params[:username], dropped it, and bounced the friend to /calendar
  # (their own week). It must always target the owner's friend view.
  test "show routes a friend's Calendar crumb to the owner's friend view from the share" do
    owner, route = create_public_route("owner@example.com")
    Friendship.connect!(owner, @user)
    week = Date.current.beginning_of_week.iso8601

    get route_path(route, week: week)

    assert_response :success
    crumb_href = friend_calendar_path(owner.username, week: week)
    assert_select %(nav.route-detail__breadcrumb a[href="#{crumb_href}"])
    own_calendar_href = calendar_path(week: week)
    assert_select %(nav.route-detail__breadcrumb a[href="#{own_calendar_href}"]), count: 0
  end

  test "show renders for a guest when the route is on a public calendar" do
    owner, route = create_public_route("owner@example.com")

    sign_out :user

    get route_path(route, week: Date.current.beginning_of_week.iso8601)

    assert_response :success
    assert_match "Download GPX", response.body
    # The Calendar crumb carries the week back to the shared calendar
    assert_select %(a[href="#{public_calendar_path(owner.public_token, week: Date.current.beginning_of_week.iso8601)}"])
  end

  test "show bounces a guest to sign-in for a private route" do
    owner = User.create!(valid_user_attributes(email: "owner@example.com"))
    route = owner.routes.create!(source: "upload", title: "Not mine")

    sign_out :user

    get route_path(route)

    assert_redirected_to new_user_session_path
  end

  test "show 404s a signed-in stranger again once the share is switched off" do
    owner, route = create_public_route("owner@example.com")

    get route_path(route)
    assert_response :success

    owner.update!(calendar_public: false)
    get route_path(route)
    assert_response :not_found
  end

  test "show 404s a signed-in stranger again once the ride is unscheduled" do
    owner, route = create_public_route("owner@example.com")

    get route_path(route)
    assert_response :success

    owner.calendar_entries.destroy_all
    get route_path(route)
    assert_response :not_found
  end

  test "download works for a guest on a public-calendar route" do
    _owner, route = create_public_route("owner@example.com")

    sign_out :user

    get download_route_path(route)

    assert_response :success
    assert_match(/attachment; filename="exploration\.gpx"/, response.headers["Content-Disposition"])
  end

  test "download bounces a guest to sign-in for a private route" do
    owner = User.create!(valid_user_attributes(email: "owner@example.com"))
    route = create_route_with_gpx(owner)

    sign_out :user

    get download_route_path(route)

    assert_redirected_to new_user_session_path
  end

  test "save deep-copies a friend's route with its own gpx blob" do
    owner = User.create!(valid_user_attributes(email: "owner@example.com"))
    Friendship.connect!(owner, @user)
    route = create_route_with_gpx(owner, attrs: { description: "High-alpine", duration: 22_500 })

    assert_difference -> { @user.routes.count }, +1 do
      post save_route_path(route)
    end

    saved = @user.routes.sole
    assert_redirected_to route_path(saved)
    assert_equal "Saved \"#{route.title}\" to My Routes.", flash[:notice]
    assert_equal route.title, saved.title
    assert_equal route.description, saved.description
    assert_equal route.distance, saved.distance
    assert_equal route.duration, saved.duration
    # The copy owns its own map render too: same bytes, different storage row
    assert saved.static_map.attached?
    assert_not_equal route.static_map.blob.id, saved.static_map.blob.id
    assert_equal route.static_map.checksum, saved.static_map.checksum
    # Copy contract: fresh upload, not completed, no Drive lineage
    assert_equal "upload", saved.source
    assert_not saved.completed?
    assert_nil saved.google_drive_file_id
    # The copy owns its own blob: same bytes, different storage row
    assert saved.gpx_file.attached?
    assert_not_equal route.gpx_file.blob.id, saved.gpx_file.blob.id
    assert_equal route.gpx_file.checksum, saved.gpx_file.checksum
  end

  test "saved copy stays intact when the original route is destroyed" do
    owner = User.create!(valid_user_attributes(email: "owner@example.com"))
    Friendship.connect!(owner, @user)
    route = create_route_with_gpx(owner)

    post save_route_path(route)
    saved = @user.routes.sole

    route.destroy
    perform_enqueued_jobs

    assert saved.reload.gpx_file.attached?
    # The copy's own map render survives the original's destruction too.
    assert saved.static_map.attached?
    get download_route_path(saved)
    assert_response :success
    assert_match(/<gpx/i, response.body)
  end

  test "editing the saved copy never touches the original" do
    owner = User.create!(valid_user_attributes(email: "owner@example.com"))
    Friendship.connect!(owner, @user)
    route = create_route_with_gpx(owner, attrs: { duration: 22_500 })

    post save_route_path(route)
    saved = @user.routes.sole

    patch route_path(saved), params: { route: { title: "Renamed copy", duration: 7_200 }, from_detail: "1" }

    assert_redirected_to route_path(saved)
    assert_equal "Renamed copy", saved.reload.title
    assert_equal 7_200, saved.duration
    assert_equal "Mont Blanc ridge", route.reload.title
    assert_equal 1_800, route.duration # parse_gpx! derived it from the file
  end

  test "save 404s for a stranger" do
    owner = User.create!(valid_user_attributes(email: "owner@example.com"))
    route = owner.routes.create!(source: "upload", title: "Not mine")

    post save_route_path(route)

    assert_response :not_found
  end

  test "save deep-copies a public route for a signed-in stranger" do
    _owner, route = create_public_route("owner@example.com")
    stranger = User.create!(valid_user_attributes(email: "stranger@example.com"))
    sign_in stranger

    assert_difference -> { stranger.routes.count }, +1 do
      post save_route_path(route)
    end

    saved = stranger.routes.sole
    assert_redirected_to route_path(saved)
    assert_equal "Saved \"#{route.title}\" to My Routes.", flash[:notice]
    assert_equal route.title, saved.title
    # Copy contract: fresh upload owned by the stranger
    assert_equal "upload", saved.source
    assert_equal stranger, saved.user
  end

  test "save bounces a guest to sign-in" do
    _owner, route = create_public_route("owner@example.com")

    sign_out :user

    assert_no_difference -> { Route.count } do
      post save_route_path(route)
    end

    assert_redirected_to new_user_session_path
  end

  test "download as a friend streams the owner's gpx" do
    owner = User.create!(valid_user_attributes(email: "owner@example.com"))
    Friendship.connect!(owner, @user)
    route = create_route_with_gpx(owner)

    get download_route_path(route)

    assert_response :success
    assert_match(/attachment; filename="exploration\.gpx"/, response.headers["Content-Disposition"])
  end

  # Plain (no Accept header) requests resolve to the HTML format, so this
  # covers the no-JS fallback: the redirect re-render only happens when Turbo
  # streams are not available.
  test "update from the detail page redirects back to the route" do
    route = create_route_with_gpx(@user)

    patch route_path(route), params: { route: { title: "Renamed" }, from_detail: "1" }

    assert_redirected_to route_path(route)
    assert_equal "Renamed", route.reload.title
  end

  # Turbo submits the inline editors with the stream Accept header. The
  # response must carry only the fragments the committed field can leave
  # stale — never the gpx.studio iframe, or the map would reload after every
  # edit (RoutesController#update -> update_detail.turbo_stream.erb).
  test "update from the detail page streams fragments without re-rendering the map" do
    route = create_route_with_gpx(@user)

    patch route_path(route), params: { route: { title: "Renamed", duration: 7_200 }, from_detail: "1" },
          headers: { "ACCEPT" => Mime[:turbo_stream].to_s }

    assert_response :ok
    assert_equal Mime[:turbo_stream], response.media_type
    assert_match(/action="update" target="route-detail-crumb"/, response.body)
    assert_match(/action="replace" target="route-detail-stats"/, response.body)
    assert_no_match(/gpx\.studio/, response.body)
    assert_nil flash[:notice]
    assert_equal "Renamed", route.reload.title
    assert_equal 7_200, route.duration
  end

  test "title-only update from the detail page leaves the stats row untouched" do
    route = create_route_with_gpx(@user, attrs: { duration: 1_800 })

    patch route_path(route), params: { route: { title: "Renamed" }, from_detail: "1" },
          headers: { "ACCEPT" => Mime[:turbo_stream].to_s }

    assert_response :ok
    assert_match(/action="update" target="route-detail-crumb"/, response.body)
    assert_no_match(/action="replace" target="route-detail-stats"/, response.body)
  end

  test "invalid update from the detail page streams an empty 422" do
    route = create_route_with_gpx(@user, attrs: { duration: 1_800 })

    patch route_path(route), params: { route: { duration: -1 }, from_detail: "1" },
          headers: { "ACCEPT" => Mime[:turbo_stream].to_s }

    assert_response :unprocessable_entity
    assert_no_match(/<turbo-stream/, response.body)
    assert_equal 1_800, route.reload.duration
  end

  test "update rejects a negative duration" do
    route = create_route_with_gpx(@user, attrs: { duration: 1_800 })

    patch route_path(route), params: { route: { duration: -1 }, from_detail: "1" }

    assert_response :unprocessable_entity
    assert_equal 1_800, route.reload.duration
  end

  # ---- Phase 7: calendar-originated mutations ---------------------------------

  test "destroy from the calendar sidebar returns to the visited week" do
    route = create_route_with_gpx(@user)

    delete route_path(route), params: { from_calendar: "1", week: "2026-10-26" }

    assert_redirected_to calendar_path(week: "2026-10-26")
    assert_equal "Route \"#{route.title}\" deleted.", flash[:notice]
  end

  test "toggle_completed from the library keeps redirecting to the library" do
    route = create_route_with_gpx(@user)

    patch toggle_completed_route_path(route)

    assert_redirected_to routes_path
    assert_predicate route.reload, :completed?
  end

  test "the calendar chip tracks the route's next upcoming entry" do
    route = create_route_with_gpx(@user)
    @user.calendar_entries.create!(route: route, scheduled_on: Date.current - 7,
                                   start_time: "08:00", end_time: "09:00")
    upcoming = @user.calendar_entries.create!(route: route, scheduled_on: Date.current + 3,
                                              start_time: "08:00", end_time: "09:00")

    get route_path(route)

    assert_response :success
    assert_match "Added to #{upcoming.scheduled_on.strftime('%b %-d')}", response.body
  end

  # ---- Phase 0 capacity: bounded library picker state -----------------------

  test "index picker state prefers the upcoming entry over past rides" do
    route = create_route_with_gpx(@user)
    @user.calendar_entries.create!(route: route, scheduled_on: Date.current - 30,
                                   start_time: "07:00", end_time: "08:00")
    upcoming = @user.calendar_entries.create!(route: route, scheduled_on: Date.current + 10,
                                              start_time: "08:00", end_time: "09:00")

    get routes_path

    assert_response :success
    # Both picker forms on the route's card (allocate + remove) manage the
    # upcoming entry, never the past one.
    assert_select "input[type=hidden][name=entry_id][value=?]", upcoming.id.to_s, count: 2
  end

  test "index picker state falls back to the most recent past ride" do
    route = create_route_with_gpx(@user)
    older = @user.calendar_entries.create!(route: route, scheduled_on: Date.current - 20,
                                           start_time: "07:00", end_time: "08:00")
    recent = @user.calendar_entries.create!(route: route, scheduled_on: Date.current - 5,
                                            start_time: "09:00", end_time: "10:00")

    get routes_path

    assert_response :success
    assert_select "input[type=hidden][name=entry_id][value=?]", recent.id.to_s, count: 2
    assert_select "input[type=hidden][name=entry_id][value=?]", older.id.to_s, count: 0
  end

  test "rides outside the picker windows render the default chip" do
    route = create_route_with_gpx(@user)
    @user.calendar_entries.create!(route: route, scheduled_on: Date.current - 200,
                                   start_time: "07:00", end_time: "08:00")

    get routes_path

    assert_response :success
    # nil tracked entry -> blank entry_id on both forms = fresh booking.
    assert_select "input[type=hidden][name=entry_id]:not([value])", count: 2
  end

  test "library stats come from one SQL aggregate with the same values" do
    @user.routes.create!(source: "upload", title: "A", distance: 42.0, elevation_gain: 500)
    @user.routes.create!(source: "google_drive", title: "B", distance: 58.0, elevation_gain: 300,
                         google_drive_file_id: "abc")
    done = @user.routes.create!(source: "upload", title: "C", distance: 100.0, elevation_gain: 200)
    done.update!(completed: true)

    queries = 0
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
      queries += 1 if payload[:sql].to_s.start_with?("SELECT")
    end

    begin
      stats = RoutesController.new.send(:library_stats, @user.routes)
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end

    assert_equal 1, queries, "stats must be a single aggregate query"
    assert_equal 3, stats[:total_count]
    assert_equal 1, stats[:completed_count]
    assert_equal 200.0, stats[:total_distance]
    assert_equal 100.0, stats[:completed_distance]
    assert_equal 1000.0, stats[:total_elevation]
    assert_equal 200.0, stats[:completed_elevation]
    assert_equal 1, stats[:synced_count]
  end

  test "index cards carry per-route picker state with unique remove forms" do
    route = create_route_with_gpx(@user)
    create_route_with_gpx(@user, attrs: { title: "Other loop" })
    upcoming = @user.calendar_entries.create!(route: route, scheduled_on: Date.current + 3,
                                              start_time: "08:00", end_time: "09:00")

    get routes_path

    assert_response :success
    # Both cards render the icon-variant picker; the chip label target only
    # exists on the detail page's chip.
    assert_select "div[data-controller=calendar-picker]", count: 2
    assert_select "[data-calendar-picker-target=chipLabel]", count: 0
    # The card manages the route's tracked entry, not a shared stale one.
    assert_select %(input[name=scheduled_on][value="#{upcoming.scheduled_on.iso8601}"]), count: 1
    assert_select %(input[name=entry_id][value="#{upcoming.id}"]), count: 2 # Done (allocate) + Remove forms
    # Each popover's Remove must hit its own route's form.
    remove_ids = css_select("form.calendar-remove-form").map { |form| form["id"] }
    assert_equal 2, remove_ids.uniq.size
    assert_select %(button[form^="calendar-remove-form-"]), count: 2
  end

  test "RouteImagesWarmupJob enqueues only routes still missing a derivative" do
    warmed = create_route_with_gpx(@user)
    warmed.warm_static_map_variants
    pending = create_route_with_gpx(@user)

    assert_enqueued_jobs 1, only: ImageVariantsJob do
      RouteImagesWarmupJob.perform_now([ warmed.id, pending.id ])
    end
  end

  # ---- Step 2 thumbnails: POST /routes/:id/static_map -------------------------
  # The browser's hidden MapLibre renderer captures the PNG and POSTs it as
  # the raw request body (Content-Type: image/png).

  test "static_map attaches the posted png and answers with the thumb url" do
    route = create_route_with_gpx(@user)
    route.static_map.purge

    post static_map_route_path(route), params: static_map_png, headers: { "Content-Type" => "image/png" }

    assert_response :success
    route.reload
    assert route.static_map.attached?
    assert_equal "image/png", route.static_map.content_type
    assert_equal "static-map.png", route.static_map.filename.to_s
    assert_equal static_map_png, route.static_map.download
    assert_match route_static_map_path(route.static_map.blob.signed_id), response.parsed_body["thumb_url"]
  end

  test "static_map is idempotent and never overwrites an existing thumb" do
    route = create_route_with_gpx(@user)
    blob_id = route.static_map.blob.id

    post static_map_route_path(route), params: static_map_png, headers: { "Content-Type" => "image/png" }

    assert_response :no_content
    assert_equal blob_id, route.reload.static_map.blob.id
  end

  test "static_map rejects non-png bodies" do
    route = create_route_with_gpx(@user)
    route.static_map.purge

    post static_map_route_path(route), params: "not an image", headers: { "Content-Type" => "text/plain" }

    assert_response :unprocessable_entity
    assert_not route.reload.static_map.attached?
  end

  test "static_map rejects oversized bodies" do
    route = create_route_with_gpx(@user)
    route.static_map.purge

    post static_map_route_path(route),
         params: "x" * (RoutesController::MAX_THUMB_BYTES + 1),
         headers: { "Content-Type" => "image/png" }

    assert_response :unprocessable_entity
    assert_not route.reload.static_map.attached?
  end

  test "static_map refuses routes without a gpx" do
    route = @user.routes.create!(source: "upload", title: "Manual entry")

    post static_map_route_path(route), params: static_map_png, headers: { "Content-Type" => "image/png" }

    assert_response :unprocessable_entity
    assert_not route.reload.static_map.attached?
  end

  test "static_map also builds the WebP derivative of the fresh capture" do
    route = create_route_with_gpx(@user)
    route.static_map.purge

    assert_not route.static_map_thumb_ready?
    post static_map_route_path(route), params: static_map_png, headers: { "Content-Type" => "image/png" }

    assert_response :success
    # technote.IMG-PERFORMANCE.md §2: the one moment a thumb appears (single
    # route, small PNG) is transformed inline, so cards never serve the PNG.
    assert route.reload.static_map_thumb_ready?
  end

  test "static_map is owner-only" do
    owner = User.create!(valid_user_attributes(email: "owner@example.com"))
    route = create_route_with_gpx(owner)
    route.static_map.purge

    post static_map_route_path(route), params: static_map_png, headers: { "Content-Type" => "image/png" }

    assert_response :not_found
    assert_not route.reload.static_map.attached?
  end

  test "static_map bounces a guest to sign-in" do
    route = create_route_with_gpx(@user)
    route.static_map.purge

    sign_out :user

    post static_map_route_path(route), params: static_map_png, headers: { "Content-Type" => "image/png" }

    assert_redirected_to new_user_session_path
    assert_not route.reload.static_map.attached?
  end

  # ---- technote.CLIMBS-RATING.md: climbs + reviews on the detail page ---------

  test "show renders the climbs section with detected climbs from the gpx" do
    route = create_route_with_gpx(@user)

    get route_path(route)

    assert_response :success
    assert_select "section#route-detail-climbs"
    assert_match "Climbs", response.body
    # The uploaded fixture's parsed stats stay untouched; the climbs section
    # degrades to its empty state on a track without significant climbs.
    assert_match "No significant climbs were detected", response.body
  end

  test "show renders stored climb cards with category, stats and segments" do
    route = create_route_with_gpx(@user)
    route.route_climbs.create!(
      name: "Climb 1", category: "CAT 2", start_distance: 12.5, end_distance: 23.7,
      length: 11.2, start_elevation: 1875, peak_elevation: 2750, elevation_gain: 875,
      average_gradient: 7.8, maximum_gradient: 14.2, paved_percentage: nil,
      profile_data: {
        "segments" => [
          { "start_distance_km" => 12.5, "end_distance_km" => 13.74, "start_elevation_m" => 1875.0,
            "end_elevation_m" => 1966.0, "gradient" => 7.3, "category" => "moderate" }
        ]
      }
    )

    get route_path(route)

    assert_response :success
    assert_select "article.climb-card", count: 1
    assert_select ".climb-card__badge", text: "CAT 2"
    assert_match "Starts km 12.5", response.body
    assert_match "11.2", response.body
    assert_match "7.8%", response.body
    assert_match "+875", response.body
    assert_match "14.2%", response.body
    assert_match "Length", response.body
    # No surface source yet → the Unknown label, never an assumed value.
    assert_match "Surface: Unknown", response.body
    # The chart renders the stored gradient segment.
    assert_select "polygon.climb-card__seg--moderate"
    assert_select ".climb-card__seg-label", text: "7"
    # Carousel chrome only appears with more than one climb.
    assert_select "[data-controller~=climb-carousel]", count: 0
  end

  test "show renders the reviews section empty state before the first review" do
    route = create_route_with_gpx(@user)

    get route_path(route)

    assert_response :success
    assert_select "section#route-detail-reviews"
    assert_match "No reviews yet", response.body
    # The header chip stays hidden with zero reviews.
    assert_select "#route-detail-rating", count: 0
    # The Rate Route button opens the review modal.
    assert_select %(button[data-modal-open="rate-route-modal"])
    # The modal itself renders for the signed-in user with the calculated
    # overall rating and the three detailed groups.
    assert_select "#rate-route-modal[data-controller~=modal]"
    assert_select "#rate-route-modal [data-controller~=star-rating]"
    assert_select "#rate-route-modal [data-star-rating-target=group]", count: 3
    assert_match "Calculated from the three ratings below", response.body
  end

  test "show renders the rating chip, review cards and load-more link" do
    route = create_route_with_gpx(@user)
    11.times do |index|
      author = User.create!(valid_user_attributes(email: "rider#{index}@example.com"))
      route.route_reviews.create!(user: author, scenery_rating: index.even? ? 5 : 4,
                                  traffic_rating: 4, surface_rating: 5,
                                  review_text: "Feedback #{index}",
                                  bike_name: "Trek Émonda (34x32)",
                                  created_at: (index + 1).hours.ago)
    end

    get route_path(route)

    assert_response :success
    # Header chip with the aggregate + the three detailed averages.
    assert_select "#route-detail-rating"
    assert_match "(11 ratings)", response.body
    # First page of cards only (10), newest first — Feedback 0 is one hour
    # old, Feedback 10 is eleven hours old and belongs to page 2.
    assert_select "article.review-card", count: 10
    assert_match "Feedback 0", response.body
    assert_no_match(/Feedback 10/, response.body)
    assert_match "Rode on: Trek Émonda (34x32)", response.body
    # Pagination link into the turbo-stream index endpoint.
    assert_select %(#route-review-more a[data-turbo-stream])
    # None of the seeded reviews belong to the viewer: no edit affordance.
    assert_select ".review-card__edit", count: 0
  end

  test "show marks the viewer's own review with an edit affordance" do
    route = create_route_with_gpx(@user)
    route.route_reviews.create!(user: @user, scenery_rating: 4, traffic_rating: 4, surface_rating: 4)

    get route_path(route)

    assert_response :success
    assert_select ".review-card__edit[data-modal-open=rate-route-modal]", count: 1
    # The modal is prefilled with the saved review.
    assert_match 'value="4"', response.body
  end

  test "show renders sign-in links for guests instead of the rate triggers" do
    _owner, route = create_public_route("owner@example.com")
    sign_out :user

    get route_path(route)

    assert_response :success
    assert_select %(a.btn[href="#{new_user_session_path}"]), minimum: 1
    assert_select "#rate-route-modal", count: 0
  end

  private

  # Route with an attached, already parsed GPX file (metadata populated) and
  # a static map thumb, attached directly the way the browser capture would
  # leave it — the deep-copy tests below rely on the thumb travelling with
  # the copy.
  def create_route_with_gpx(user, attrs: {})
    user.routes.create!(attrs.reverse_merge(source: "upload", title: "Mont Blanc ridge")).tap do |route|
      route.gpx_file.attach(
        io: File.open(gpx_fixture_upload("exploration.gpx").path),
        filename: "exploration.gpx",
        content_type: "application/gpx+xml"
      )
      route.parse_gpx!
      route.static_map.attach(io: StringIO.new(static_map_png), filename: "static-map.png", content_type: "image/png")
      route.reload
    end
  end

  # Any PNG payload works: the endpoints store and stream blobs verbatim,
  # they never decode them. Reuses the avatar fixture's bytes.
  def static_map_png
    File.binread(Rails.root.join("test/fixtures/files/avatar.png"))
  end

  # Owner with a live public share and one scheduled — thus publicly
  # viewable — route with an attached, parsed GPX. Returns [owner, route].
  def create_public_route(owner_email)
    owner = User.create!(valid_user_attributes(email: owner_email))
    owner.update!(calendar_public: true)
    route = create_route_with_gpx(owner)
    owner.calendar_entries.create!(route: route, scheduled_on: Date.current + 2,
                                   start_time: "08:00", end_time: "09:00")
    [ owner, route ]
  end
end
