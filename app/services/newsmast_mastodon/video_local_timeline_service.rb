# frozen_string_literal: true

module NewsmastMastodon
  # Maintains the `feed:video_local_timeline` Redis sorted set (score = status id)
  # holding local public statuses that link to a configured video host
  # (see NewsmastMastodon::VideoTimelineConfig).
  class VideoLocalTimelineService < LocalMediaTimelineService
    CONFIG = VideoTimelineConfig
    TIMELINE_KEY = "feed:video_local_timeline"

    def eligible?(status)
      return false unless super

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
