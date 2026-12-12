# technote.IMG-PERFORMANCE.md §2/§3 — build WebP image variants off the
# request path: route thumbs for batch uploads (> SYNC_BATCH_THRESHOLD routes)
# and both images for the backfill of legacy records.
#
# Accepts one id or a list of ids (ActiveJob serializes plain integers fine),
# so a backfill can hand over a slice of records per job instead of one job per
# row.
#
# The job is idempotent: ActiveStorage's variant record is keyed by
# [blob, variation_digest], so a second run reuses the existing derivative and
# only pays a metadata read. Records deleted between enqueue and perform are
# skipped silently — nothing is broken, there is nothing to do.
class ImageVariantsJob < ApplicationJob
  queue_as :default

  retry_on StandardError, wait: :polynomially_longer, attempts: 3

  # +model+ is "User" (avatars) or "Route" (static map thumbs); +ids+ an id or
  # an array of ids.
  def perform(model, ids)
    klass = model.to_s == "User" ? User : Route
    Array(ids).each do |id|
      record = klass.find_by(id: id)
      next if record.nil?

      if record.is_a?(User)
        record.warm_avatar_variants
      else
        record.warm_static_map_variants
      end
    end
  end
end
