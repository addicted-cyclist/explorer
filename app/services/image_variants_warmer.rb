# technote.IMG-PERFORMANCE.md §3 — backfill of the missing image derivatives.
#
# Everything that shipped before the variants existed needs them built once:
# legacy avatars (full-resolution uploads) and every route thumb captured as a
# raw 1440x480 PNG. The work is defined by exactly one predicate — "the
# attachment exists and its WebP variant record does not" — which makes the
# backfill idempotent: a re-run (or a second deployment) only retries what is
# still missing, including images a previous run could not transform.
#
# Runs in two modes:
#   * inline — transform in this process, for a controlled one-off run;
#   * queued — hand the same work to ImageVariantsJob batches, which is what a
#     large production library should use (the GoodJob worker drains it in the
#     background, exactly like a batch upload).
class ImageVariantsWarmer
  # Records per queued job. Small enough that one failing image cannot hold up
  # a large chunk, large enough to keep the queue short.
  BATCH_SIZE = 200

  Result = Struct.new(:avatars, :routes, keyword_init: true)

  # Records whose derivative is missing. Both scopes preload the attachment +
  # blob, so the readiness check costs one variant-record read per record and
  # never a query per card. Arrays (not relations): the predicate is Ruby-side
  # by design — "is the variant record there?" is not expressible in SQL
  # against the attachment table alone.

  def self.pending_avatars
    User.joins(:avatar_attachment)
        .includes(avatar_attachment: :blob)
        .reject(&:avatar_thumb_ready?)
  end

  def self.pending_routes
    Route.where.not(static_map_attachment: nil)
         .includes(static_map_attachment: :blob)
         .select(&:static_map_thumb_pending?)
  end

  # Builds every missing variant now and returns how many records were
  # processed. Failures are logged per record by the warm_* methods and simply
  # stay in the pending scope for the next run.
  def self.warm_inline
    avatars = 0
    pending_avatars.each do |user|
      user.warm_avatar_variants
      avatars += 1
    end

    routes = 0
    pending_routes.each do |route|
      route.warm_static_map_variants
      routes += 1
    end

    Result.new(avatars: avatars, routes: routes)
  end

  # Enqueues the same work in batches; returns the enqueued record counts.
  def self.warm_async
    avatars = enqueue_batches(ImageVariantsWarmer.pending_avatar_ids, "User")
    routes = enqueue_batches(ImageVariantsWarmer.pending_route_ids, "Route")
    Result.new(avatars: avatars, routes: routes)
  end

  def self.pending_avatar_ids
    pending_avatars.map(&:id)
  end

  def self.pending_route_ids
    pending_routes.map(&:id)
  end

  def self.enqueue_batches(ids, model)
    ids.each_slice(BATCH_SIZE).sum do |slice|
      ImageVariantsJob.perform_later(model, slice)
      slice.size
    end
  end
  private_class_method :enqueue_batches
end
