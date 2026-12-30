# frozen_string_literal: true

module NewsmastMastodon
  module Concerns
    # Link preview cards are attached asynchronously after a status is created,
    # so re-check the status for the video local timeline once its card exists.
    module PreviewCardsStatusConcern
      extend ActiveSupport::Concern

      included do
        after_create_commit :sync_status_in_video_local_timeline,
                            if: -> { NewsmastMastodon::VideoTimelineConfig.enabled? }
      end

      private

      def sync_status_in_video_local_timeline
        return unless status&.local?

        NewsmastMastodon::VideoLocalTimelineService.new.sync(status)
      rescue Redis::BaseError => e
        Rails.logger.warn("Video local timeline sync failed for status #{status_id}: #{e.class}")
      end
    end
  end
end
