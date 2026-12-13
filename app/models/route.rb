class Route < ApplicationRecord
  belongs_to :user
  # This route's review family (nil: never copied, or its track diverged
  # from the family's founding ride) — see RouteGroup.
  belongs_to :route_group, optional: true

  has_one_attached :gpx_file
  # Thumbnail: a real map crop with the route drawn on it, rendered by the
  # browser's hidden MapLibre instance (Step 2 — see
  # app/javascript/map/route_thumb_capture.js) and stored as a blob via
  # POST /routes/:id/static_map. Cards render it through the cacheable
  # /route_thumbs/:signed_id endpoint; routes without one (parsed before the
  # feature existed, or every capture attempt failed) show the fallback
  # route icon until a later visit heals them.
  #
  # technote.IMG-PERFORMANCE.md: the capture is a 1440x480 PNG (250-700 KB).
  # Cards render the WebP :thumb variants (~11 KB / ~27 KB at 2x) declared in
  # ImageVariants.route_thumb_variants instead; see #static_map_thumb_ready?
  # and RouteImagesWarmupJob.
  has_one_attached :static_map
  has_many :calendar_entries, dependent: :destroy
  # Route planner collections (technote.ROUTE-DRAW.md §3/§9, §12): RW and
  # POIs stay two SEPARATE collections, each destroyed with the route.
  has_many :routing_waypoints, -> { order(:position) }, dependent: :destroy, inverse_of: :route
  has_many :pois, class_name: "RoutePoi", dependent: :destroy, inverse_of: :route
  # technote.CLIMBS-RATING.md: detected climbs (backend-computed, rewritten
  # whenever the GPX track changes; read back hardest-first via by_severity)
  # and rider reviews (one per user per route). Both die with the route.
  has_many :route_climbs, -> { by_severity }, dependent: :destroy, inverse_of: :route
  has_many :route_reviews, dependent: :destroy

  # Difficulty label shown as the primary badge on library cards
  TIERS = %w[Easy Moderate Hard Alpine].freeze

  # Routing profiles the planner can draw with (§4). Stored on the route so
  # reopening an existing route restores the previously selected profile.
  ROUTING_PROFILES = %w[road gravel mtb].freeze
  DEFAULT_ROUTING_PROFILE = "road"

  # Editor seeding for routes never drawn in the planner (uploads, imports):
  # the stored track is split into slices of at most this much ground
  # distance, with a Routing Waypoint seeded at every cut. A drag then only
  # ever recalculates its local slice — with a single start→finish segment,
  # dragging either end (on a loop the two sit close together) would rebuild
  # the whole ride into a small path. The waypoint count is capped, so very
  # long tracks stretch the spacing instead of flooding the map with markers.
  PLANNER_SEED_SEGMENT_M = 10_000.0
  PLANNER_SEED_MAX_WAYPOINTS = 25

  validates :title, presence: true, length: { maximum: 200 }
  validates :source, inclusion: { in: %w[upload google_drive drawn], allow_nil: true }
  validates :tier, inclusion: { in: TIERS, allow_nil: true }
  validates :sport_type, length: { maximum: 40 }, allow_nil: true
  validates :routing_profile, inclusion: { in: ROUTING_PROFILES, allow_nil: true }

  # Moving time in seconds, parsed from the GPX and editable on the detail
  # page (drives the derived moving pace — see #moving_pace).
  validates :duration, numericality: { only_integer: true, greater_than_or_equal_to: 0, allow_nil: true }

  SOURCES = %w[upload google_drive drawn].freeze

  # Source predicates used by the library cards and import stats
  def google_drive?
    source == "google_drive"
  end

  def upload?
    source == "upload"
  end

  # Drawn in the Route Planner (technote.ROUTE-DRAW.md) — the GPX is
  # generated from the calculated geometry rather than uploaded.
  def drawn?
    source == "drawn"
  end

  # ---- Route planner (technote.ROUTE-DRAW.md) ------------------------------

  # The planner editor state for this route (§2.2: opening an existing route
  # loads geometry, RWs, SPs, POIs and the profile) — the exact JSON shape
  # the frontend planner boots from. Routes that have been through the
  # planner ship the persisted planner_geometry and their RW rows. Routes
  # that were never drawn (uploads, imports) have no planner collections —
  # their stored GPX track is split into editor slices with a Routing
  # Waypoint seeded at every cut, so the editor opens with the real line,
  # ready to edit: dragging any point only ever recalculates its local
  # slice.
  def planner_state
    geometry = planner_geometry.is_a?(Hash) ? planner_geometry : {}
    if drawn? || planner_geometry.is_a?(Hash)
      waypoints = routing_waypoints.map { |waypoint| { id: waypoint.id, lat: waypoint.lat, lon: waypoint.lon } }
      segments = Array(geometry["segments"]).map { |segment| segment["points"] }
    else
      waypoints, segments = seeded_editor_track
    end
    {
      route_id: id,
      title: title,
      profile: routing_profile || DEFAULT_ROUTING_PROFILE,
      loop: geometry["loop"].present?,
      waypoints: waypoints,
      pois: pois.map { |poi| poi_state(poi) },
      segments: segments
    }
  end

  # Editor geometry for a route never drawn in the planner (uploads,
  # imports): the stored GPX track downsampled to the saver's per-segment
  # limit (the editor hands the same geometry back on save, so nothing it
  # ships may exceed what the saver accepts), then split with a Routing
  # Waypoint seeded at every cut. The cuts are exact track points and
  # adjacent slices share them, so the union rebuilds the ride
  # byte-for-byte; on the next save the seeds become real waypoint rows
  # like any user-placed one (§6.1: the editor state is the full truth).
  def seeded_editor_track
    track = track_coordinates
    return [ [], [] ] if track.size < 2

    track = Map::TrackGeometry.downsample(track, Planner::RouteSaver::MAX_SEGMENT_POINTS)
    cuts = Map::TrackGeometry.split_indexes(
      track, max_segment_m: PLANNER_SEED_SEGMENT_M, max_segments: PLANNER_SEED_MAX_WAYPOINTS - 1
    )
    waypoints = cuts.map do |index|
      point = track[index]
      { id: nil, lat: point[1], lon: point[0] }
    end
    [ waypoints, cuts.each_cons(2).map { |from, to| track[from..to] } ]
  end

  def poi_state(poi)
    state = {
      id: poi.id, lat: poi.lat, lon: poi.lon,
      title: poi.title, description: poi.description,
      external_url: poi.external_url
    }
    # The cacheable blob URL only while an image is attached; the editor
    # keeps new uploads client-side until Save.
    state[:image_url] = rails_blob_path(poi.image) if poi.image.attached?
    state
  end

  def rails_blob_path(blob)
    Rails.application.routes.url_helpers.rails_blob_path(blob, only_path: true)
  end


  # ---- Thumbnail variants (technote.IMG-PERFORMANCE.md) --------------------
  # Cards show the WebP :thumb derivative of the client-captured PNG. Two
  # call sites care whether it exists:
  #   * views — via #static_map_thumb_ready?, to fall back to the original
  #     attachment while a batch upload's queued work is still running;
  #   * the warm-up jobs / backfill — via #static_map_thumb_pending?, which is
  #     also true for a route whose thumb has not been captured yet.

  # True when the WebP thumb can be served right now (metadata read only).
  def static_map_thumb_ready?
    variant_ready?(static_map, ImageVariants.route_thumb_variants.fetch(:thumb))
  end

  # True when a thumb exists but its WebP derivative has not been built yet —
  # exactly the work ImageVariantsJob has to do.
  def static_map_thumb_pending?
    return false unless static_map.attached?

    !static_map_thumb_ready?
  end

  # Builds both thumb variants now (called from the synchronous branch of
  # RoutesController#create for small batches). Never raises: a thumb that
  # cannot be transformed is logged and the card keeps rendering the original
  # PNG — an upload must not fail over a derivative.
  def warm_static_map_variants
    return unless static_map.attached?

    ImageVariants.route_thumb_variants.each_value do |recipe|
      static_map.variant(recipe).processed
    rescue StandardError => e
      Rails.logger.warn("Route #{id} thumb variant failed: #{e.class}: #{e.message}")
    end
  end

  # ---- Public visibility (Phase 9 share) ----------------------------------
  # A route scheduled on its owner's calendar is readable by anyone —
  # friends on /calendar/:username, and any stranger or guest holding the
  # share link — while the owner's calendar share is live. Unscheduled
  # library routes (and everything, once the share is switched off or the
  # ride is removed from the calendar) stay owner/friend-only.
  # RoutesController gates the detail page and GPX download on this.
  def publicly_viewable?
    user.calendar_public? && calendar_entries.exists?(user_id: user_id)
  end

  # ---- Map page (technote.MYMAP-FEATURE.md) -------------------------------
  # Routes that are public under the Phase 9 share rules — the same contract
  # as #publicly_viewable? expressed in SQL, so MapsController can select
  # other users' public routes for the viewport query without loading any
  # private library rows. A route is public when its owner's calendar share
  # is live AND the route is scheduled on that owner's own calendar.
  scope :publicly_visible, lambda {
    joins(:user)
      .where(users: { calendar_public: true })
      .where(<<~SQL.squish)
        EXISTS (
          SELECT 1 FROM calendar_entries ce
          WHERE ce.route_id = routes.id AND ce.user_id = routes.user_id
        )
      SQL
  }

  # Routes the map can actually draw: a GPX is attached and the bounding box
  # was captured by the parse (backfill task covers routes parsed before the
  # columns existed). NULL bounds drop out of the viewport comparisons below
  # on their own; the explicit joins keep the intent obvious.
  scope :with_track, lambda {
    joins(:gpx_file_attachment).where.not(min_lat: nil)
  }

  # Geographic-viewport intersection for the map's public-routes query
  # (§5.1): the route's bounding box overlaps the requested rect. Latitudes
  # always use the plain overlap test; longitudes branch because MapLibre
  # bounds may cross the antimeridian (west > east, e.g. 175 → -170), which
  # no single AND-clause can match. West/east may exceed ±180 after the
  # client's wrap normalization — such views stay over-inclusive, never
  # under-inclusive, so no route can be wrongly hidden. Pairs with LIMIT in
  # the controller (§5: never return the whole public collection).
  scope :intersecting_viewport, lambda { |west, south, east, north|
    lon_match =
      if west > east
        "(max_lon >= :west OR min_lon <= :east)"
      else
        "(max_lon >= :west AND min_lon <= :east)"
      end
    where(
      "#{lon_match} AND max_lat >= :south AND min_lat <= :north",
      west: west, east: east, south: south, north: north
    )
  }

  # ---- Deep copy (save to library, calendar join) ------------------------
  # Attributes carried onto a deep copy: the parsed GPX facts and display
  # metadata, plus everything the Route Planner persisted (§9) so a joined
  # drawn ride stays fully editable in the joiner's library. Ownership,
  # timestamps, source and the completed flag reset.
  DEEP_COPY_ATTRIBUTES = %w[
    title description distance elevation_gain elevation_loss min_elevation
    max_elevation duration tier sport_type routing_profile planner_geometry
  ].freeze

  # Build (unsaved) a duplicate of this route owned by +owner+. The GPX file
  # and the static map thumb are re-attached byte-for-byte under the copy's
  # own blobs, so the copy and the original never share state — editing,
  # re-uploading or deleting one can never affect the other. Call save! on
  # the result.
  def deep_copy_for(owner)
    owner.routes.build(
      attributes.slice(*DEEP_COPY_ATTRIBUTES).merge(
        "source" => drawn? ? "drawn" : "upload",
        "completed" => false
      )
    ).tap do |copy|
      # Buffer the bytes up front: the copy's uploads are deferred until its
      # save!, by which time a Tempfile opened here would already be closed.
      # GPX files and map renders are small, so buffering is safe.
      if gpx_file.attached?
        copy.gpx_file.attach(
          io: StringIO.new(gpx_file.download),
          filename: gpx_file.filename,
          content_type: gpx_file.content_type
        )
      end

      if static_map.attached?
        copy.static_map.attach(
          io: StringIO.new(static_map.download),
          filename: static_map.filename,
          content_type: static_map.content_type
        )
      end

      copy_planner_collections(copy)
      # The copy's GPX bytes are identical, so its detected climbs are too:
      # plain attribute row copies keep the copy fully rendered without
      # re-running detection over the blob (technote.CLIMBS-RATING.md).
      route_climbs.each do |climb|
        copy.route_climbs.build(climb.attributes.except("id", "route_id", "created_at", "updated_at"))
      end

      enroll_in_review_group(copy)
    end
  end

  # ---- Review family (saved copies of one ride share their reviews) --------

  # Ids of the routes whose reviews this route shows: its review family —
  # the routes enrolled in the same RouteGroup (the original plus every
  # saved copy whose track never diverged) — or just itself when the route
  # has none. Controllers build review lists, aggregates and the rate
  # modal's prefill on it (one indexed query).
  def review_family_route_ids
    route_group_id ? self.class.where(route_group_id: route_group_id).ids : [ id ]
  end

  # Membership re-check when this route's track is rewritten (the Route
  # Planner's save is the only track-changing write on an existing route):
  # the route leaves its review family once the new line drops below the
  # similarity coefficient of the family's founding track, and its own
  # reviews stop flowing to the family and vice versa. A line that cannot
  # be judged (degenerate input, a group without a reference) never
  # detaches — fail-open, the same as a family-less route keeping its
  # reviews.
  def detach_from_review_group_unless_similar(line)
    return if route_group_id.nil?

    reference = route_group&.reference_geometry&.dig("coordinates")
    return if reference.blank? || line.blank?
    return if Map::TrackSimilarity.similar?(reference, line)

    # Persist right away (update_column: metadata-only — no validations, no
    # updated_at bump): the planner saver calls this inside its own
    # transaction, and standalone callers get a durable detach without
    # having to remember a save.
    update_column(:route_group_id, nil)
  end

  # Average speed in km/h implied by distance and moving time. Derived on the
  # fly — the detail page's linked Est. Duration / Moving Pace inputs both
  # just rewrite +duration+. Nil when either input is missing or zero.
  def moving_pace
    return if distance.blank? || distance.zero? || duration.blank? || duration.zero?

    distance / (duration / 3600.0)
  end

  # Moving time used for calendar end-time math. Zero/nil durations (GPX
  # files without usable timestamps) fall back to the 1-hour default —
  # `0.presence` is 0, so a bare `duration.presence || default` would compute
  # end == start and trip the entry's end-time validation.
  DEFAULT_MOVING_DURATION = 1.hour

  def moving_duration
    duration.to_i.positive? ? duration : DEFAULT_MOVING_DURATION
  end

  # Parse the attached GPX file and populate stats fields
  def parse_gpx!
    return unless gpx_file.attached?

    gpx_file.open do |file|
      gpx = GPX::GPXFile.new(gpx_file: file.path)
      self.distance = gpx.distance&.to_f
      self.duration = gpx.duration&.to_i

      elevations = gpx.tracks.flat_map(&:points).map(&:elevation).compact
      if elevations.any?
        self.min_elevation = elevations.min
        self.max_elevation = elevations.max
        # GPS altitude jitter must be smoothed away before the delta sums,
        # or every wiggle is counted as phantom climb/descent. The same
        # ElevationStats math serves the Route Planner's drawn routes, so an
        # uploaded and a drawn ride always agree on what a metre of climbing
        # is.
        smoothed = Map::ElevationStats.smooth(elevations)
        self.elevation_gain = Map::ElevationStats.gain(smoothed)
        self.elevation_loss = Map::ElevationStats.loss(smoothed)
      end

      # The full-resolution track as [lon, lat, ele] triplets — bounds and
      # the stored map geometry derive from this one array. (Step 2: thumbs
      # are captured client-side after upload — see
      # app/javascript/map/route_thumb_capture.js — never during the parse.)
      points = gpx.tracks.flat_map(&:points).filter_map do |point|
        next unless point.lon && point.lat

        [ point.lon, point.lat, point.elevation ]
      end
      # Map page (technote.MYMAP-FEATURE.md §5.1): capture the bounding box
      # from the very same trackpoints the thumb renders, so the viewport
      # query never has to open GPX blobs to know where a route lives.
      assign_map_bounds(points)
      # Map page (§5/§9): the downsampled line + profile chart are derived
      # once here and persisted in map_geometry, so map requests never parse
      # GPX blobs and cache warmth cannot change their latency.
      # Presentation-only: the stats above remain full-series computations
      # and nothing ever reads map_geometry back into them.
      self.map_geometry = Map::TrackGeometry.build(points)

      # technote.CLIMBS-RATING.md §3.5: climbs are detected when the track
      # enters/changes — never on page requests. points are already in hand.
      replace_climbs_from(points)

      self.title ||= gpx.name.presence || self.title.presence || gpx_file.filename&.base.presence || "Untitled Route"
      save!
    end
  end

  # ---- Climbs & reviews (technote.CLIMBS-RATING.md) ------------------------

  # Re-run climb detection over +points+ ([lon, lat, ele] triplets) and
  # replace this route's climb rows wholesale. Called from parse_gpx!
  # (uploads/imports) and the Route Planner's saver — in both, the caller
  # saves the route right after, which persists the built rows; that also
  # keeps a brand-new (unsaved) route working. A track without usable
  # elevations clears the rows — no stale climbs may outlive their source.
  def replace_climbs_from(points)
    climbs = Climbs::Detector.detect(points)
    route_climbs.destroy_all if persisted?
    climbs.each { |attributes| route_climbs.build(attributes) }
  rescue Climbs::Detector::Error => e
    # Detection must never fail an upload: log and leave the previous
    # rows (or none) in place — identical degradation to a failed map parse.
    Rails.logger.warn("Climb detection failed for route #{id}: #{e.class}: #{e.message}")
  end

  # Aggregate rating summary in one SQL round trip: [count, avg_overall,
  # avg_scenery, avg_traffic, avg_surface] — the detail page's header chip
  # and the reviews summary. Reviews are family-wide
  # (#review_family_route_ids): the original and its saved copies share one
  # set of aggregates. Averages are nil with no reviews.
  def rating_summary
    RouteReview.where(route_id: review_family_route_ids).pick(
      Arel.sql("COUNT(*)"),
      Arel.sql("AVG((scenery_rating + traffic_rating + surface_rating) / 3.0)"),
      Arel.sql("AVG(scenery_rating)"),
      Arel.sql("AVG(traffic_rating)"),
      Arel.sql("AVG(surface_rating)")
    )
  end

  # All usable trackpoints as [lon, lat, ele] triplets read fresh from the
  # stored GPX — the geometry source for the map backfills and the map
  # feature's self-heal (technote §5: GeoJSON is generated server-side; the
  # browser never downloads raw GPX files). Streams the document once via
  # Map::TrackExtractor instead of building the gpx gem's full point tree —
  # ~0.2s per multi-megabyte track instead of ~1.2s. ele is nil for
  # trackpoints without an <ele> element; the elevation profile filters
  # those out. Empty (not nil) without a GPX, so callers can iterate
  # unconditionally.
  def track_coordinates
    return [] unless gpx_file.attached?

    gpx_file.open { |file| Map::TrackExtractor.extract(file) }
  end

  # The stored bounding box as a GeoJSON-style [west, south, east, north]
  # array, or nil before the GPX has been parsed (bounds columns are set
  # only by parse_gpx! / the backfill task).
  def bounds_array
    return if min_lat.nil? || min_lon.nil?

    [ min_lon, min_lat, max_lon, max_lat ]
  end

  # Bounding-box column assignments for +coords+ ([lon, lat(, ele)] tuples) —
  # shared by parse_gpx! and the map-bounds backfill task so both write
  # identical values.
  def self.map_bounds_from(coords)
    lons = coords.map(&:first)
    lats = coords.map { |coord| coord[1] }
    {
      min_lon: lons.min, max_lon: lons.max,
      min_lat: lats.min, max_lat: lats.max
    }
  end

  private

  # Store the track's geographic bounding box (§5.1). coords are [lon, lat]
  # pairs; empty input (no usable trackpoints) leaves the columns nil, which
  # with_track and the viewport query treat as "not on the map".
  def assign_map_bounds(coords)
    return if coords.blank?

    assign_attributes(Route.map_bounds_from(coords))
  end

  # Enroll +copy+ in this route's review family: the GPX bytes are copied
  # byte-for-byte, so the copy is similar by construction. The family's
  # founding track is materialized lazily — the first copy creates the
  # RouteGroup (reference = this route's stored line) and enrolls this
  # route as its founding member. A route whose track line cannot be
  # derived (no map geometry, no parseable GPX) never forms a family and
  # keeps strictly per-route reviews.
  def enroll_in_review_group(copy)
    group = route_group || create_review_group!
    return if group.nil?

    copy.route_group = group
  end

  # Create this route's review group with its current line as the founding
  # reference, enrolling this route as the founding member. update_column
  # (not update!): a metadata-only write with no validations to run that
  # must not bump updated_at (library-card fragment caches key on it).
  def create_review_group!
    return if new_record?

    line = review_group_reference_line
    return if line.blank?

    group = RouteGroup.create!(reference_geometry: { "coordinates" => line })
    self.route_group_id = group.id
    update_column(:route_group_id, group.id)
    group
  end

  # The founding track for a new review group: the stored map line, derived
  # fresh from the GPX when the route predates the geometry columns. Never
  # raises: a family that cannot be founded simply does not exist — the
  # same graceful degradation as the map geometry self-heal.
  def review_group_reference_line
    geometry = map_geometry
    return geometry["coordinates"] if geometry.is_a?(Hash) && geometry["coordinates"].present?
    return [] unless gpx_file.attached?

    Map::TrackGeometry.build(track_coordinates)["coordinates"].to_a
  rescue StandardError => e
    Rails.logger.warn("Review group reference derivation failed for route #{id}: #{e.class}: #{e.message}")
    []
  end

  # Deep-copy the Route Planner collections (technote.ROUTE-DRAW.md §9) onto
  # +copy+: ordered RW and POIs with their metadata and imagery. Plain row
  # copies — the copy owns its own planner state exactly like it owns its own
  # GPX bytes, so editing one can never move the other's waypoints.
  def copy_planner_collections(copy)
    key_map = {}
    routing_waypoints.each do |waypoint|
      duplicate = copy.routing_waypoints.build(lat: waypoint.lat, lon: waypoint.lon, position: waypoint.position)
      key_map[waypoint.id] = duplicate
    end
    pois.each do |poi|
      duplicate = copy.pois.build(
        lat: poi.lat, lon: poi.lon, title: poi.title,
        description: poi.description, external_url: poi.external_url,
        routing_waypoint: poi.routing_waypoint && key_map[poi.routing_waypoint.id]
      )
      next unless poi.image.attached?

      duplicate.image.attach(
        io: StringIO.new(poi.image.download),
        filename: poi.image.filename,
        content_type: poi.image.content_type
      )
    end
  end
end
