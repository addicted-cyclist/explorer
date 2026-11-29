# A review family: the routes that represent the same ride — the founding
# route plus every saved copy whose track stayed within the similarity
# coefficient of the group's founding track (Map::TrackSimilarity; the
# coefficient and tolerance live in config/initializers/route_similarity.rb).
# Reviews aggregate across all members (Route#review_family_route_ids and
# Route#rating_summary), so a saved copy shows the original's reviews and
# vice versa. Membership is re-checked whenever a member's track is
# rewritten (the Route Planner's save — the only track-changing write on an
# existing route); a route that rerouted beyond the coefficient silently
# leaves (Route#detach_from_review_group_unless_similar). The founding
# geometry lives here, not on a member route, so the family survives its
# founder being edited away — or deleted.
class RouteGroup < ApplicationRecord
  has_many :routes, dependent: :nullify
end
