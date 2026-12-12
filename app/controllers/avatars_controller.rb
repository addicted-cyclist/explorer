# frozen_string_literal: true

# Cacheable avatar serving for every place user_avatar renders (header chip,
# calendar pips, account page). ActiveStorage's default blob URL 302s to a
# 5-minute signed disk URL, which defeats browser caching: each page view
# re-requested the photo. This endpoint streams the bytes itself and stamps a
# year-long immutable cache on the response — the browser fetches each avatar
# exactly once, then answers every repeat view from its own cache with zero
# requests back to ActiveStorage.
#
# technote.IMG-PERFORMANCE.md: the served bytes are the 96x96 (1x) / 192x192
# (2x) WebP variant, not the original upload — a phone photo is ~1.2 MB while
# the derivative is a couple of KB. While a variant is still missing the
# original is streamed instead, so an image is never broken.
#
# The URL is keyed by the blob's signed_id (+ the requested size), so a
# re-upload lands on a new URL and stale bytes are impossible (same contract
# as GpxFilesController, whose signed-id streaming this mirrors). A variant's
# own signed_id is accepted too, so caches warmed against a variant URL keep
# working. Public by capability token: the public calendar renders the owner's
# avatar pip to anonymous visitors.
class AvatarsController < ApplicationController
  skip_before_action :authenticate_user!

  # The Retina variant name; anything else falls back to 1x.
  VARIANT_NAMES = { "2x" => :thumb_2x }.freeze
  DEFAULT_VARIANT = :thumb

  def show
    blob = ActiveStorage::Blob.find_signed(params[:signed_id])
    raise ActiveRecord::RecordNotFound unless blob

    # The requested blob is either the user's avatar upload (the normal case)
    # or one of its variants (a variant's own signed id, accepted so URLs
    # cached against a variant keep working). Resolving the source upload is
    # also the authorization check: a signed id for any other attachment —
    # a GPX, a route thumb — resolves to nil and 404s.
    avatar_blob = source_avatar_blob(blob)
    raise ActiveRecord::RecordNotFound if avatar_blob.nil?

    # Serve the WebP derivative when it exists; otherwise fall back to the
    # original upload (already a validated JPG/PNG/WebP image). The variant is
    # never *built* here — a page render must not wait on image processing.
    derivative = variant_image(avatar_blob, params[:size]) || avatar_blob

    # Signed ids are immutable, so the payload can be cached aggressively.
    # `immutable` additionally tells the browser it never needs to revalidate:
    # zero requests until the avatar (and with it the URL) changes.
    response.headers["Cache-Control"] = "public, max-age=#{1.year.to_i}, immutable"

    send_data derivative.download,
              filename: derivative.filename.to_s,
              type: derivative.content_type.presence || "image/webp",
              disposition: "inline"
  rescue ActiveSupport::MessageVerifier::InvalidSignature
    head :not_found
  end

  private

  # The user avatar upload a signed id addresses, whether the id belongs to
  # the upload itself or to one of its variants. nil for anything else.
  def source_avatar_blob(blob)
    return blob if user_avatar_blob?(blob)

    ActiveStorage::VariantRecord.find_by(blob_id: blob.id)&.blob.then do |source|
      source if source && user_avatar_blob?(source)
    end
  end

  def user_avatar_blob?(blob)
    ActiveStorage::Attachment.exists?(blob_id: blob.id, record_type: "User", name: "avatar")
  end

  # The processed variant's backing blob, or nil while it has not been built.
  #
  # `variation_digest` is the public digest of a variant record's
  # transformations — the same value `attachment.variant(recipe)` looks up — so
  # comparing it against the digest of the requested recipe answers
  # "is the WebP ready?" with one indexed read and no transformer call.
  def variant_image(blob, size_param)
    name = VARIANT_NAMES.fetch(size_param.to_s, DEFAULT_VARIANT)
    digest = variation_digest(ImageVariants.avatar_variants.fetch(name))
    blob.variant_records.find_by(variation_digest: digest)&.image
  end

  def variation_digest(recipe)
    ActiveStorage::Variation.new(recipe).digest
  end
end
