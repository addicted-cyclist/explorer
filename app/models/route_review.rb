# technote.CLIMBS-RATING.md §2/§5 — a rider's review of a route: three
# required 1–5 detailed ratings (scenery / traffic / surface), optional
# written feedback and the bike used. One review per user per route — a
# resubmit edits the existing row (the DB unique index backs this up); at
# the app level the scope is the route's review family, so submitting from
# any saved copy edits the rider's one review of that ride.
# overall_rating is always derived (mean of the three details), never
# accepted from user input.
class RouteReview < ApplicationRecord
  belongs_to :route
  belongs_to :user

  RATING_FIELDS = %i[scenery_rating traffic_rating surface_rating].freeze
  MAX_TEXT_LENGTH = 2_000
  MAX_BIKE_LENGTH = 120

  RATING_FIELDS.each do |field|
    validates field, presence: true,
                     numericality: { only_integer: true, in: 1..5 }
  end
  validates :review_text, length: { maximum: MAX_TEXT_LENGTH }
  validates :bike_name, length: { maximum: MAX_BIKE_LENGTH }
  validates :user_id, uniqueness: { scope: :route_id }

  # Arithmetic mean of the three detailed ratings — the modal shows it live
  # (one decimal) and every card/aggregate derives from the same formula.
  def overall_rating
    return if RATING_FIELDS.any? { |field| public_send(field).blank? }

    (RATING_FIELDS.sum { |field| public_send(field) } / 3.0)
  end

  # One-decimal presentation value of #overall_rating.
  def overall_rating_rounded
    value = overall_rating
    value&.round(1)
  end
end
