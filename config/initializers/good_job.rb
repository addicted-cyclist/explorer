# frozen_string_literal: true

# technote.IMG-PERFORMANCE.md §2 — background work: uploads of more than
# ImageVariants::SYNC_BATCH_THRESHOLD routes hand variant generation to
# ImageVariantsJob / RouteImagesWarmupJob instead of blocking the request.
#
# GoodJob keeps the queue in PostgreSQL (no extra broker): the web process
# enqueues, the compose `worker` service (`bundle exec good_job start`) drains.
# The web process does NOT execute jobs — a Puma worker must never spend its
# threads on image processing.
Rails.application.configure do
  # GoodJob is the real adapter in every environment that has a worker
  # (development, production). The test suite keeps ActiveJob's :test adapter
  # so `assert_enqueued_with` / `perform_enqueued_jobs` work without touching a
  # real queue table.
  config.active_job.queue_adapter = :test if Rails.env.test?
  config.active_job.queue_adapter = :good_job unless Rails.env.test?

  config.good_job.tap do |good_job|
    # New dequeue ordering (GoodJob 4.x opt-in) — silences the deprecation
    # warning raised while the queue is configured.
    good_job.dequeue_query_sort = :scheduled_at
    # Never run the executor inside web requests; only `good_job start`
    # (the worker service) or `GoodJob::CLI` performs jobs.
    good_job.execution_mode = :external
    good_job.preserve_job_records = true
    good_job.cleanup_discarded_jobs = true
    # `threads` (GoodJob 4.x) — `max_threads` is deprecated. The env var keeps
    # the compose worker's concurrency tunable without a rebuild.
    good_job.threads = Integer(ENV.fetch("GOOD_JOB_THREADS", 3))
  end
end
