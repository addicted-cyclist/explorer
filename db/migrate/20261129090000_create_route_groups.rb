# Review sharing between saved copies of one route: a RouteGroup is one
# ride's review family — the founding track's geometry plus every route
# still similar to it (Map::TrackSimilarity). Reviews aggregate across the
# group's members (Route#review_family_route_ids); the founding geometry
# lives on the group, not on any member route, so the family survives its
# founder being edited away from it — or deleted.
class CreateRouteGroups < ActiveRecord::Migration[7.2]
  def change
    create_table :route_groups do |t|
      # The family's founding track as { "coordinates" => [[lon, lat], ...] }
      # — the downsampled line Map::TrackGeometry derives — so a membership
      # re-check never has to parse a GPX blob.
      t.jsonb :reference_geometry
      t.timestamps
    end

    # Membership is optional: routes that were never copied (or whose track
    # diverged from their family) review strictly per-route.
    add_reference :routes, :route_group, foreign_key: true
  end
end
