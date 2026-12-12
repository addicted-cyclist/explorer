class ApplicationRecord < ActiveRecord::Base
  primary_abstract_class

  # ---- image variants (technote.IMG-PERFORMANCE.md) ----------------------
  #
  # `variant_ready?(attachment, recipe)` answers "can the WebP derivative be
  # served right now?" from metadata only: no processing is triggered, so it
  # is safe to call from a view for every card on a page. Views fall back to
  # the original attachment while it is false (a batch upload's queued work
  # still running, or a source the transformer rejected).
  #
  # +recipe+ is the transformation hash for that variant (see ImageVariants);
  # it is also the key ActiveStorage derives its variation digest from, which
  # is what makes this lookup exact.
  def variant_ready?(attachment, recipe)
    blob = attachment.blob
    # An unsaved attachment (a failed save) has no persisted blob yet: the
    # variant cannot exist, and asking for its record would raise.
    return false unless attachment.persisted? && blob.persisted?

    # `image` is the variant's own blob, materialized from its variant
    # record — nil until the derivative exists. Reading it is metadata only.
    attachment.variant(recipe).image.present?
  rescue ActiveStorage::FileNotFoundError
    false
  end
end
