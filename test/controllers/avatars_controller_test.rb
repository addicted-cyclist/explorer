# frozen_string_literal: true

require "test_helper"

# The cacheable avatar endpoint behind .account-avatar__img. Instead of
# ActiveStorage's redirect-to-a-5-minute-URL chain (re-fetched on every page
# view), the bytes stream directly with a year-long immutable cache, so the
# browser fetches each avatar once and then never asks again.
#
# technote.IMG-PERFORMANCE.md: what streams is the WebP derivative (96x96 by
# default, 192x192 with ?size=2x), not the multi-hundred-KB original upload.
class AvatarsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = User.create!(valid_user_attributes)
    @user.avatar.attach(avatar_upload)
    # Uploaded avatars are warmed by the model's after_commit hook; call it
    # again so the fixture does not depend on callback ordering.
    @user.warm_avatar_variants
  end

  test "serves the WebP variant bytes inline with an immutable year-long cache" do
    get user_avatar_path(@user.avatar.blob.signed_id)

    assert_response :success
    assert_equal "image/webp", response.media_type
    assert_equal "inline", response.headers["Content-Disposition"].split(";").first
    assert_equal webp_bytes(response.body), true
    # Rails normalizes Cache-Control directives on commit (canonical order:
    # max-age first), so assert the directive set, not the raw ordering.
    assert_equal "public, max-age=#{1.year.to_i}, immutable".split(", ").sort,
                 response.headers["Cache-Control"].split(", ").sort
    # The derivative, not the original attachment byte-for-byte.
    assert_not_equal File.binread(Rails.root.join("test/fixtures/files/avatar.png")), response.body
  end

  test "the 1x response is the small derivative, well under the avatar budget" do
    get user_avatar_path(@user.avatar.blob.signed_id)

    assert_operator response.body.bytesize, :<, 15.kilobytes
  end

  test "size=2x serves the Retina derivative" do
    get user_avatar_path(@user.avatar.blob.signed_id, size: "2x")

    assert_response :success
    assert_equal "image/webp", response.media_type
    assert_equal webp_bytes(response.body), true
    assert_operator response.body.bytesize, :>, 0
  end

  test "an unknown size falls back to the 1x derivative" do
    get user_avatar_path(@user.avatar.blob.signed_id)

    one_x = response.body
    get user_avatar_path(@user.avatar.blob.signed_id, size: "5x")

    assert_equal one_x, response.body
  end

  test "falls back to the original upload while the variant is missing" do
    # A fresh upload whose derivatives were never built (the synchronous warm
    # failed, or the backfill has not run yet): serving must not break.
    user = User.create!(valid_user_attributes(email: "cold@example.com"))
    user.avatar.attach(avatar_upload)
    user.avatar.blob.variant_records.destroy_all

    get user_avatar_path(user.avatar.blob.signed_id)

    assert_response :success
    assert_equal "image/png", response.media_type
    assert_equal File.binread(Rails.root.join("test/fixtures/files/avatar.png")), response.body
  end

  test "guests may fetch avatars (the public calendar renders the owner's pip)" do
    get user_avatar_path(@user.avatar.blob.signed_id)

    assert_response :success
  end

  test "a re-upload rotates the URL, so caches can never serve stale bytes" do
    old_path = user_avatar_path(@user.avatar.blob.signed_id)

    @user.avatar.attach(avatar_upload)

    assert_not_equal old_path, user_avatar_path(@user.avatar.blob.signed_id)
  end

  test "tampered signed ids 404" do
    get user_avatar_path("not-a-signature")

    assert_response :not_found
  end

  test "purged avatars 404 instead of serving a dangling blob" do
    signed_id = @user.avatar.blob.signed_id
    @user.avatar.purge

    get user_avatar_path(signed_id)

    assert_response :not_found
  end

  test "non-avatar blobs (e.g. a route's GPX) are refused" do
    route = @user.routes.create!(source: "upload", title: "Ridge loop")
    route.gpx_file.attach(gpx_fixture_upload("ridge_loop.gpx"))

    get user_avatar_path(route.gpx_file.blob.signed_id)

    assert_response :not_found
  end

  test "a route thumb's signed id is refused too" do
    route = @user.routes.create!(source: "upload", title: "Ridge loop")
    route.static_map.attach(avatar_upload)

    get user_avatar_path(route.static_map.blob.signed_id)

    assert_response :not_found
  end

  private

  # A WebP file starts with the RIFF container and the "WEBP" marker.
  def webp_bytes(body)
    body.byteslice(0, 4) == "RIFF" && body.byteslice(8, 4) == "WEBP"
  end

  def avatar_upload
    Rack::Test::UploadedFile.new(
      Rails.root.join("test/fixtures/files/avatar.png").to_s, "image/png", false,
      original_filename: "avatar.png"
    )
  end
end
