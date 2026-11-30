# frozen_string_literal: true

# Review sharing between saved copies of one route (the route review
# families — RouteGroup / Map::TrackSimilarity): configures how similar two
# tracks must be before their routes share reviews. A route stays in its
# review family while the shorter of the two tracks lies within the
# tolerance distance of the other for at least the coefficient fraction of
# its length — so the typical divergence (every rider's home-grown
# start/finish lead-in) keeps the family, while a genuine reroute leaves it.
#
# Resolution order mirrors config/initializers/map.rb: credentials
# :route_similarity → ENV → defaults. Evaluated at boot; a change needs an
# app restart. Out-of-range or unparseable values fall back to the default
# (dokploy passes an unset compose var through as "").
parse = lambda do |raw, fallback, range|
  value = Float(raw) if raw.present?
  value && range.cover?(value) ? value : fallback
rescue ArgumentError, TypeError
  fallback
end

Rails.application.config.x.route_similarity = {
  # Fraction (0..1) of the shorter track's length that must sit within the
  # tolerance distance of the other track. 0.9 = "routes share their
  # reviews while they are at least 90% identical".
  coefficient: parse.call(
    Rails.application.credentials.dig(:route_similarity, :coefficient).presence ||
    ENV["ROUTE_SIMILARITY_COEF"], 0.8, 0.0..1.0
  ),
  # How far (metres) a track may wander off the other and still count as
  # covered — loose enough for GPS jitter and snapping differences, tight
  # enough to tell parallel roads apart.
  tolerance_m: parse.call(
    Rails.application.credentials.dig(:route_similarity, :tolerance_m).presence ||
    ENV["ROUTE_SIMILARITY_TOLERANCE_M"], 50.0, 1.0..10_000.0
  )
}.freeze
