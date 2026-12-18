# frozen_string_literal: true

# Rebuild the feed:video_local_timeline Redis sorted set from statuses already
# stored in the database (local, public, non-reblog statuses whose text or link
# preview URL matches VIDEO_LOCAL_TIMELINE_URL_PREFIXES).
#
# Usage:
#   DRY_RUN=true  bundle exec rake newsmast_mastodon:video_local_timeline:backfill
#   DRY_RUN=false bundle exec rake newsmast_mastodon:video_local_timeline:backfill
namespace :newsmast_mastodon do
  namespace :video_local_timeline do
    desc "Rebuild the video local timeline Redis feed from existing statuses (DRY_RUN=true by default)"
    task backfill: :environment do
      dry_run  = ENV.fetch("DRY_RUN", "true") != "false"
      prefixes = NewsmastMastodon::VideoTimelineConfig.url_prefixes

      unless NewsmastMastodon::VideoTimelineConfig.enabled?
        puts "Video local timeline is disabled. Set VIDEO_LOCAL_TIMELINE_ENABLED=true and VIDEO_LOCAL_TIMELINE_URL_PREFIXES."
        next
      end

      max     = NewsmastMastodon::VideoTimelineConfig.max_items
      service = NewsmastMastodon::VideoLocalTimelineService.new
      key     = service.timeline_key

      # Coarse SQL filter; VideoLocalTimelineService#eligible? applies the exact rules.
      patterns = prefixes.map { |prefix| "#{ActiveRecord::Base.sanitize_sql_like(prefix)}%" }
      text_patterns = patterns.map { |pattern| "%#{pattern}" }

      card_status_ids = PreviewCardsStatus
                          .left_joins(:preview_card)
                          .where("preview_cards_statuses.url ILIKE ANY (ARRAY[?]) OR preview_cards.url ILIKE ANY (ARRAY[?])", patterns, patterns)
                          .select(:status_id)

      base = Status.local.where(visibility: :public).without_reblogs
      candidates = base.where("statuses.text ILIKE ANY (ARRAY[?])", text_patterns)
                       .or(base.where(id: card_status_ids))
                       .includes(:account)

      status_ids = []
      cursor = nil

      loop do
        batch = (cursor ? candidates.where(statuses: { id: ...cursor }) : candidates).limit(500).to_a
        break if batch.empty?

        batch.each do |status|
          status_ids << status.id if service.eligible?(status)
          break if status_ids.size >= max
        end

        break if status_ids.size >= max

        cursor = batch.last.id
      end

      if dry_run
        puts "Video local timeline backfill (DRY RUN): would store #{status_ids.size} statuses in #{key} for #{prefixes.join(', ')}"
        next
      end

      redis = Object.new.extend(Redisable).redis
      redis.multi do |transaction|
        transaction.del(key)
        transaction.zadd(key, status_ids.map { |id| [ id, id ] }) if status_ids.any?
      end
      service.trim

      puts "Video local timeline backfill (LIVE): stored #{status_ids.size} statuses in #{key} for #{prefixes.join(', ')}"
    end
  end
end
