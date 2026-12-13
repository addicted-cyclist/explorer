module RoutesHelper
  include ActionView::Helpers::NumberHelper

  # 428.4 -> "428.4", 1240.0 -> "1,240.0"; nil -> an em dash
  def format_distance(km)
    return "&mdash;".html_safe if km.blank?

    number_with_precision(km, precision: 1, delimiter: ",")
  end

  # 1240.0 -> "+1,240" (design shows a leading plus on elevation figures)
  def format_elevation(meters)
    return "&mdash;".html_safe if meters.blank? || meters.zero?

    "+#{number_with_delimiter(meters.round)}"
  end

  # 11220 -> "3h 7m", 2700 -> "45 min", nil/0 -> an em dash
  def format_duration(seconds)
    return "&mdash;".html_safe if seconds.blank? || seconds.zero?

    hours = (seconds / 3600).round
    minutes = ((seconds % 3600) / 60).round
    if seconds >= 3600
      "#{hours}h #{minutes}m"
    else
      "#{minutes} min"
    end
  end

  # 86400 -> "1 day ago" (Rails helper) with an em dash fallback
  def uploaded_ago(route)
    return "&mdash;".html_safe if route.created_at.blank?

    time_ago_in_words(route.created_at)
  end

  def sport_type_label(route)
    route.sport_type.presence || "Road bike"
  end

  # 30.0 -> "30", 27.5 -> "27.5"; nil/0 -> an em dash (design: plain km/h)
  def format_pace(kmh)
    return "&mdash;".html_safe if kmh.blank? || kmh.zero?

    rounded = kmh.round(1)
    (rounded % 1).zero? ? rounded.round.to_s : rounded.to_s
  end

  # 22500 -> "6h 15m", 2700 -> "45m"; nil/0 -> "" (input value / compact label)
  def format_duration_input(seconds)
    return "" if seconds.blank? || seconds.zero?

    hours, remainder = seconds.divmod(3600)
    minutes = (remainder / 60.0).round
    hours += 1 if minutes == 60
    minutes = 0 if minutes == 60
    if hours.positive?
      minutes.positive? ? "#{hours}h #{minutes}m" : "#{hours}h"
    else
      "#{minutes}m"
    end
  end

  # "Tier 1 - Easy" … select pairs; the model stores the plain tier name
  def tier_options
    Route::TIERS.each_with_index.map { |tier, index| [ "Tier #{index + 1} - #{tier}", tier ] }
  end

  # ---- Climbs & reviews (technote.CLIMBS-RATING.md) -------------------------

  # 11.2 -> "11.2"; nil -> an em dash (climb lengths)
  def format_km(km)
    return "&mdash;".html_safe if km.blank?

    number_with_precision(km, precision: 1, delimiter: ",")
  end

  # 7.8 -> "7.8%"; nil -> an em dash (gradients)
  def format_gradient(pct)
    return "&mdash;".html_safe if pct.blank?

    "#{number_with_precision(pct, precision: 1)}%"
  end

  # 875.0 -> "875"; 1240 -> "1,240" (chart boundary elevations)
  def format_meters(m)
    return "&mdash;".html_safe if m.blank?

    number_with_delimiter(m.round)
  end

  # A one-decimal aggregate (4.9333 -> "4.9"); nil -> an em dash
  def format_rating(value)
    return "&mdash;".html_safe if value.blank?

    number_with_precision(value, precision: 1)
  end

  # Sep 14, 2025 (review submission dates)
  def format_review_date(review)
    review.created_at.strftime("%b %-d, %Y")
  end

  # Five material-symbol stars whose fill tracks +value+ (0..5): full,
  # half and empty renders. The caller sizes/colors via the wrapper class.
  def rating_stars(value, icon_size: 16)
    stars = (1..5).map do |index|
      fill = if value >= index
               1
      elsif value >= index - 0.5
               0.5
      else
               0
      end
      tag.span("star", class: "material-symbols-outlined",
                       style: "font-variation-settings: 'FILL' #{fill}; font-size: #{icon_size}px")
    end
    safe_join(stars)
  end

  # Start times offered by the calendar picker (half hours intervals)
  def calendar_start_time_options
    (0..23).flat_map { |hour| [ sprintf("%02d:00", hour), sprintf("%02d:30", hour) ] }
  end

  # Src for the gpx.studio iframe embed (technote Phase 6 integration code).
  # The embed fetches the GPX cross-origin, so it must point at the
  # CORS-enabled public /gpx/ endpoint rather than the authed blob URL.
  def gpx_studio_embed_src(route)
    return unless route.gpx_file.attached?

    options = {
      files: [ gpx_file_url(route.gpx_file.blob.signed_id, route.gpx_file.filename.to_s) ],
      directionMarkers: true,
      theme: "light"
    }
    "https://gpx.studio/embed?options=#{URI.encode_www_form_component(options.to_json)}"
  end

  # ---- Phase 0 capacity — fragment caching ----------------------------------

  # Fragment key for the library card's thumbnail (map thumb + source
  # overlay) — a pure function of the route. `route` expands to its
  # cache_key, so any edit bumps updated_at and invalidates the fragment.
  # The "Uploaded X ago" overlay stays outside the fragment:
  # time_ago_in_words is time-dependent and a cached label would freeze.
  def route_card_thumb_cache_key(route)
    # v2: the thumb markup changed from the inline SVG route thread to the
    # static map <img>; Redis-backed production fragments must not outlive
    # the feature, so the literal is versioned to invalidate them.
    # v3: the img now carries a WebP srcset (600x200 / 1200x400) plus
    # width/height/loading="lazy" (technote.IMG-PERFORMANCE.md).
    [ route, "route-card-thumb-v3" ]
  end

  # Fragment key for the card's badges, title, description and metrics —
  # also route attrs only. The footer must stay out of cached fragments:
  # the picker's per-route entry state changes with calendar allocations,
  # and the kebab menu's forms embed session-scoped CSRF tokens that would
  # 422 every other user's submits when served from a shared cache.
  def route_card_body_cache_key(route)
    [ route, "route-card-body" ]
  end

  def gpx_studio_embed_allow
    "loopback-network https://gpx.studio" if Rails.env.local?
  end
end
