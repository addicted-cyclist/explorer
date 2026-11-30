# technote.CLIMBS-RATING.md §3.5/§5 — detected climbs are backend-computed
# presentation data: derived once per GPX (upload / re-parse), stored per
# route, never recalculated on page requests. profile_data carries the
# equal-length gradient segments the card chart renders.
class CreateRouteClimbs < ActiveRecord::Migration[7.2]
  def change
    create_table :route_climbs do |t|
      t.references :route, null: false, foreign_key: true
      t.string :name
      t.string :category
      # Distances in km from the route start (start/end) and climb length
      # in km; elevations in m; gradients in %; paved share in %.
      t.decimal :start_distance, precision: 8, scale: 2
      t.decimal :end_distance, precision: 8, scale: 2
      t.decimal :length, precision: 8, scale: 2
      t.decimal :start_elevation, precision: 7, scale: 1
      t.decimal :peak_elevation, precision: 7, scale: 1
      t.decimal :elevation_gain, precision: 7, scale: 1
      t.decimal :average_gradient, precision: 5, scale: 2
      t.decimal :maximum_gradient, precision: 5, scale: 2
      # nil when the track carries no surface information — the view shows
      # "Unknown" instead of an assumed value (technote §3.2 step 5).
      t.decimal :paved_percentage, precision: 5, scale: 1
      t.jsonb :profile_data
      t.timestamps
    end

    # Cards render ordered by their position along the route.
    add_index :route_climbs, [ :route_id, :start_distance ]
  end
end
