# frozen_string_literal: true

require "test_helper"

# The cacheable endpoint behind route_static_map_thumb (every card that shows
# a route's map image). Instead of ActiveStorage's redirect-to-a-5-minute-URL
# chain (re-fetched inside fragment-cached cards), the bytes stream directly
# with a year-long immutable cache, so the browser fetches each thumb once
# and then never asks again.
#
# technote.IMG-PERFORMANCE.md: what streams is the WebP derivative (600x200 by
# default, 1200x400 with ?size=2x), not the 1440x480 PNG capture.
class StaticMapsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = User.create!(valid_user_attributes)
    @route = @user.routes.create!(source: "upload", title: "Ridge loop")
    @route.gpx_file.attach(gpx_fixture_upload("ridge_loop.gpx"))
    @route.static_map.attach(static_map_upload)
    @route.warm_static_map_variants
  end

  test "serves the WebP thumb bytes inline with an immutable year-long cache" do
    get route_static_map_path(@route.static_map.blob.signed_id)

    assert_response :success
    assert_equal "image/webp", response.media_type
    assert_equal "inline", response.headers["Content-Disposition"].split(";").first
    assert webp_bytes(response.body)
    # Rails normalizes Cache-Control directives on commit (canonical order:
    # max-age first), so assert the directive set, not the raw ordering.
    assert_equal "public, max-age=#{1.year.to_i}, immutable".split(", ").sort,
                 response.headers["Cache-Control"].split(", ").sort
    # The derivative, not the original capture byte-for-byte.
    assert_not_equal File.binread(Rails.root.join("test/fixtures/files/avatar.png")), response.body
  end

  test "the 1x thumb stays inside the 45 KB budget" do
    get route_static_map_path(@route.static_map.blob.signed_id)

    assert_operator response.body.bytesize, :<, 45.kilobytes
  end

  test "size=2x serves the Retina thumb" do
    get route_static_map_path(@route.static_map.blob.signed_id, size: "2x")

    assert_response :success
    assert_equal "image/webp", response.media_type
    assert webp_bytes(response.body)
  end

  test "falls back to the original capture while the variant is missing" do
    # A thumb whose background warm-up has not run yet (batch upload) must
    # still render: the card falls back to the raw PNG.
    @route.static_map.blob.variant_records.destroy_all

    get route_static_map_path(@route.static_map.blob.signed_id)

    assert_response :success
    assert_equal "image/png", response.media_type
    assert_equal File.binread(Rails.root.join("test/fixtures/files/avatar.png")), response.body
  end

  test "guests may fetch thumbs (the public calendar share renders them)" do
    get route_static_map_path(@route.static_map.blob.signed_id)

    assert_response :success
  end

  test "a re-attach rotates the URL, so caches can never serve stale bytes" do
    old_path = route_static_map_path(@route.static_map.blob.signed_id)

    @route.static_map.attach(static_map_upload)

    assert_not_equal old_path, route_static_map_path(@route.reload.static_map.blob.signed_id)
  end

  test "tampered signed ids 404" do
    get route_static_map_path("not-a-signature")

    assert_response :not_found
  end

  test "purged thumbs 404 instead of serving a dangling blob" do
    signed_id = @route.static_map.blob.signed_id
    @route.static_map.purge

    get route_static_map_path(signed_id)

    assert_response :not_found
  end

  test "non-thumb blobs (e.g. the route's GPX) are refused" do
    get route_static_map_path(@route.gpx_file.blob.signed_id)

    assert_response :not_found
  end

  test "an avatar's signed id is refused too" do
    @user.avatar.attach(static_map_upload)

    get route_static_map_path(@user.avatar.blob.signed_id)

    assert_response :not_found
  end

  private

  # A WebP file starts with the RIFF container and the "WEBP" marker.
  def webp_bytes(body)
    body.byteslice(0, 4) == "RIFF" && body.byteslice(8, 4) == "WEBP"
  end

  # Any PNG payload works: the endpoint transforms blobs it is allowed to
  # serve. Reuses the avatar fixture's bytes.
  def static_map_upload
    Rack::Test::UploadedFile.new(
      Rails.root.join("test/fixtures/files/avatar.png").to_s, "image/png", false,
      original_filename: "static-map.png"
    )
  end
end
