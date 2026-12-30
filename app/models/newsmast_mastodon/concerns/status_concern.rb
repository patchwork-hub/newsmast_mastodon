# frozen_string_literal: true

#   custom_feeds/.../status_concern.rb    (mix channel timeline callbacks)
#   posts/.../status_concern.rb           (fetch_reblogs, without_original_statuses, without_direct_statuses, boost_posts)
module NewsmastMastodon
  module Concerns
    module StatusConcern
      extend ActiveSupport::Concern

      included do
        # --- Scopes ---
        scope :domain_filter_by_server_setting_scope, ->(account) {
          where.not(account_id: account.excluded_domain_by_server_setting_federation)
        }

        scope :without_banned,             -> { where(statuses: { is_banned: false }) }
        # Override Status::SearchConcern scope
        scope :indexable,                  -> { without_reblogs.without_banned.public_visibility.joins(:account).where(account: { indexable: true }) }

        scope :without_local_only,         -> { where(local_only: [ false, nil ]) }

        scope :fetch_reblogs,              -> { where.not(statuses: { reblog_of_id: nil }) }
        scope :without_original_statuses,  -> { where.not(reply: false) }
        scope :without_direct_statuses,    -> { where.not(visibility: Status.visibilities[:direct]) }

        scope :tagged_without, ->(tag_ids) {
          return all if tag_ids.blank?

          where.not(id: Status.joins(:statuses_tags).where(statuses_tags: { tag_id: tag_ids }).select(:id))
        }

        # The draft that this post is published from (DraftStatusService). It goes
        # in the transaction that saves the post. `lock!` raises RecordNotFound
        # when another request already published or edited it.
        attr_accessor :replaced_draft

        # --- Callbacks ---
        before_create :set_locality
        before_create -> { replaced_draft.lock!.destroy! }, if: :replaced_draft

        after_create_commit :filter_banned_keywords

        after_create :add_status_to_mix_channel_local_timeline, if: :for_you_timeline_enabled?
        after_destroy :remove_status_from_mix_channel_local_timeline, if: :for_you_timeline_enabled?

        # Separate method names: Rails keeps only the last of after_create_commit /
        # after_update_commit when both point at the same method.
        after_create_commit  :add_status_to_video_local_timeline, if: :video_local_timeline_enabled?
        after_update_commit  :resync_status_in_video_local_timeline, if: :video_local_timeline_update_relevant?
        after_destroy_commit :remove_status_from_video_local_timeline, if: :video_local_timeline_enabled?

        after_commit :sync_image_local_timeline, on: %i[create update destroy], if: :image_local_timeline_enabled?

        after_create :boost_posts, if: :boost_posts_enabled?

        # --- Instance methods ---
        def local_only?
          local_only
        end

        def mentioned_account?(account_id)
          mentions.any? { |mention| mention.account_id == account_id }
        end
      end

      def search_word_in_status(keyword)
        sanitized_text = text.gsub(/<br\s*\/?>/, " ").gsub(/<\/?p>/, " ")
        sanitized_text = ActionView::Base.full_sanitizer.sanitize(sanitized_text)
        # As a word of its own, also next to punctuation ("casino!", "(casino)").
        # Not in a hashtag, which has its own filter, nor in a mention or a link.
        regex = /(?:^|[\s("'“‘«\[{¿¡])#{Regexp.escape(keyword)}(?:[\s#,.!?;:…)"'”’»\]}]|\z)/i
        !!(sanitized_text =~ regex)
      end

      private

      def set_locality
        self.local_only = reblog.local_only if reblog?
      end

      def filter_banned_keywords
        # Local statuses are enqueued from Mastodon's PostStatusService after post-processing.
        return if local?

        NewsmastMastodon::BanStatusWorker.perform_async(id)
      end

      def for_you_timeline_enabled?
        ActiveModel::Type::Boolean.new.cast(ENV["FOR_YOU_TIMELINE_ENABLED"])
      end

      def add_status_to_mix_channel_local_timeline
        if local? && public_visibility?
          NewsmastMastodon::CustomTimelineService.new.add_custom_public_status(id)
        end
      end

      def remove_status_from_mix_channel_local_timeline
        if local? && public_visibility?
          NewsmastMastodon::CustomTimelineService.new.remove_custom_public_status(id)
        end
      end

      def boost_posts_enabled?
        ENV["BOOST_POST_ENABLED"].present? && ENV["BOOST_POST_ENABLED"].to_s.downcase == "true"
      end

      def image_local_timeline_enabled?
        local? && NewsmastMastodon::ImageTimelineConfig.enabled?
      end

      def sync_image_local_timeline
        service = NewsmastMastodon::ImageLocalTimelineService.new
        if destroyed?
          service.remove_status(id)
        elsif previously_new_record?
          service.add_status(id) if service.eligible?(self)
        elsif saved_change_to_ordered_media_attachment_ids? || saved_change_to_visibility? || saved_change_to_deleted_at?
          service.sync(self)
        end
      rescue Redis::BaseError => e
        Rails.logger.warn("Image local timeline sync failed for status #{id}: #{e.class}")
      end

      def video_local_timeline_enabled?
        NewsmastMastodon::VideoTimelineConfig.enabled?
      end

      def video_local_timeline_update_relevant?
        video_local_timeline_enabled? &&
          (saved_change_to_text? || saved_change_to_visibility? || saved_change_to_deleted_at?)
      end

      def add_status_to_video_local_timeline
        return unless local?

        NewsmastMastodon::VideoLocalTimelineService.new.sync(self)
      rescue Redis::BaseError => e
        Rails.logger.warn("Video local timeline sync failed for status #{id}: #{e.class}")
      end

      def resync_status_in_video_local_timeline
        add_status_to_video_local_timeline
      end

      def remove_status_from_video_local_timeline
        return unless local?

        NewsmastMastodon::VideoLocalTimelineService.new.remove_status(id)
      rescue Redis::BaseError => e
        Rails.logger.warn("Video local timeline removal failed for status #{id}: #{e.class}")
      end

      def boost_posts
        return unless local? && !local_only? && !reblog? && !reply?
        return unless ENV.values_at("BOOST_POST_INSTANCE_URL", "BOOST_POST_USERNAME", "BOOST_POST_USER_DOMAIN").all?(&:present?)

        post_url = ActivityPub::TagManager.instance.url_for(self)
        return unless post_url

        NewsmastMastodon::BoostPostWorker.perform_async(post_url)
      end
    end
  end
end
