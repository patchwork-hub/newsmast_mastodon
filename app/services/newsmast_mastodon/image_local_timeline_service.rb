# frozen_string_literal: true

module NewsmastMastodon
  class ImageLocalTimelineService < LocalMediaTimelineService
    CONFIG = ImageTimelineConfig
    TIMELINE_KEY = "feed:image_local_timeline"

    def eligible?(status)
      return false if status.ordered_media_attachment_ids == []
      return false unless super && status.account.local?

      attachments = status.ordered_media_attachments
      attachments.any? && attachments.all?(&:image?)
    end
  end
end
