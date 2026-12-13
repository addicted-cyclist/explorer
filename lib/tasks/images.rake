# frozen_string_literal: true

# technote.IMG-PERFORMANCE.md §3 — mandatory backfill of the WebP derivatives
# for everything that shipped before the variants existed (legacy avatars and
# every route thumb captured as a raw 1440x480 PNG). The work itself lives in
# ImageVariantsWarmer; these tasks are just the two entry points.
#
#   bin/rails images:warm        # inline, one-off controlled run
#   bin/rails images:warm:async  # enqueue the same work for the GoodJob worker
namespace :images do
  desc "Generate every missing WebP image variant inline (avatars + route thumbs)"
  task warm: :environment do
    result = ImageVariantsWarmer.warm_inline
    puts "Avatars: #{result.avatars} processed. Route thumbs: #{result.routes} processed."
  end

  desc "Enqueue variant generation for every image still missing a WebP derivative"
  task "warm:async": :environment do
    result = ImageVariantsWarmer.warm_async
    puts "Queued #{result.avatars} avatars and #{result.routes} route thumbs."
  end
end
