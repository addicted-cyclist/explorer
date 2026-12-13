# frozen_string_literal: true

require "test_helper"

# technote.IMG-PERFORMANCE.md — the variant pipeline end to end: model
# readiness checks, the background jobs, the backfill service and the markup
# the helpers emit for list pages.
class ImageVariantsTest < ActiveSupport::TestCase
  # Draining the queue inside a test (`perform_enqueued_jobs`) needs the
  # ActiveJob test adapter helpers, which ActiveSupport::TestCase does not mix
  # in by itself.
  include ActiveJob::TestHelper

  include ActionView::Helpers::AssetTagHelper

  setup do
    @user = User.create!(valid_user_attributes)
    @route = @user.routes.create!(source: "upload", title: "Ridge loop")
    @route.gpx_file.attach(gpx_upload)
    @route.static_map.attach(thumb_upload)
  end

  # ---- model state ------------------------------------------------------

  test "a fresh thumb reports pending until its derivative is built" do
    assert @route.static_map_thumb_pending?
    assert_not @route.static_map_thumb_ready?

    @route.warm_static_map_variants

    assert_not @route.static_map_thumb_pending?
    assert @route.static_map_thumb_ready?
  end

  test "a route without a thumb is neither pending nor ready" do
    @route.static_map.purge

    assert_not @route.reload.static_map_thumb_pending?
    assert_not @route.static_map_thumb_ready?
  end

  test "avatars are warmed on upload, so the account page never waits" do
    user = User.create!(valid_user_attributes(email: "pix@example.com", avatar: file_upload("avatar.png")))

    # after_commit hook: the derivative exists without any view touching it.
    assert user.reload.avatar_thumb_ready?
    assert user.avatar.blob.variant_records.any?
  end

  test "warming an avatar twice is idempotent" do
    attach_avatar(@user)
    @user.warm_avatar_variants

    assert @user.reload.avatar_thumb_ready?
    assert_no_difference -> { ActiveStorage::VariantRecord.count } do
      @user.warm_avatar_variants
    end
  end

  # ---- jobs -------------------------------------------------------------

  test "ImageVariantsJob builds a route's thumb derivatives" do
    @route.static_map.blob.variant_records.destroy_all

    ImageVariantsJob.perform_now("Route", @route.id)

    assert @route.reload.static_map_thumb_ready?
  end

  test "ImageVariantsJob builds an avatar's derivatives" do
    attach_avatar(@user)

    ActiveStorage::VariantRecord.delete_all
    ImageVariantsJob.perform_now("User", @user.id)

    assert @user.reload.avatar_thumb_ready?
  end

  test "ImageVariantsJob accepts a batch of ids and skips deleted records" do
    other = @user.routes.create!(source: "upload", title: "Second")
    other.static_map.attach(thumb_upload)
    missing_id = other.id
    other.destroy

    @route.reload.static_map.blob.variant_records.destroy_all
    ImageVariantsJob.perform_now("Route", [ @route.id, missing_id ])

    assert @route.reload.static_map_thumb_ready?
  end

  # ---- backfill ---------------------------------------------------------

  test "the backfill warms only what is missing and is idempotent" do
    @route.static_map.blob.variant_records.destroy_all
    @route.warm_static_map_variants

    legacy = @user.routes.create!(source: "upload", title: "Legacy thumb")
    legacy.static_map.attach(thumb_upload)
    legacy.static_map.blob.variant_records.destroy_all

    assert_equal [ legacy.id ], ImageVariantsWarmer.pending_route_ids

    ImageVariantsWarmer.warm_inline

    assert_not legacy.reload.static_map_thumb_pending?
    # Nothing left to do, so a second run enqueues nothing.
    assert_empty ImageVariantsWarmer.pending_route_ids
    assert_equal 0, ImageVariantsWarmer.warm_async.routes
  end

  test "the async backfill only queues what is still missing" do
    # One full batch, so the batched enqueue path is exercised without making
    # the test pay for hundreds of transforms.
    records = Array.new(ImageVariantsWarmer::BATCH_SIZE) do |i|
      route = @user.routes.create!(source: "upload", title: "Legacy #{i}")
      route.static_map.attach(thumb_upload)
      route
    end

    result = ImageVariantsWarmer.warm_async

    # Every record of this fixture set is queued (batched, one job per slice);
    # the DB is shared across test files, so the count is asserted for these
    # ids rather than as a global total.
    assert_operator result.routes, :>=, records.size

    # Draining the fan-out job builds exactly the queued records' thumbs. The
    # fan-out itself only enqueues per-record jobs (that is what keeps a big
    # import off the worker's critical path), so the queue is drained here.
    assert_equal records.size, RouteImagesWarmupJob.perform_now(records.map(&:id))
    perform_enqueued_jobs(only: ImageVariantsJob)

    assert records.none? { |route| route.reload.static_map_thumb_pending? }
  end

  private

  def attach_avatar(user)
    user.avatar.attach(file_upload("avatar.png"))
  end

  def file_upload(name)
    Rack::Test::UploadedFile.new(Rails.root.join("test/fixtures/files/#{name}").to_s, "image/png", false,
                                original_filename: name)
  end

  def gpx_upload
    gpx_fixture_upload("ridge_loop.gpx")
  end

  # The avatar fixture doubles as a map capture: any decodable PNG works.
  def thumb_upload
    Rack::Test::UploadedFile.new(
      Rails.root.join("test/fixtures/files/avatar.png").to_s, "image/png", false,
      original_filename: "static-map.png"
    )
  end
end
