module CalendarsHelper
  # DOM id of a calendar day column — the target of the Turbo Stream fragment
  # swaps (allocate / update_entry / remove_entry / toggle_completed).
  def calendar_day_dom_id(date)
    "wc-day-#{date.strftime('%Y%m%d')}"
  end

  # Entries scheduled on +date+, within-day order (no start time sinks last).
  # Reads the controller-provided @week_entries so show views and stream
  # templates share one code path.
  def calendar_day_entries(date)
    @week_entries.select { |entry| entry.scheduled_on == date }.sort_by(&:calendar_sort_key)
  end

  # True when +entry+'s ride is already on my calendar — any of my copies of
  # that ride, however I joined it (the original, a friend's copy, the
  # share), not just a direct copy of this entry: the dock swaps to the
  # inert "Joined" button instead of the popover, matching the join guard's
  # ride identity. Reads the controller-provided @joined_entry_ids (nil
  # outside friend and public views).
  def calendar_entry_joined?(entry)
    @joined_entry_ids&.include?(entry.id) || false
  end

  # Ride-wide attendance for +entry+ — the friend-view popover's "<Author>
  # & N attending" line: :author is the ride's original entry (the join-tree
  # root — on a joined copy that is the original owner, not the copy's
  # owner) and :participants the number of distinct other riders on the same
  # ride anywhere in the join tree. Reads the controller-provided
  # @ride_attendance (nil outside the friend view), so the week render never
  # queries per card and stream templates can call it harmlessly.
  def calendar_ride_attendance(entry)
    (@ride_attendance || {})[entry.id] || { author: entry, participants: 0 }
  end

  # "Oct 19 – Oct 25, 2026" range label for the toolbar chip.
  def calendar_week_label(week_start)
    "#{week_start.strftime('%b %-d')} – #{(week_start + 6).strftime('%b %-d, %Y')}"
  end

  # Per-day distance chip: summed route kilometres ("0 km" on rest days).
  def calendar_day_km(entries)
    "#{format_distance(entries.sum { |entry| entry.route.distance.to_f })} km"
  end

  # Weekday/dow accent on cards, chips and day columns.
  def calendar_tier_class(tier)
    case tier
    when "Easy" then "c-success"
    when "Moderate" then "c-primary"
    when "Hard", "Alpine" then "c-accent"
    else "c-tertiary"
    end
  end

  # Toolbar "Today" shortcut only shows when another week is rendered.
  def calendar_off_week?(week_start)
    week_start != Date.current.beginning_of_week
  end

  # Nav/toolbar href for stepping weeks — public share, friend view aware.
  def calendar_week_path_for(week_start)
    if @is_public_view
      public_calendar_path(@owner.public_token, week: week_start.iso8601)
    elsif @is_friend_view
      friend_calendar_path(@friend.username, week: week_start.iso8601)
    else
      calendar_path(week: week_start.iso8601)
    end
  end

  # ---- Phase 9 — public share view ------------------------------------------

  # The calendar's owner for the rendered view — public share, friend, or me.
  # Headers, avatars and titles all read from this one accessor.
  def calendar_view_user
    return @owner if @is_public_view
    return @friend if @is_friend_view

    current_user
  end

  # True when the rendered week view is read-only (a friend's calendar or a
  # public share): no drag-and-drop, no editors, no library management.
  def calendar_read_only?
    @is_friend_view.present? || @is_public_view.present?
  end

  # Public, capability-tokenized GPX download URL (signed blob id — no auth).
  # The share view routes downloads through gpx_files#show instead of the
  # auth-gated routes#download. Nil when the route has no attached file.
  def calendar_public_gpx_path(route)
    return unless route.gpx_file.attached?

    gpx_file_path(route.gpx_file.blob.signed_id, route.gpx_file.filename.to_s)
  end

  # ---- Phase 8 — mobile weekly calendar -----------------------------------

  # DOM id of a mobile weekly calendar day panel — the .mob-wc mirror of
  # calendar_day_dom_id, target of the same Turbo Stream repaints
  # (allocate / update_entry / remove_entry / toggle_completed / join).
  def calendar_mobile_day_dom_id(date)
    "mob-week-day-#{date.strftime('%Y%m%d')}"
  end

  # Compact week range for the mobile nav pill ("Oct 19 – 25"; the month is
  # spelled out again when the week straddles two months).
  def calendar_week_label_short(week_start)
    week_end = week_start + 6
    if week_start.month == week_end.month
      "#{week_start.strftime('%b %-d')} – #{week_end.strftime('%-d')}"
    else
      "#{week_start.strftime('%b %-d')} – #{week_end.strftime('%b %-d')}"
    end
  end

  # Mobile day-strip chip: summed route kilometres ("108.4k") or "Rest" on
  # empty days.
  def calendar_day_km_short(date)
    km = calendar_day_entries(date).sum { |entry| entry.route.distance.to_f }
    km.zero? ? "Rest" : "#{format_distance(km)}k"
  end

  # Day the mobile layout opens on: the first planned day of the week, else
  # today when the rendered week contains it, else the week start.
  def calendar_mobile_initial_date
    planned = (@week_start..(@week_start + 6)).detect { |date| calendar_day_entries(date).any? }
    today = Date.current if Date.current.between?(@week_start, @week_start + 6)
    today || planned || @week_start
  end

  # ISO dates with scheduled entries in the rendered week — booked-day dots
  # for the mobile schedule sheet's month grid.
  def calendar_booked_dates_json
    @week_entries.map { |entry| entry.scheduled_on.iso8601 }.uniq.to_json
  end

  # Mobile page title, mirroring the desktop hero heading.
  def calendar_title
    if @is_public_view
      "#{@owner.name}'s Calendar"
    elsif @is_friend_view
      "#{@friend.name}'s Calendar"
    else
      "My Calendar"
    end
  end

  # Short display name ("Marc") for the mobile friend-view headers.
  def calendar_short_name(user)
    user.name.to_s.split(" ").first.presence || user.username
  end

  # Two-letter avatar initials (header widget, friends list).
  def calendar_initials(user)
    "#{user.first_name[0].to_s.upcase}#{user.last_name[0].to_s.upcase}"
  end

  # ---- Phase 0 capacity — fragment caching ----------------------------------

  # Fragment key for a sidebar card's body (tier badge, map thumb, metrics
  # footer). That markup is a pure function of the route and identical across
  # my / friend / public views, so it caches once per route and is shared by
  # every viewer and every week render. `route` expands to its cache_key, so
  # any edit bumps updated_at and invalidates the fragment automatically.
  # The card head (title, GPX button, kebab menu) must stay out of the
  # fragment: it branches per view mode and its button_to forms embed
  # session-scoped CSRF tokens that would 422 every other user's submits.
  def wc_sidebar_body_cache_key(route)
    # v2: the thumb markup changed from the inline SVG route thread to the
    # static map <img>; Redis-backed production fragments must not outlive
    # the feature, so the literal is versioned to invalidate them.
    # v3: the static map <img> became a WebP srcset with explicit dimensions
    # (technote.IMG-PERFORMANCE.md).
    [ route, "wc-sidebar-body-v3" ]
  end

  # Fragment key for the shared metrics + track thumb partial (mobile route
  # and entry cards, friends page cards, my-map drawer card template).
  # class_prefix MUST be in the key: the cached markup embeds prefix-scoped
  # class names (mob-wc vs friends vs mymap-card), and leaving it out made
  # the first-rendered card style leak into every other card style. `route`
  # expands to its cache_key, so any edit bumps updated_at and invalidates
  # the fragment automatically. linked flags the link-wrapped variant: the
  # bare (link-less) markup caches under its own literal so a bare and a
  # linked render of the same route + prefix can never share a fragment.
  def card_metrics_thumb_cache_key(route, class_prefix, linked: true)
    # v2: the cached link no longer renders stray username/week anchor
    # attributes; Redis-backed production fragments must not outlive the
    # template fix, so the literal is versioned to invalidate them.
    # v3: the thumb markup changed from the inline SVG route thread to the
    # static map <img>.
    # v4: the static map <img> became a WebP srcset with explicit dimensions
    # (technote.IMG-PERFORMANCE.md).
    [ route, class_prefix, linked ? "card-metrics-thumb-v4" : "card-metrics-thumb-v4-bare" ]
  end
end
