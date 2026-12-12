# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[7.2].define(version: 2026_12_11_124419) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "plpgsql"

  create_table "active_storage_attachments", force: :cascade do |t|
    t.string "name", null: false
    t.string "record_type", null: false
    t.bigint "record_id", null: false
    t.bigint "blob_id", null: false
    t.datetime "created_at", null: false
    t.index ["blob_id"], name: "index_active_storage_attachments_on_blob_id"
    t.index ["record_type", "record_id", "name", "blob_id"], name: "index_active_storage_attachments_uniqueness", unique: true
  end

  create_table "active_storage_blobs", force: :cascade do |t|
    t.string "key", null: false
    t.string "filename", null: false
    t.string "content_type"
    t.text "metadata"
    t.string "service_name", null: false
    t.bigint "byte_size", null: false
    t.string "checksum"
    t.datetime "created_at", null: false
    t.index ["key"], name: "index_active_storage_blobs_on_key", unique: true
  end

  create_table "active_storage_variant_records", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.string "variation_digest", null: false
    t.index ["blob_id", "variation_digest"], name: "index_active_storage_variant_records_uniqueness", unique: true
  end

  create_table "calendar_entries", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "route_id", null: false
    t.time "start_time"
    t.time "end_time"
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.date "scheduled_on"
    t.bigint "origin_entry_id"
    t.boolean "completed", default: false, null: false
    t.boolean "event", default: false, null: false
    t.string "event_title"
    t.text "event_description"
    t.string "event_location"
    t.jsonb "event_tags", default: [], null: false
    t.string "event_access", default: "public", null: false
    t.integer "entry_fee_cents"
    t.text "event_rules"
    t.text "support_car_notes"
    t.bigint "club_id"
    t.integer "event_likes_count", default: 0, null: false
    t.integer "event_comments_count", default: 0, null: false
    t.index ["event", "scheduled_on"], name: "index_calendar_entries_on_event_and_scheduled_on"
    t.index ["origin_entry_id"], name: "index_calendar_entries_on_origin_entry_id"
    t.index ["route_id"], name: "index_calendar_entries_on_route_id"
    t.index ["user_id", "scheduled_on"], name: "index_calendar_entries_on_user_id_and_scheduled_on"
    t.index ["user_id"], name: "index_calendar_entries_on_user_id"
  end

  create_table "club_follows", force: :cascade do |t|
    t.bigint "club_id", null: false
    t.bigint "user_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["club_id", "user_id"], name: "index_club_follows_on_club_id_and_user_id", unique: true
    t.index ["club_id"], name: "index_club_follows_on_club_id"
    t.index ["user_id"], name: "index_club_follows_on_user_id"
  end

  create_table "club_memberships", force: :cascade do |t|
    t.bigint "club_id", null: false
    t.bigint "user_id", null: false
    t.string "role", default: "member", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["club_id", "user_id"], name: "index_club_memberships_on_club_id_and_user_id", unique: true
    t.index ["club_id"], name: "index_club_memberships_on_club_id"
    t.index ["user_id"], name: "index_club_memberships_on_user_id"
  end

  create_table "clubs", force: :cascade do |t|
    t.string "name", null: false
    t.bigint "user_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "location"
    t.text "description"
    t.jsonb "social_links", default: [], null: false
    t.index ["user_id"], name: "index_clubs_on_user_id", unique: true
  end

  create_table "event_comments", force: :cascade do |t|
    t.bigint "calendar_entry_id", null: false
    t.bigint "user_id", null: false
    t.text "body", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "parent_id"
    t.integer "replies_count", default: 0, null: false
    t.index ["calendar_entry_id", "created_at"], name: "index_event_comments_on_calendar_entry_id_and_created_at"
    t.index ["calendar_entry_id"], name: "index_event_comments_on_calendar_entry_id"
    t.index ["parent_id"], name: "index_event_comments_on_parent_id"
    t.index ["user_id"], name: "index_event_comments_on_user_id"
  end

  create_table "event_likes", force: :cascade do |t|
    t.bigint "calendar_entry_id", null: false
    t.bigint "user_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["calendar_entry_id", "user_id"], name: "index_event_likes_on_calendar_entry_id_and_user_id", unique: true
    t.index ["calendar_entry_id"], name: "index_event_likes_on_calendar_entry_id"
    t.index ["user_id"], name: "index_event_likes_on_user_id"
  end

  create_table "friendships", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "friend_id", null: false
    t.string "status", default: "accepted", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["friend_id"], name: "index_friendships_on_friend_id"
    t.index ["user_id", "friend_id"], name: "index_friendships_on_user_id_and_friend_id", unique: true
    t.index ["user_id"], name: "index_friendships_on_user_id"
    t.check_constraint "user_id <> friend_id", name: "friendships_not_self"
  end

  create_table "good_job_batches", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.text "description"
    t.jsonb "serialized_properties"
    t.text "on_finish"
    t.text "on_success"
    t.text "on_discard"
    t.text "callback_queue_name"
    t.integer "callback_priority"
    t.datetime "enqueued_at"
    t.datetime "discarded_at"
    t.datetime "finished_at"
    t.datetime "jobs_finished_at"
    t.index ["created_at", "id"], name: "index_good_job_batches_on_created_at_and_id", order: :desc
    t.index ["finished_at"], name: "index_good_job_batches_on_finished_at", where: "(finished_at IS NOT NULL)"
  end

  create_table "good_job_concurrency_claims", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "job_id", null: false
    t.uuid "locked_by_id"
    t.integer "state", limit: 2, null: false
    t.text "key", null: false
    t.index ["job_id"], name: "index_good_job_concurrency_claims_on_job_id"
    t.index ["key", "job_id"], name: "index_good_job_concurrency_claims_on_key_and_job_id", unique: true
    t.index ["key", "state", "created_at"], name: "index_good_job_concurrency_claims_for_promotion"
    t.index ["locked_by_id"], name: "index_good_job_concurrency_claims_on_locked_by_id", where: "(locked_by_id IS NOT NULL)"
  end

  create_table "good_job_executions", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "active_job_id", null: false
    t.text "job_class"
    t.text "queue_name"
    t.jsonb "serialized_params"
    t.datetime "scheduled_at"
    t.datetime "finished_at"
    t.text "error"
    t.integer "error_event", limit: 2
    t.text "error_backtrace", array: true
    t.uuid "process_id"
    t.interval "duration"
    t.index ["active_job_id", "created_at"], name: "index_good_job_executions_on_active_job_id_and_created_at"
    t.index ["created_at"], name: "index_good_job_executions_on_created_at"
    t.index ["process_id", "created_at"], name: "index_good_job_executions_on_process_id_and_created_at"
    t.index ["scheduled_at"], name: "index_good_job_executions_on_scheduled_at"
  end

  create_table "good_job_processes", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "state"
    t.integer "lock_type", limit: 2
  end

  create_table "good_job_settings", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.text "key"
    t.jsonb "value"
    t.index ["key"], name: "index_good_job_settings_on_key", unique: true
  end

  create_table "good_jobs", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.text "queue_name"
    t.integer "priority"
    t.jsonb "serialized_params"
    t.datetime "scheduled_at"
    t.datetime "performed_at"
    t.datetime "finished_at"
    t.text "error"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "active_job_id"
    t.text "concurrency_key"
    t.text "cron_key"
    t.uuid "retried_good_job_id"
    t.datetime "cron_at"
    t.uuid "batch_id"
    t.uuid "batch_callback_id"
    t.boolean "is_discrete"
    t.integer "executions_count"
    t.text "job_class"
    t.integer "error_event", limit: 2
    t.text "labels", array: true
    t.uuid "locked_by_id"
    t.datetime "locked_at"
    t.integer "lock_type", limit: 2
    t.index ["active_job_id", "created_at"], name: "index_good_jobs_on_active_job_id_and_created_at"
    t.index ["batch_callback_id"], name: "index_good_jobs_on_batch_callback_id", where: "(batch_callback_id IS NOT NULL)"
    t.index ["batch_callback_id"], name: "index_good_jobs_on_batch_callback_id_unfinished", where: "((batch_callback_id IS NOT NULL) AND (finished_at IS NULL))"
    t.index ["batch_id"], name: "index_good_jobs_on_batch_id", where: "(batch_id IS NOT NULL)"
    t.index ["batch_id"], name: "index_good_jobs_on_batch_id_unfinished", where: "((batch_id IS NOT NULL) AND (finished_at IS NULL))"
    t.index ["concurrency_key", "created_at"], name: "index_good_jobs_on_concurrency_key_and_created_at"
    t.index ["concurrency_key"], name: "index_good_jobs_on_concurrency_key_when_unfinished", where: "(finished_at IS NULL)"
    t.index ["created_at"], name: "index_good_jobs_on_created_at"
    t.index ["cron_key", "created_at"], name: "index_good_jobs_on_cron_key_and_created_at_cond", where: "(cron_key IS NOT NULL)"
    t.index ["cron_key", "cron_at"], name: "index_good_jobs_on_cron_key_and_cron_at_cond", unique: true, order: { cron_at: "DESC NULLS LAST" }, where: "(cron_key IS NOT NULL)"
    t.index ["finished_at"], name: "index_good_jobs_jobs_on_finished_at_only", where: "(finished_at IS NOT NULL)"
    t.index ["finished_at"], name: "index_good_jobs_on_discarded", order: :desc, where: "((finished_at IS NOT NULL) AND (error IS NOT NULL))"
    t.index ["id"], name: "index_good_jobs_on_unfinished_or_errored", where: "((finished_at IS NULL) OR (error IS NOT NULL))"
    t.index ["job_class", "finished_at"], name: "index_good_jobs_on_discarded_job_class", where: "((finished_at IS NOT NULL) AND (error IS NOT NULL))"
    t.index ["job_class"], name: "index_good_jobs_on_job_class"
    t.index ["labels"], name: "index_good_jobs_on_labels", where: "(labels IS NOT NULL)", using: :gin
    t.index ["locked_by_id"], name: "index_good_jobs_on_locked_by_id", where: "(locked_by_id IS NOT NULL)"
    t.index ["priority", "created_at"], name: "index_good_job_jobs_for_candidate_lookup", where: "(finished_at IS NULL)"
    t.index ["priority", "scheduled_at", "id"], name: "index_good_jobs_for_candidate_dequeue_unlocked", where: "((finished_at IS NULL) AND (locked_by_id IS NULL))"
    t.index ["priority", "scheduled_at", "id"], name: "index_good_jobs_on_priority_scheduled_at_unfinished", where: "(finished_at IS NULL)"
    t.index ["queue_name", "priority", "created_at"], name: "index_good_jobs_dequeue_by_queue", where: "((finished_at IS NULL) AND (locked_by_id IS NULL))"
    t.index ["queue_name", "priority", "scheduled_at"], name: "index_good_jobs_dequeue_by_queue_scheduled_at", where: "((finished_at IS NULL) AND (locked_by_id IS NULL))"
    t.index ["queue_name", "scheduled_at", "id"], name: "index_good_jobs_on_queue_name_priority_scheduled_at_unfinished", where: "(finished_at IS NULL)"
    t.index ["queue_name"], name: "index_good_jobs_on_queue_name"
    t.index ["scheduled_at", "queue_name"], name: "index_good_jobs_on_scheduled_at_and_queue_name"
    t.index ["scheduled_at"], name: "index_good_jobs_on_scheduled_at", where: "(finished_at IS NULL)"
  end

  create_table "route_climbs", force: :cascade do |t|
    t.bigint "route_id", null: false
    t.string "name"
    t.string "category"
    t.decimal "start_distance", precision: 8, scale: 2
    t.decimal "end_distance", precision: 8, scale: 2
    t.decimal "length", precision: 8, scale: 2
    t.decimal "start_elevation", precision: 7, scale: 1
    t.decimal "peak_elevation", precision: 7, scale: 1
    t.decimal "elevation_gain", precision: 7, scale: 1
    t.decimal "average_gradient", precision: 5, scale: 2
    t.decimal "maximum_gradient", precision: 5, scale: 2
    t.decimal "paved_percentage", precision: 5, scale: 1
    t.jsonb "profile_data"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["route_id", "start_distance"], name: "index_route_climbs_on_route_id_and_start_distance"
    t.index ["route_id"], name: "index_route_climbs_on_route_id"
  end

  create_table "route_groups", force: :cascade do |t|
    t.jsonb "reference_geometry"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "route_pois", force: :cascade do |t|
    t.bigint "route_id", null: false
    t.bigint "routing_waypoint_id"
    t.float "lat", null: false
    t.float "lon", null: false
    t.string "title"
    t.text "description"
    t.string "external_url"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["route_id"], name: "index_route_pois_on_route_id"
    t.index ["routing_waypoint_id"], name: "index_route_pois_on_routing_waypoint_id"
  end

  create_table "route_reviews", force: :cascade do |t|
    t.bigint "route_id", null: false
    t.bigint "user_id", null: false
    t.integer "scenery_rating", null: false
    t.integer "traffic_rating", null: false
    t.integer "surface_rating", null: false
    t.text "review_text"
    t.string "bike_name"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["route_id", "user_id"], name: "index_route_reviews_on_route_id_and_user_id", unique: true
    t.index ["route_id"], name: "index_route_reviews_on_route_id"
    t.index ["user_id"], name: "index_route_reviews_on_user_id"
    t.check_constraint "scenery_rating >= 1 AND scenery_rating <= 5 AND traffic_rating >= 1 AND traffic_rating <= 5 AND surface_rating >= 1 AND surface_rating <= 5", name: "route_reviews_ratings_range"
  end

  create_table "routes", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "title"
    t.text "description"
    t.float "distance"
    t.float "elevation_gain"
    t.float "elevation_loss"
    t.float "min_elevation"
    t.float "max_elevation"
    t.integer "duration"
    t.string "source"
    t.string "google_drive_file_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "tier"
    t.string "sport_type"
    t.boolean "completed", default: false, null: false
    t.float "min_lon"
    t.float "max_lon"
    t.float "min_lat"
    t.float "max_lat"
    t.jsonb "map_geometry"
    t.string "routing_profile"
    t.jsonb "planner_geometry"
    t.bigint "route_group_id"
    t.index ["route_group_id"], name: "index_routes_on_route_group_id"
    t.index ["user_id"], name: "index_routes_on_user_id"
  end

  create_table "routing_waypoints", force: :cascade do |t|
    t.bigint "route_id", null: false
    t.integer "position", null: false
    t.float "lat", null: false
    t.float "lon", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["route_id", "position"], name: "index_routing_waypoints_on_route_id_and_position", unique: true
    t.index ["route_id"], name: "index_routing_waypoints_on_route_id"
  end

  create_table "users", force: :cascade do |t|
    t.string "email", default: "", null: false
    t.string "encrypted_password", default: "", null: false
    t.string "first_name"
    t.string "last_name"
    t.string "username"
    t.string "reset_password_token"
    t.datetime "reset_password_sent_at"
    t.datetime "remember_created_at"
    t.boolean "calendar_public"
    t.string "public_token"
    t.string "google_uid"
    t.string "google_refresh_token"
    t.string "google_access_token"
    t.datetime "google_token_expires_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "email_verified_at"
    t.string "verification_code_digest"
    t.datetime "verification_code_sent_at"
    t.integer "verification_code_attempts", default: 0, null: false
    t.boolean "email_verification_soft", default: false, null: false
    t.string "account_type", default: "individual", null: false
    t.index ["email"], name: "index_users_on_email", unique: true
    t.index ["reset_password_token"], name: "index_users_on_reset_password_token", unique: true
    t.index ["username"], name: "index_users_on_username", unique: true
  end

  add_foreign_key "active_storage_attachments", "active_storage_blobs", column: "blob_id"
  add_foreign_key "active_storage_variant_records", "active_storage_blobs", column: "blob_id"
  add_foreign_key "calendar_entries", "calendar_entries", column: "origin_entry_id", on_delete: :nullify
  add_foreign_key "calendar_entries", "clubs"
  add_foreign_key "calendar_entries", "routes"
  add_foreign_key "calendar_entries", "users"
  add_foreign_key "club_follows", "clubs"
  add_foreign_key "club_follows", "users"
  add_foreign_key "club_memberships", "clubs"
  add_foreign_key "club_memberships", "users"
  add_foreign_key "clubs", "users"
  add_foreign_key "event_comments", "calendar_entries"
  add_foreign_key "event_comments", "event_comments", column: "parent_id"
  add_foreign_key "event_comments", "users"
  add_foreign_key "event_likes", "calendar_entries"
  add_foreign_key "event_likes", "users"
  add_foreign_key "friendships", "users"
  add_foreign_key "friendships", "users", column: "friend_id"
  add_foreign_key "route_climbs", "routes"
  add_foreign_key "route_pois", "routes"
  add_foreign_key "route_pois", "routing_waypoints", on_delete: :nullify
  add_foreign_key "route_reviews", "routes"
  add_foreign_key "route_reviews", "users"
  add_foreign_key "routes", "route_groups"
  add_foreign_key "routes", "users"
  add_foreign_key "routing_waypoints", "routes"
end
