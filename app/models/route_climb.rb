# technote.CLIMBS-RATING.md §3/§5 — one detected uphill segment of a route.
# Rows are written by Climbs::Detector when the GPX is parsed (and re-written
# whenever the track changes); page requests only ever read them. The
# categorization is a documented deterministic score, not an arbitrary label.
class RouteClimb < ApplicationRecord
  belongs_to :route

  # Categorization (technote §3.3: "use an existing or separately defined
  # climb classification system"): score = net elevation gain (m) × a
  # steepness factor taken from the average gradient, so a short punchy
  # ramp outranks a longer gentle grind with the same metres climbed.
  STEEPNESS_FACTORS = [
    [ 4.0, 0.6 ],   # avg gradient < 4%
    [ 7.0, 1.0 ],   # 4–7%
    [ 10.0, 1.3 ],  # 7–10%
    [ Float::INFINITY, 1.6 ] # ≥ 10%
  ].freeze

  CATEGORY_THRESHOLDS = [
    [ "CAT 1", 900.0 ],
    [ "CAT 2", 550.0 ],
    [ "CAT 3", 300.0 ]
  ].freeze

  # profile_data JSON keys: { "segments" => [{ "start_distance_km" =>
  # ..., "end_distance_km" => ..., "start_elevation_m" => ...,
  # "end_elevation_m" => ..., "gradient" => ..., "category" => ... }] }
  def segments
    profile_data.is_a?(Hash) ? Array(profile_data["segments"]) : []
  end

  def category
    super.presence || "CAT 4"
  end

  # Difficulty score: net gain weighted by the average gradient (see
  # STEEPNESS_FACTORS) — exposed so the ordering itself is testable.
  def self.climb_score(elevation_gain_m, average_gradient_pct)
    factor = STEEPNESS_FACTORS.find { |ceiling, _| average_gradient_pct < ceiling }.last
    elevation_gain_m * factor
  end

  # Score → category (see climb_score / CATEGORY_THRESHOLDS above).
  def self.categorize(elevation_gain_m, average_gradient_pct)
    score = climb_score(elevation_gain_m, average_gradient_pct)
    CATEGORY_THRESHOLDS.find { |_, threshold| score >= threshold }&.first || "CAT 4"
  end
end
