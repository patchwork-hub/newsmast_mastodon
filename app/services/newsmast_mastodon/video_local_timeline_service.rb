# frozen_string_literal: true

module NewsmastMastodon
  # Maintains the `feed:video_local_timeline` Redis sorted set (score = status id)
  # holding local public statuses that link to a configured video host
  # (see NewsmastMastodon::VideoTimelineConfig).
  class VideoLocalTimelineService < BaseService
    include Redisable

    TIMELINE_KEY = "feed:video_local_timeline"

    def timeline_key
      TIMELINE_KEY
    end

    # Trim the feed to its maximum size by removing older items
    def trim
      redis.zremrangebyrank(timeline_key, 0, -(VideoTimelineConfig.max_items + 1))
    end

    def add_status(status_id)
      return unless status_id

      redis.zadd(timeline_key, status_id, status_id)
      trim
    end

    def remove_status(status_id)
      return unless status_id

      redis.zrem(timeline_key, status_id)
    end

    # Adds the status when it qualifies, otherwise removes it.
    #
    # @param status [Status, nil]
    def sync(status)
      return if status.nil?

      eligible?(status) ? add_status(status.id) : remove_status(status.id)
    end

    # @param status [Status]
    # @return [Boolean]
    def eligible?(status)
      return false unless status.local? && status.public_visibility? && !status.reblog?
      return false if status.discarded?

      account = status.account
      return false if account.nil? || account.suspended? || account.silenced?

      VideoTimelineConfig.text_matches?(status.text) || preview_card_matches?(status)
    end

    private

    def preview_card_matches?(status)
      link = PreviewCardsStatus.includes(:preview_card).find_by(status_id: status.id)
      return false if link.nil?

      VideoTimelineConfig.url_matches?(link.url) || VideoTimelineConfig.url_matches?(link.preview_card&.url)
    end
  end
end
