# frozen_string_literal: true

# technote.IMG-PERFORMANCE.md — image variant pipeline.
#
# Every list page (My routes, My friends, the calendar sidebar, the mobile
# week cards) used to render the ORIGINAL attachments: 1440x480 client-captured
# PNG thumbs (250-700 KB each) and full-resolution avatars (up to 1.2 MB). A
# library of a few dozen routes therefore pulled tens of megabytes per visit.
# The fix is ActiveStorage variants — resized, cropped, WebP-converted
# derivatives served instead of the originals — so the numbers in this file are
# the whole performance contract. Change them here, never inline in views.
#
# Resolution order (same convention as config/initializers/map.rb):
# credentials → ENV → default.
module ImageVariants
  module_function

  # ---- transformer ------------------------------------------------------
  #
  # Which image tool ActiveStorage drives. The project runs on vips everywhere:
  # libvips is what the Docker image, CI and dev machines install, because it
  # streams (low memory, no per-image subprocess) while ImageMagick forks a
  # process per operation. vips also needs libvips >= 8.13: Active Storage 7.2
  # calls Vips.block_untrusted(true) for untrusted uploads and refuses to boot
  # on older versions.
  #
  # MiniMagick is still present in Gemfile.lock — image_processing declares it
  # as a plain runtime dependency — but it is never loaded.
  def processor
    value = Rails.application.credentials.dig(:image_variants, :processor).presence ||
            ENV["IMAGE_VARIANT_PROCESSOR"].presence ||
            "vips"
    value.to_sym
  end

  # ---- geometry ---------------------------------------------------------
  #
  # Route thumbs: 3:1, 1x and 2x (Retina). The client-captured source is
  # 1440x480, so both targets only ever downscale.
  ROUTE_THUMB_WIDTH = 600
  ROUTE_THUMB_HEIGHT = 200

  # Avatars: 1:1, centre-cropped (the account hint asks for a square; a
  # portrait photo keeps its middle band — where faces sit — instead of being
  # letterboxed), 1x and 2x.
  AVATAR_SIZE = 96

  # An upload of more than this many routes hands variant generation to
  # background jobs instead of blocking the HTTP request (technote §2).
  SYNC_BATCH_THRESHOLD = 5

  # Width/height per variant name, for the explicit <img> attributes that keep
  # the browser from reflowing a card while the image loads (CLS).
  ROUTE_THUMB_SIZES = {
    thumb: [ ROUTE_THUMB_WIDTH, ROUTE_THUMB_HEIGHT ],
    thumb_2x: [ ROUTE_THUMB_WIDTH * 2, ROUTE_THUMB_HEIGHT * 2 ]
  }.freeze

  AVATAR_SIZES = {
    thumb: [ AVATAR_SIZE, AVATAR_SIZE ],
    thumb_2x: [ AVATAR_SIZE * 2, AVATAR_SIZE * 2 ]
  }.freeze

  # WebP encoder quality (0-100). 80 is the sweet spot for the technote's
  # targets — measured on a photo-like source through this very pipeline:
  # 600x200 route thumb ≈ 11 KB (2x ≈ 27 KB, budget 45 KB) and a 96x96 avatar
  # ≈ 1.3 KB (2x ≈ 3.6 KB, budget 15 KB).
  def quality
    (Rails.application.credentials.dig(:image_variants, :quality) ||
     ENV["IMAGE_VARIANT_QUALITY"] ||
     80).to_i
  end

  # ---- variant recipes --------------------------------------------------
  #
  # A recipe is a plain transformation hash handed to
  # `attachment.variant(<recipe>)`. Two constraints shape it:
  #
  #   * the output format must be the `:format` key, because that is where
  #     ActiveStorage looks it up (`Variation#format`) before running the
  #     transform. A `convert` step would leave the variation format at the
  #     blob's own default and raise "Invalid variant format".
  #   * the encoder quality is passed through image_processing's `saver:` option,
  #     which becomes the WebP saver's `Q` argument. It must NOT be passed as a
  #     top-level `quality:` key: image_processing turns every recipe key into a
  #     pipeline operation, and vips has no `quality` operation — it raises
  #     `VipsOperation: class "quality" not found`. (MiniMagick does have one,
  #     which is why the older recipe happened to work there.)
  #
  #     `saver:` needs no addition to ActiveStorage's whitelist, because
  #     `supported_image_processing_methods` is only enforced for the
  #     :mini_magick processor — see ImageProcessingTransformer#operations.
  #
  # Recipes are memoized: they are frozen hashes reused by every model call.
  def self.route_thumb_variants
    @route_thumb_variants ||= {
      # Crop-resize to the exact 3:1 box; the source is a map render, so no
      # colour tricks — the route line must stay readable.
      thumb: route_thumb(ROUTE_THUMB_WIDTH, ROUTE_THUMB_HEIGHT).freeze,
      thumb_2x: route_thumb(ROUTE_THUMB_WIDTH * 2, ROUTE_THUMB_HEIGHT * 2).freeze
    }.freeze
  end

  def self.avatar_variants
    @avatar_variants ||= {
      thumb: avatar(AVATAR_SIZE).freeze,
      thumb_2x: avatar(AVATAR_SIZE * 2).freeze
    }.freeze
  end

  # One 3:1 derivative.
  def route_thumb(width, height)
    webp_recipe.merge(resize_to_fill: [ width, height ])
  end

  # One 1:1 derivative.
  def avatar(size)
    webp_recipe.merge(resize_to_fill: [ size, size ])
  end

  # Shared WebP encoding settings every recipe starts from.
  def webp_recipe
    { format: :webp, saver: { quality: quality } }
  end
end

# Rails reads this at boot; ActiveStorage's transformer picks the matching
# image_processing backend for every variant it builds.
Rails.application.config.active_storage.variant_processor = ImageVariants.processor

# ---- fail-fast backend check ------------------------------------------
# image_processing picks the backend lazily (at the first transform, deep in
# ActiveStorage's transformer), so a missing libvips shows up as a swallowed
# LoadError inside warm_*_variants and surfaces only as strange assertion
# failures. Verify the chosen backend once, at boot, so CI and production
# crash loudly and early instead.
if ImageVariants.processor == :vips
  begin
    require "vips"
    fail "libvips >= 8.6 required (got #{Vips.version_string})" unless Vips.at_least_libvips?(8, 6)
    fail "libvips has no WebP encoder" unless Vips.get_suffixes.include?(".webp")
  rescue LoadError => e
    raise "IMAGE_VARIANT_PROCESSOR=vips but libvips cannot be loaded: #{e.message}. " \
          "Install it (apt: libvips42, docker: libvips, macOS: brew install vips) " \
          "or switch IMAGE_VARIANT_PROCESSOR."
  end
end
