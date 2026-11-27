# frozen_string_literal: true

require "test_helper"

# technote.CLIMBS-RATING.md §2/§4 — the review endpoints behind the Rate
# Route modal (create/update upsert) and the Reviews section's pagination
# (index). Authorization mirrors the route detail page: writes need a
# signed-in user; reads open up like the detail page itself.
class RouteReviewsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = User.create!(valid_user_attributes)
    sign_in @user
    @route = create_route_with_gpx(@user)
  end

  def review_params(ratings: {})
    {
      route_review: {
        scenery_rating: 4, traffic_rating: 3, surface_rating: 5,
        review_text: "Quiet roads, one grumpy dog.",
        bike_name: "Canyon Endurace (34-28)"
      }.merge(ratings)
    }
  end

  # ---- create (upsert) ------------------------------------------------------

  test "create saves a review as a turbo stream and refreshes the section" do
    assert_difference -> { RouteReview.count }, +1 do
      post route_route_reviews_path(@route), params: review_params,
           headers: { "ACCEPT" => Mime[:turbo_stream].to_s }
    end

    assert_response :ok
    assert_equal Mime[:turbo_stream], response.media_type
    review = RouteReview.sole
    assert_equal @user, review.user
    assert_equal 4, review.scenery_rating
    # The stream refreshes the reviews section, the header chip and the
    # (now closed) modal prefilled with the saved review.
    assert_match(/action="replace" target="route-detail-reviews"/, response.body)
    assert_match(/action="replace" target="route-detail-rating"/, response.body)
    assert_match(/action="replace" target="rate-route-modal"/, response.body)
    assert_match "Quiet roads, one grumpy dog.", response.body
  end

  test "create upserts the caller's existing review instead of duplicating" do
    existing = @route.route_reviews.create!(user: @user, scenery_rating: 2,
                                            traffic_rating: 2, surface_rating: 2)

    assert_no_difference -> { RouteReview.count } do
      post route_route_reviews_path(@route), params: review_params,
           headers: { "ACCEPT" => Mime[:turbo_stream].to_s }
    end

    assert_response :ok
    existing.reload
    assert_equal 4, existing.scenery_rating
    assert_equal 3, existing.traffic_rating
    assert_equal 5, existing.surface_rating
    assert_equal @user, existing.user
  end

  test "create validates ratings server-side and keeps the modal open on 422" do
    assert_no_difference -> { RouteReview.count } do
      post route_route_reviews_path(@route),
           params: { route_review: { scenery_rating: "", traffic_rating: 3, surface_rating: 5 } },
           headers: { "ACCEPT" => Mime[:turbo_stream].to_s }
    end

    assert_response :unprocessable_entity
    # The re-rendered modal is force-open (is-open + aria-hidden false) so
    # the user can correct the form in place.
    assert_match "rate-route-modal", response.body
    assert_match "is-open", response.body
    assert_nil @route.route_reviews.find_by(user: @user)
  end

  test "create rejects out-of-range ratings" do
    assert_no_difference -> { RouteReview.count } do
      post route_route_reviews_path(@route),
           params: { route_review: { scenery_rating: 9, traffic_rating: 3, surface_rating: 5 } },
           headers: { "ACCEPT" => Mime[:turbo_stream].to_s }
    end

    assert_response :unprocessable_entity
  end

  test "create bounces a guest to sign-in" do
    sign_out :user

    assert_no_difference -> { RouteReview.count } do
      post route_route_reviews_path(@route), params: review_params
    end

    assert_redirected_to new_user_session_path
  end

  test "create 404s a stranger targeting a private route" do
    stranger = User.create!(valid_user_attributes(email: "stranger@example.com"))
    sign_in stranger

    assert_no_difference -> { RouteReview.count } do
      post route_route_reviews_path(@route), params: review_params,
           headers: { "ACCEPT" => Mime[:turbo_stream].to_s }
    end

    assert_response :not_found
  end

  # ---- update ---------------------------------------------------------------

  test "update edits the caller's own review" do
    review = @route.route_reviews.create!(user: @user, scenery_rating: 5,
                                          traffic_rating: 5, surface_rating: 5)

    patch route_route_review_path(@route, review),
          params: { route_review: { scenery_rating: 2, traffic_rating: 3, surface_rating: 4 } },
          headers: { "ACCEPT" => Mime[:turbo_stream].to_s }

    assert_response :ok
    review.reload
    assert_equal 2, review.scenery_rating
    assert_equal 3, review.traffic_rating
    assert_equal 4, review.surface_rating
  end

  test "update 404s when targeting another user's review" do
    author = User.create!(valid_user_attributes(email: "author@example.com"))
    review = @route.route_reviews.create!(user: author, scenery_rating: 5,
                                          traffic_rating: 5, surface_rating: 5)

    patch route_route_review_path(@route, review),
          params: { route_review: { scenery_rating: 1, traffic_rating: 1, surface_rating: 1 } },
          headers: { "ACCEPT" => Mime[:turbo_stream].to_s }

    assert_response :not_found
    assert_equal [ 5, 5, 5 ], review.reload.attributes.values_at("scenery_rating", "traffic_rating", "surface_rating")
  end

  # ---- index (Load more pagination) ------------------------------------------

  test "index appends the requested page of reviews" do
    seed_reviews(12)

    get route_route_reviews_path(@route, page: 2), headers: { "ACCEPT" => Mime[:turbo_stream].to_s }

    assert_response :ok
    # Page 2 holds reviews 11 and 12 (newest first, 10 per page); the
    # more-row is emptied because the pages are exhausted.
    assert_match(/action="append" target="route-review-list"/, response.body)
    assert_equal 2, response.body.scan("Ride ").count
    assert_no_match(/Load more/, response.body)
  end

  test "index keeps the load-more link when further pages remain" do
    seed_reviews(21)

    get route_route_reviews_path(@route, page: 2), headers: { "ACCEPT" => Mime[:turbo_stream].to_s }

    assert_response :ok
    assert_match(/action="update" target="route-review-more"/, response.body)
    assert_match "Load more reviews", response.body
  end

  test "index is not readable for a guest on a private route" do
    sign_out :user

    get route_route_reviews_path(@route, page: 1), headers: { "ACCEPT" => Mime[:turbo_stream].to_s }

    assert_redirected_to new_user_session_path
  end

  test "index is readable for a guest on a public-calendar route" do
    seed_reviews(1)
    @user.update!(calendar_public: true)
    @user.calendar_entries.create!(route: @route, scheduled_on: Date.current + 2,
                                   start_time: "08:00", end_time: "09:00")
    sign_out :user

    get route_route_reviews_path(@route, page: 1), headers: { "ACCEPT" => Mime[:turbo_stream].to_s }

    assert_response :ok
    assert_match(/action="append" target="route-review-list"/, response.body)
  end

  private

  def seed_reviews(count)
    count.times do |index|
      author = User.create!(valid_user_attributes(email: "rider#{index}@example.com"))
      @route.route_reviews.create!(
        user: author, scenery_rating: 3, traffic_rating: 3, surface_rating: 3,
        review_text: "Ride #{index}", created_at: index.hours.ago
      )
    end
  end

  def create_route_with_gpx(user)
    user.routes.create!(source: "upload", title: "Mont Blanc ridge").tap do |route|
      route.gpx_file.attach(
        io: File.open(Rails.root.join("test/fixtures/files/exploration.gpx")),
        filename: "exploration.gpx",
        content_type: "application/gpx+xml"
      )
      route.parse_gpx!
      route.reload
    end
  end
end
