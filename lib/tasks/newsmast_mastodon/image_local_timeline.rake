# frozen_string_literal: true

namespace :newsmast_mastodon do
  namespace :image_local_timeline do
    desc "Rebuild the image local timeline Redis feed (DRY_RUN=true by default)"
    task backfill: :environment do
      config = NewsmastMastodon::ImageTimelineConfig
      unless config.enabled?
        puts "Image local timeline is disabled. Set IMAGE_LOCAL_TIMELINE_ENABLED=true."
        next
      end

      ids = NewsmastMastodon::ImageLocalFeed.eligible_statuses.limit(config.max_items).pluck("statuses.id")
      key = NewsmastMastodon::ImageLocalTimelineService::TIMELINE_KEY
      if ENV.fetch("DRY_RUN", "true") != "false"
        puts "Image local timeline backfill (DRY RUN): would store #{ids.size} statuses in #{key}"
        next
      end

      RedisConnection.with do |redis|
        redis.multi do |transaction|
          transaction.del(key)
          transaction.zadd(key, ids.map { |id| [ id, id ] }) if ids.any?
        end
      end
      puts "Image local timeline backfill (LIVE): stored #{ids.size} statuses in #{key}"
    end
  end
end
