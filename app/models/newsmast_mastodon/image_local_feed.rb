# frozen_string_literal: true

module NewsmastMastodon
  class ImageLocalFeed < LocalMediaFeed
    TIMELINE_KEY = ImageLocalTimelineService::TIMELINE_KEY

    def self.eligible_statuses
      # Edits retain old attachments. Match only the current selection, or all
      # attached media for legacy statuses without an ordered list.
      images = MediaAttachment.where("media_attachments.status_id = statuses.id")
                              .where("statuses.ordered_media_attachment_ids IS NULL OR media_attachments.id = ANY(statuses.ordered_media_attachment_ids)")
                              .group(:status_id)
                              .having("bool_and(media_attachments.type = ?)", MediaAttachment.types.fetch("image"))
                              .select(1)

      super.merge(Account.local).where(images.arel.exists)
    end
  end
end
