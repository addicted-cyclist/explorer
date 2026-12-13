# technote.IMG-PERFORMANCE.md §2/§3 — the fan-out for a whole set of routes:
# one ImageVariantsJob per route, so a 200-route import spreads over the
# worker pool instead of tying up a single job for minutes.
#
# Two callers:
#   * RoutesController#create — batch uploads above SYNC_BATCH_THRESHOLD;
#   * `rake images:warm:async` — the queued form of the mandatory backfill.
#
# Only routes whose derivative is still missing are enqueued, which makes
# re-running it (or re-uploading the same files) cheap and idempotent.
class RouteImagesWarmupJob < ApplicationJob
  queue_as :default

  # Caps how many routes one invocation enqueues, so a stray full-table scope
  # cannot flood the queue.
  MAX_BATCH = 5_000

  def perform(route_ids = nil)
    scope = Route.where.not(static_map_attachment: nil)
    scope = scope.where(id: route_ids) if route_ids.present?

    pending = scope.includes(static_map_attachment: :blob)
                   .limit(MAX_BATCH)
                   .select(&:static_map_thumb_pending?)

    pending.each { |route| ImageVariantsJob.perform_later("Route", route.id) }
    pending.size
  end
end
