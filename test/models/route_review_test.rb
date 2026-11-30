# frozen_string_literal: true

require "test_helper"

class RouteReviewTest < ActiveSupport::TestCase
  setup do
    @user = User.create!(valid_user_attributes)
    @route = @user.routes.create!(source: "upload", title: "Reviewed loop")
  end

  def valid_attributes(user: nil, route: nil)
    {
      user: user || @user,
      route: route || @route,
      scenery_rating: 4,
      traffic_rating: 3,
      surface_rating: 5,
      review_text: "Great climb, quiet roads.",
      bike_name: "Canyon Endurace (34-28)"
    }
  end

  test "saves with valid attributes and derives the overall rating" do
    review = RouteReview.create!(valid_attributes)

    assert review.persisted?
    # (4 + 3 + 5) / 3 = 4.0
    assert_in_delta 4.0, review.overall_rating, 0.001
    assert_equal 4.0, review.overall_rating_rounded
  end

  test "overall rating is the arithmetic mean of the three details" do
    review = RouteReview.new(valid_attributes.merge(scenery_rating: 1, traffic_rating: 2, surface_rating: 5))

    assert_in_delta 8.0 / 3, review.overall_rating, 0.001
    assert_equal 2.7, review.overall_rating_rounded
  end

  test "requires all three detailed ratings" do
    RouteReview::RATING_FIELDS.each do |field|
      review = RouteReview.new(valid_attributes.except(field))
      assert_not review.valid?, "expected #{field} to be required"
      assert_not_empty review.errors[field]
    end
  end

  test "bounds the detailed ratings to 1..5" do
    review = RouteReview.new(valid_attributes.merge(scenery_rating: 0, traffic_rating: 6, surface_rating: 3))

    assert_not review.valid?
    assert_not_empty review.errors[:scenery_rating]
    assert_not_empty review.errors[:traffic_rating]
    assert_empty review.errors[:surface_rating]

    bounds_review = RouteReview.new(valid_attributes.merge(scenery_rating: 1, traffic_rating: 5, surface_rating: 3))
    assert bounds_review.valid?
  end

  test "allows blank text and bike but caps their length" do
    review = RouteReview.new(valid_attributes.merge(review_text: "", bike_name: nil))
    assert review.valid?

    long_text = RouteReview.new(valid_attributes.merge(review_text: "a" * (RouteReview::MAX_TEXT_LENGTH + 1)))
    assert_not long_text.valid?

    long_bike = RouteReview.new(valid_attributes.merge(bike_name: "b" * (RouteReview::MAX_BIKE_LENGTH + 1)))
    assert_not long_bike.valid?
  end

  test "enforces one review per user per route" do
    RouteReview.create!(valid_attributes)

    duplicate = RouteReview.new(valid_attributes)
    assert_not duplicate.valid?
    assert_not_empty duplicate.errors[:user_id]

    # The same rider may review a different route, and another rider may
    # review the same route.
    other_route = @user.routes.create!(source: "upload", title: "Other loop")
    assert RouteReview.new(valid_attributes(route: other_route)).valid?
    other_user = User.create!(valid_user_attributes(email: "other@example.com"))
    assert RouteReview.new(valid_attributes(user: other_user)).valid?
  end
end
