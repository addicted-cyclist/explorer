# technote.CLIMBS-RATING.md §5 — one review per user per route (MVP
# constraint), carrying the three detailed ratings (overall is always
# derived, never stored), optional written feedback and the bike used.
class CreateRouteReviews < ActiveRecord::Migration[7.2]
  def change
    create_table :route_reviews do |t|
      t.references :route, null: false, foreign_key: true
      t.references :user, null: false, foreign_key: true
      t.integer :scenery_rating, null: false
      t.integer :traffic_rating, null: false
      t.integer :surface_rating, null: false
      t.text :review_text
      t.string :bike_name
      t.timestamps
    end

    # The upsert contract lives here as well as in the model: a second
    # review by the same author on the same route can only ever be an
    # edit of the first one.
    add_index :route_reviews, [ :route_id, :user_id ], unique: true
    add_check_constraint :route_reviews,
                         "scenery_rating BETWEEN 1 AND 5 AND " \
                         "traffic_rating BETWEEN 1 AND 5 AND " \
                         "surface_rating BETWEEN 1 AND 5",
                         name: "route_reviews_ratings_range"
  end
end
