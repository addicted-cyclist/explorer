class RoutesController < ApplicationController
  # Privilege-sensitive actions stay owner-scoped; show/download/save open
  # up to accepted friends (read-only other-user detail view, Phase 6) and,
  # like the /c/:token share itself, to anyone at all while the route sits
  # on its owner's live public calendar (Phase 9: a scheduled route on a
  # public calendar is public — strangers and guests included).
  before_action :set_route, only: %i[edit update destroy toggle_completed static_map]
  before_action :set_viewable_route, only: %i[show download save]

  # show/download must open to guests for public-share routes. save stays
  # behind the Devise gate — a guest is bounced to sign-in, the same
  # "authorize to act" contract as the public calendar's Join. For private
  # routes, set_viewable_route restores the filter's bounce itself.
  skip_before_action :authenticate_user!, only: %i[show download]

  # Phase 0 capacity — the library picker's tracked-entry query used to load
  # the user's entire scheduling history on every index render. Bounded now:
  # rides within the planner horizon count as "upcoming", and a recent-past
  # window covers the "most recent" fallback. Anything older simply renders
  # the default "Add to calendar" chip — those entries stay fully manageable
  # on the calendar itself.
  PICKER_UPCOMING_HORIZON = 1.year
  PICKER_RECENT_PAST_WINDOW = 90.days

  # Step 2 thumbnail upload ceiling: a 1440x480 map render with the
  # attribution line lands well under 500 KB; anything larger is not a thumb.
  MAX_THUMB_BYTES = 2.megabytes

  def index
    # Both attachments preload: every library card renders the static map
    # thumb, one SELECT per table for the whole grid instead of per card.
    @routes = current_user.routes
                          .includes(:gpx_file_attachment, static_map_attachment: :blob)
                          .order(created_at: :desc)
    @stats = library_stats(@routes)
    @new_route = Route.new
    # Two bounded queries for the whole grid: each card's calendar button
    # tracks the route's next upcoming entry (else its most recent), so it can
    # commit a reschedule or a Remove without a reload.
    @calendar_entries_by_route = tracked_entries_by_route(@routes)
    # Step 2 thumbnails: routes the browser still has to render a thumb for
    # (parsed before the feature, or the capture failed last time). The
    # library_thumbs controller heals them client-side; attachments are
    # preloaded above, so this filter never queries per route.
    @pending_thumb_route_ids = @routes.filter_map do |route|
      route.id if route.gpx_file.attached? && !route.static_map.attached?
    end
  end

  # Phase 6 detail page: the owner gets the editable MY view, an accepted
  # friend gets the read-only OTHER view with Save Route (see show.html.erb).
  def show
    @is_owner = @route.user == current_user
    # The add-to-calendar chip tracks this route's next upcoming entry (the
    # route can be scheduled several times); with nothing upcoming it falls
    # back to the most recent one, so the popover keeps managing an entry.
    @calendar_entry =
      if @is_owner
        CalendarEntry.tracked_by_route(@route, current_user)
      end
    # technote.CLIMBS-RATING.md — climbs were detected at GPX-parse time
    # and live in their own table; the page only reads (hardest first —
    # HC → CAT 2 → CAT 3 → CAT 4 — the association's by_severity scope).
    @route_climbs = @route.route_climbs
    # Reviews: first page of the list (newest first) + the aggregates for
    # the header chip and the section summary, both one SQL round trip.
    # Reviews are family-wide: the original and every saved copy still
    # similar to it show the same list (Route#review_family_route_ids).
    family_route_ids = @route.review_family_route_ids
    @reviews = RouteReview.where(route_id: family_route_ids)
                          .includes(user: { avatar_attachment: :blob })
                          .order(created_at: :desc)
                          .limit(RouteReviewsController::PER_PAGE + 1)
    @rating_summary = @route.rating_summary
    @user_review = RouteReview.find_by(user: current_user, route_id: family_route_ids) if user_signed_in?
  end

  def edit
  end

  def create
    files = Array(params.dig(:route, :gpx_files)).compact_blank
    if files.empty?
      redirect_to upload_return_path, alert: "Choose at least one GPX file to upload." and return
    end

    # v0.13 — route prefix (design-refs/stitch_explorer_v0.13): the modal's
    # "Route prefix" field is prepended to every imported route's
    # filename-derived title, so one batch lands grouped by place/trip
    # ("[Da Nang] Classic 83km"). Transient form input, never persisted.
    prefix = params.dig(:route, :title_prefix).to_s.squish

    imported, failed = [], []

    files.each do |file|
      route = current_user.routes.build(
        source: "upload",
        title: prefixed_title(prefix, file.original_filename)
      )
      route.gpx_file.attach(io: file.tempfile, filename: file.original_filename, content_type: file.content_type)
      route.save!
      route.parse_gpx!
      imported << route
    rescue StandardError => e
      Rails.logger.warn("GPX import failed for #{file.original_filename}: #{e.class} #{e.message}")
      discard_failed_upload(route)
      failed << file.original_filename
    end

    # technote.IMG-PERFORMANCE.md §2 — thumbnail variants. Uploads do not
    # carry a static map yet (the browser's hidden MapLibre renderer POSTs
    # the capture to /routes/:id/static_map afterwards), so there is nothing
    # to transform here. The warm-up call below matters for routes that
    # arrive WITH a thumb — the Google Drive import path and any future
    # server-side capture — and keeps the two timing rules in one place:
    # a small batch (≤ SYNC_BATCH_THRESHOLD) is transformed inline, a bigger
    # one is queued so the request returns immediately. Until a queued
    # variant exists the cards render the original capture.
    if imported.size > ImageVariants::SYNC_BATCH_THRESHOLD
      RouteImagesWarmupJob.perform_later(imported.map(&:id))
    else
      imported.each(&:warm_static_map_variants)
    end

    if imported.any?
      notice = "Imported #{'route'.pluralize(imported.size)}: #{imported.map(&:title).join(', ')}."
      notice += " Failed: #{failed.join(', ')}." if failed.any?
      redirect_to upload_return_path, notice: notice
    else
      redirect_to upload_return_path, alert: "No routes were imported. Failed: #{failed.join(', ')}."
    end
  end

  # Deep-copies a friend's (or my own) route into my library — every column
  # is copied as a plain value and the GPX file gets a fresh blob, so the
  # copy and the original never share state (Route#deep_copy_for).
  def save
    saved = @route.deep_copy_for(current_user)
    saved.save!
    redirect_to route_path(saved), notice: "Saved \"#{saved.title}\" to My Routes."
  rescue ActiveRecord::RecordInvalid => e
    redirect_to route_path(@route), alert: "Could not save route: #{e.message}"
  end

  def update
    # The stream response re-renders the stats partial, which branches on
    # @is_owner like the show view does. set_route only ever finds the
    # current user's own routes, so detail-page editors are always the owner.
    @is_owner = true

    if @route.update(route_params)
      if params[:from_detail].present?
        # Inline editors on the detail page commit one field at a time and the
        # page answers with fragment streams (update_detail.turbo_stream.erb):
        # the gpx.studio iframe in _detail_map is never part of the response,
        # so the embedded map does not reload after every edit. The HTML
        # fallback (JS off) keeps the classic redirect re-render.
        respond_to do |format|
          format.turbo_stream { render :update_detail }
          format.html { redirect_to route_path(@route), notice: "Route updated." }
        end
      else
        respond_to do |format|
          # The library modal's stream template replaces the route card and
          # closes the modal in place; its HTML fallback lands in the library.
          format.turbo_stream
          format.html { redirect_to routes_path, notice: "Route updated." }
        end
      end
    else
      if params[:from_detail].present?
        # Validation failures also stay on the page without a full re-render:
        # update_detail's saved_change_to_* guards render an empty stream for
        # the 422, so the edited input keeps the user's text for correction.
        respond_to do |format|
          format.turbo_stream { render :update_detail, status: :unprocessable_entity }
          format.html { render :edit, status: :unprocessable_entity }
        end
      else
        render :edit, status: :unprocessable_entity
      end
    end
  end

  def destroy
    title = @route.title
    @route.destroy
    # Deleting from the calendar sidebar's kebab menu bounces back to the
    # visited week; library deletes keep landing in the library.
    if params[:from_calendar].present?
      redirect_to calendar_path(week: params[:week]), notice: "Route \"#{title}\" deleted."
    else
      redirect_to routes_path, notice: "Route \"#{title}\" deleted."
    end
  end

  # Library-only kebab action: flips the route's stored Done badge. The
  # calendar's per-entry checkboxes answer to CalendarsController
  # #toggle_completed instead (one-way entry → route sync).
  def toggle_completed
    @route.update!(completed: !@route.completed)
    notice = @route.completed ? "Marked \"#{@route.title}\" as completed." : "Marked \"#{@route.title}\" as not completed."
    redirect_to routes_path, notice: notice
  end

  def download
    unless @route.gpx_file.attached?
      redirect_to routes_path, alert: "No GPX file is attached to \"#{@route.title}\"." and return
    end

    send_data @route.gpx_file.download,
              filename: @route.gpx_file.filename.to_s,
              type: @route.gpx_file.content_type || "application/gpx+xml",
              disposition: "attachment"
  end

  # Step 2 thumbnails: the receiving end of the browser-side capture
  # (app/javascript/map/route_thumb_capture.js). The hidden offscreen MapLibre
  # renderer draws the route over the /map base style, canvas.toBlob()s the
  # PNG and POSTs it here as the raw request body. set_route makes this
  # owner-only: a forged POST can never attach a thumb to someone else's
  # route. Idempotent by contract — a route that already has a thumb answers
  # 204 and is never overwritten, so the blob's signed_id (and with it the
  # year-cached /route_thumbs URL and every fragment cache keyed on it)
  # stays stable. Failure paths answer 422 with a JSON message; the client
  # logs them and the card keeps its fallback icon until the next visit.
  def static_map
    return head :no_content if @route.static_map.attached?

    unless request.media_type == "image/png"
      return render json: { error: "Expected an image/png request body." }, status: :unprocessable_entity
    end
    if request.content_length.to_i > MAX_THUMB_BYTES
      return render json: { error: "Thumbnail exceeds the 2 MB limit." }, status: :unprocessable_entity
    end
    unless @route.gpx_file.attached?
      return render json: { error: "Only routes with an attached GPX get a thumb." }, status: :unprocessable_entity
    end

    bytes = request.body.read
    return render json: { error: "Empty request body." }, status: :unprocessable_entity if bytes.blank?

    @route.static_map.attach(
      io: StringIO.new(bytes),
      filename: "static-map.png",
      content_type: "image/png"
    )
    # technote.IMG-PERFORMANCE.md §2 — transform the fresh capture right away:
    # this is the one moment a thumb appears (one route at a time, one small
    # PNG), so the WebP derivative exists before the card's next render and no
    # background pass is needed. The response still carries the original
    # blob's signed id — the serving endpoint derives the variant from it.
    @route.warm_static_map_variants
    render json: { thumb_url: route_static_map_path(@route.static_map.blob.signed_id) }
  end

  private

  def set_route
    @route = current_user.routes.find(params[:id])
  end

  # Read access: the owner or one of their accepted friends — or anyone at
  # all while the route sits on its owner's live public share (routes on a
  # public calendar are public, guests included). Everyone else — a signed-in
  # stranger — gets the same 404 the scoped finds produce; a guest reaching a
  # private route is bounced to sign-in exactly like the Devise filter did
  # before show/download went public-capable.
  def set_viewable_route
    @route = Route.find(params[:id])
    return if @route.user == current_user || @route.user.friends_with?(current_user)
    return if @route.publicly_viewable?

    raise ActiveRecord::RecordNotFound if user_signed_in?

    redirect_to new_user_session_path
  end

  # The shared upload modal also opens from the calendar sidebar's "Import
  # new GPX" CTA; when it does (from_calendar=1 + week), land back on the
  # visited week instead of the library (same contract as destroy).
  def upload_return_path
    params[:from_calendar].present? ? calendar_path(week: params[:week]) : routes_path
  end

  def route_params
    params.require(:route).permit(:title, :description, :tier, :sport_type, :duration)
  end

  # v0.13 — route prefix: join the upload modal's prefix with the
  # filename-derived base title ("[Da Nang]" + "Classic 83km.gpx" ->
  # "[Da Nang] Classic 83km"). A blank (or whitespace-only) prefix keeps
  # the plain filename-derived title, so behavior is unchanged without one.
  def prefixed_title(prefix, filename)
    base = File.basename(filename.to_s, ".*").presence || "Untitled"
    prefix.present? ? "#{prefix} #{base}" : base
  end

  # Remove a route that failed mid-import so no broken rows or orphaned
  # blobs are left behind.
  def discard_failed_upload(route)
    if route.persisted?
      route.destroy
    elsif route.gpx_file.attached? && route.gpx_file.blob.persisted?
      route.gpx_file.blob.purge_later
    end
  end

  # Phase 0 capacity: resolve every card's picker state from two bounded
  # queries instead of the full entry history — the earliest ride inside
  # PICKER_UPCOMING_HORIZON wins; routes without one fall back to their most
  # recent ride within PICKER_RECENT_PAST_WINDOW. Same tracked-entry policy
  # as CalendarEntry.tracked_entry_from (upcoming-else-most-recent), minus
  # the unbounded load of every ride ever scheduled.
  def tracked_entries_by_route(routes)
    upcoming = current_user.calendar_entries
                           .where(route: routes,
                                  scheduled_on: Date.current..PICKER_UPCOMING_HORIZON.from_now.to_date)
                           .order(:scheduled_on, :start_time)
                           .group_by(&:route_id)
                           .transform_values { |entries| entries.min_by(&:calendar_sort_key) }

    recent = current_user.calendar_entries
                         .where(route: routes,
                                scheduled_on: PICKER_RECENT_PAST_WINDOW.ago.to_date...Date.current)
                         .order(scheduled_on: :desc, start_time: :desc)
                         .group_by(&:route_id)
                         .transform_values(&:first)

    recent.merge(upcoming)
  end

  # Phase 0 capacity: the stats bar aggregates in SQL (one query) instead of
  # iterating the whole loaded library in Ruby — it stays correct when the
  # grid later becomes paginated and scales past in-memory sums. CASE WHEN
  # keeps the conditional sums portable across SQLite / Postgres / MySQL.
  def library_stats(routes)
    total_count, completed_count, total_distance, completed_distance,
      total_elevation, completed_elevation, synced_count =
      # unscope(:order): an aggregate must not inherit the grid's ORDER BY —
      # Postgres rejects ORDER BY columns that aren't grouped/aggregated
      # (PG::GroupingError); SQLite would silently tolerate it.
      routes.unscope(:order).pick(
        Arel.sql("COUNT(*)"),
        Arel.sql("SUM(CASE WHEN completed THEN 1 ELSE 0 END)"),
        Arel.sql("COALESCE(SUM(distance), 0)"),
        Arel.sql("COALESCE(SUM(CASE WHEN completed THEN distance ELSE 0 END), 0)"),
        Arel.sql("COALESCE(SUM(elevation_gain), 0)"),
        Arel.sql("COALESCE(SUM(CASE WHEN completed THEN elevation_gain ELSE 0 END), 0)"),
        Arel.sql("SUM(CASE WHEN source = 'google_drive' THEN 1 ELSE 0 END)")
      )

    {
      total_count: total_count.to_i,
      completed_count: completed_count.to_i,
      total_distance: total_distance.to_f,
      completed_distance: completed_distance.to_f,
      total_elevation: total_elevation.to_f,
      completed_elevation: completed_elevation.to_f,
      synced_count: synced_count.to_i
    }
  end
end
