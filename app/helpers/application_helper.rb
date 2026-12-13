module ApplicationHelper
  # Phase 12 — profile avatar. Renders the uploaded image when the user has
  # one, otherwise the initials block used everywhere else in the app. The
  # caller supplies the sized round wrapper (e.g. .account-avatar--lg or the
  # header chip); this helper only fills it.
  #
  # technote.IMG-PERFORMANCE.md — the img points at the cacheable
  # /avatars/:signed_id endpoint (ActiveStorage's default blob URL 302s to a
  # 5-minute signed disk URL, so the browser re-requested the photo on every
  # page view) and uses a srcset so a Retina screen gets the 192x192 WebP
  # while everyone else downloads the 96x96 one — a couple of KB either way,
  # instead of a multi-hundred-KB original. Explicit width/height plus
  # loading="lazy" keep list pages from shifting while the images arrive.
  def user_avatar(user, retina: true)
    return initials_for(user) unless user_avatar_attached?(user)

    blob = user.avatar.blob
    width, height = ImageVariants::AVATAR_SIZES.fetch(:thumb)
    options = {
      class: "account-avatar__img",
      alt: "",
      width: width,
      height: height,
      loading: "lazy",
      decoding: "async",
      draggable: false
    }
    if retina
      options[:srcset] = [
        "#{user_avatar_path(blob.signed_id)} 1x",
        "#{user_avatar_path(blob.signed_id, size: "2x")} 2x"
      ].join(", ")
    end

    image_tag user_avatar_path(blob.signed_id), **options
  end

  # True only for a persisted avatar attachment: a failed save leaves an
  # unsaved in-memory attachment behind, whose blob has no signed_id yet —
  # it must render (and behave) exactly like "no avatar".
  def user_avatar_attached?(user)
    attachment = user.avatar.attachment
    attachment.present? && attachment.persisted?
  end

  # The route thumb <img> for every card that shows one (library grid,
  # calendar sidebar, mobile week cards, friends cards), or nil when the
  # route has no static map — callers render their fallback icon instead.
  #
  # technote.IMG-PERFORMANCE.md — the capture is a 1440x480 PNG (250-700 KB).
  # The img points at the cacheable /route_thumbs/:signed_id endpoint, which
  # serves the 600x200 WebP derivative (~11 KB, ~27 KB at 2x) and falls back
  # to the original while a background warm-up job is still running. The
  # explicit width/height match the 3:1 box so the card never reflows (CLS),
  # and loading="lazy" keeps off-screen cards from fetching at all.
  def route_static_map_thumb(route, css_class)
    attachment = route.static_map.attachment
    return unless attachment.present? && attachment.persisted?

    blob = attachment.blob
    width, height = ImageVariants::ROUTE_THUMB_SIZES.fetch(:thumb)
    image_tag route_static_map_path(blob.signed_id),
              class: css_class,
              alt: "",
              width: width,
              height: height,
              loading: "lazy",
              decoding: "async",
              draggable: false,
              srcset: [
                "#{route_static_map_path(blob.signed_id)} 1x",
                "#{route_static_map_path(blob.signed_id, size: "2x")} 2x"
              ].join(", ")
  end

  private

  # The initials pip shared by every avatar slot. Kept in one place so the
  # variant and fallback branches of user_avatar render identically.
  def initials_for(user)
    tag.span calendar_initials(user), class: "account-avatar__initials", "aria-hidden": true
  end
end
