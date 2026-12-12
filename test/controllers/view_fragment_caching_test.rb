# frozen_string_literal: true

require "test_helper"

# Phase 0 capacity — fragment caching of the heavy, form-free card bodies
# (track SVG + metrics). The test environment runs with caching off, so
# these tests switch it on against an isolated memory store and restore the
# previous configuration afterwards.
class ViewFragmentCachingTest < ActionDispatch::IntegrationTest
  setup do
    @user = User.create!(valid_user_attributes)
    sign_in @user
    @route = @user.routes.create!(source: "upload", title: "Cached ridge", duration: 1_800)

    @previous_caching = ActionController::Base.perform_caching
    @previous_store = ActionController::Base.cache_store
    ActionController::Base.perform_caching = true
    ActionController::Base.cache_store = ActiveSupport::Cache::MemoryStore.new

    @cache_hits = []
    @subscriber = ActiveSupport::Notifications.subscribe("cache_read.active_support") do |*, payload|
      @cache_hits << payload[:key].to_s if payload[:hit]
    end
  end

  teardown do
    ActiveSupport::Notifications.unsubscribe(@subscriber)
    ActionController::Base.perform_caching = @previous_caching
    ActionController::Base.cache_store = @previous_store
  end

  test "calendar sidebar serves cached card bodies on repeat renders" do
    get calendar_url
    assert_response :success
    assert_empty sidebar_body_hits, "cold render must only write fragments"

    get calendar_url
    assert_response :success
    assert_not_empty sidebar_body_hits, "second render must hit the cached sidebar bodies"
    assert_match "Cached ridge", response.body
    assert_match "wc-route-card__metrics", response.body # cached body markup intact
  end

  test "a route edit invalidates its cached card bodies" do
    get calendar_url
    assert_response :success

    # tier feeds the cached body (sidebar + mobile card), not the uncached head
    @route.update!(tier: "Hard")

    get calendar_url
    assert_response :success
    assert_match "Hard", response.body # versioned cache key: no staleness
    assert_no_match "Unrated", response.body
  end

  test "routes library serves cached card fragments on repeat renders" do
    get routes_url
    assert_response :success

    get routes_url
    assert_response :success
    assert_not_empty library_card_hits, "second library render must hit cached card fragments"
    assert_match "Cached ridge", response.body
  end

  test "friends page renders friends-prefixed classes, not cached mob-wc ones" do
    pal = User.create!(valid_user_attributes(email: "pal@example.com"))
    Friendship.connect!(pal, @user)
    ride = pal.routes.create!(title: "Shared Loop", completed: true, duration: 1_800)
    pal.calendar_entries.create!(route: ride, scheduled_on: Date.current,
                                 start_time: Time.current.change(hour: 7),
                                 end_time: Time.current.change(hour: 9),
                                 completed: true)

    # Warm the fragment through the friend-view calendar: its mobile routes
    # list renders the same shared partial with the mob-wc prefix.
    get friend_calendar_url(pal.username)
    assert_response :success
    assert_match "mob-wc__entry-metrics-n-thumb", response.body

    # The friends page must render its own friends-prefixed markup and never
    # reuse the calendar fragment: before the prefix went into the cache key,
    # both pages shared one fragment and the card came back unstyled.
    get friends_url
    assert_response :success
    assert_match "friends__entry-metrics-n-thumb", response.body
    assert_no_match "mob-wc__entry-metrics-n-thumb", response.body

    # And the friends prefix keeps caching under its own key afterwards.
    get friends_url
    assert_not_empty friends_thumb_hits, "repeat render must hit the friends-prefixed fragment"
  end

  # technote.IMG-PERFORMANCE.md §4 — every list-page image must carry explicit
  # dimensions and lazy loading (no layout shift, no off-screen downloads) and
  # must point at the signed-id endpoint that serves the WebP derivative.
  test "library cards render thumb imgs with dimensions, lazy loading and a retina srcset" do
    @route.static_map.attach(
      io: File.open(Rails.root.join("test/fixtures/files/avatar.png")),
      filename: "static-map.png", content_type: "image/png"
    )

    get routes_url

    assert_response :success
    assert_select "img.route-card__route-map[loading=lazy][width='600'][height='200'][src^='/route_thumbs/']"
    assert_select "img.route-card__route-map[srcset*=?]", "/route_thumbs/#{@route.reload.static_map.blob.signed_id}?size=2x 2x"
    # The original capture is never referenced directly any more.
    assert_no_match %r{/rails/active_storage/}, response.body
  end

  test "the shell avatar renders with dimensions and lazy loading" do
    @user.avatar.attach(
      io: File.open(Rails.root.join("test/fixtures/files/avatar.png")),
      filename: "avatar.png", content_type: "image/png"
    )

    get routes_url

    assert_response :success
    assert_select "img.account-avatar__img[loading=lazy][width='96'][height='96'][src^='/avatars/']"
    assert_select "img.account-avatar__img[srcset*=?]", "/avatars/#{@user.reload.avatar.blob.signed_id}?size=2x 2x"
  end

  private

  def sidebar_body_hits
    @cache_hits.select { |key| key.include?("wc-sidebar-body") }
  end

  def library_card_hits
    @cache_hits.select { |key| key.match?(/route-card-thumb|route-card-body/) }
  end

  def friends_thumb_hits
    @cache_hits.select { |key| key.include?("card-metrics-thumb") && key.include?("friends") }
  end
end
