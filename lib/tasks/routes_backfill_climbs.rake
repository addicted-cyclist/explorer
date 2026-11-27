# frozen_string_literal: true

namespace :routes do
  desc "Backfill detected climbs for routes parsed before the climbs feature existed " \
       "(FORCE=1 recomputes every GPX-backed route, e.g. after detector threshold changes)"
  task backfill_climbs: :environment do
    # Idempotent scope: routes with a GPX but no climb rows yet, so
    # re-running retries exactly the routes a previous run could not read.
    # FORCE=1 widens the scope to every GPX-backed route — the wholesale
    # replace makes a recompute safe, and routes that legitimately have no
    # significant climbs simply stay empty.
    scope = Route.joins(:gpx_file_attachment)
    scope = scope.where.missing(:route_climbs) unless ENV["FORCE"] == "1"
    processed = updated = rows = failed = 0

    scope.find_each do |route|
      processed += 1
      climbs = Climbs::Detector.detect(route.track_coordinates)
      # The wholesale replace, at the association level: delete_all for the
      # derived rows, then per-row inserts. Association create! persists the
      # child rows only — routes.updated_at stays untouched, so library-card
      # fragment caches keyed on it survive the backfill (same principle as
      # the map-bounds/geometry backfills' update_columns).
      route.route_climbs.delete_all
      climbs.each { |attributes| route.route_climbs.create!(attributes) }
      rows += climbs.size
      updated += 1 if climbs.any?
    rescue StandardError => e
      failed += 1
      warn "Failed route ##{route.id} (#{route.title}): #{e.class} #{e.message}"
    end

    puts "Processed #{processed} routes: #{updated} with climbs (#{rows} climb rows stored), #{failed} failed."
  end
end
