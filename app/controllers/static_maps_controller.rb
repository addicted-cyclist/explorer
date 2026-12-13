# frozen_string_literal: true

# Cacheable serving of the route static map thumb (the image the browser's
# hidden MapLibre renderer captured after upload — see
# app/javascript/map/route_thumb_capture.js) for every card that shows one:
# the library grid, the calendar sidebar, the mobile week cards and the
# friends page. Mirrors
# AvatarsController: ActiveStorage's default blob URL 302s to a 5-minute
# signed disk URL, which defeats browser caching inside fragment-cached cards
# — this endpoint streams the bytes itself and stamps a year-long immutable
# cache on the response, so each thumb is fetched exactly once. The URL is
# keyed by the blob's signed_id (+ the requested size), so a regenerated image
# lands on a new URL and stale bytes are impossible. Public by capability
# token: the public calendar share renders thumbs to anonymous visitors.
#
# technote.IMG-PERFORMANCE.md: the served bytes are the 600x200 (1x) /
# 1200x400 (2x) WebP variant, not the 1440x480 PNG capture (250-700 KB →
# ~11 KB / ~27 KB). While a variant is still missing the original capture is
# streamed instead, so a thumb is never broken while the backfill or a queued
# warm-up job is still running.
class StaticMapsController < ApplicationController
  skip_before_action :authenticate_user!

  # The Retina variant name; anything else falls back to 1x.
  VARIANT_NAMES = { "2x" => :thumb_2x }.freeze
  DEFAULT_VARIANT = :thumb

  def show
    blob = ActiveStorage::Blob.find_signed(params[:signed_id])
    raise ActiveRecord::RecordNotFound unless blob

    # The requested blob is either the captured static map (the normal case)
    # or one of its variants. Resolving the source attachment is also the
    # authorization check: this endpoint can never be tricked into streaming
    # a GPX (or any other attachment) by crafting a signed id for it.
    source_blob = source_static_map_blob(blob)
    raise ActiveRecord::RecordNotFound if source_blob.nil?

    derivative = variant_image(source_blob, params[:size]) || source_blob

    # Signed ids are immutable, so the payload can be cached aggressively.
    # `immutable` additionally tells the browser it never needs to revalidate:
    # zero requests until the image (and with it the URL) changes.
    response.headers["Cache-Control"] = "public, max-age=#{1.year.to_i}, immutable"

    send_data derivative.download,
              filename: derivative.filename.to_s,
              type: derivative.content_type.presence || "image/webp",
              disposition: "inline"
  rescue ActiveSupport::MessageVerifier::InvalidSignature
    head :not_found
  end

  private

  # The route static-map upload a signed id addresses, whether the id belongs
  # to the upload itself or to one of its variants. nil for anything else.
  def source_static_map_blob(blob)
    return blob if route_static_map_blob?(blob)

    ActiveStorage::VariantRecord.find_by(blob_id: blob.id)&.blob.then do |source|
      source if source && route_static_map_blob?(source)
    end
  end

  def route_static_map_blob?(blob)
    ActiveStorage::Attachment.exists?(blob_id: blob.id, record_type: "Route", name: "static_map")
  end

  # The processed variant's backing blob, or nil while it has not been built.
  #
  # `variation_digest` is the public digest of a variant record's
  # transformations — the same value `attachment.variant(recipe)` looks up — so
  # comparing it against the digest of the requested recipe answers
  # "is the WebP ready?" with one indexed read and no transformer call.
  def variant_image(blob, size_param)
    name = VARIANT_NAMES.fetch(size_param.to_s, DEFAULT_VARIANT)
    digest = variation_digest(ImageVariants.route_thumb_variants.fetch(name))
    blob.variant_records.find_by(variation_digest: digest)&.image
  end

  def variation_digest(recipe)
    ActiveStorage::Variation.new(recipe).digest
  end
end
