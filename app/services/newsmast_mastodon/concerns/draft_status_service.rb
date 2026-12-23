# frozen_string_literal: true

module NewsmastMastodon
  module Concerns
    # Adds draft support to PostStatusService (`options[:drafted]`).
    #
    # Implemented as small `super`-calling hooks rather than a copy of
    # `PostStatusService#call`, so upstream behaviour in `#call` (idempotency
    # lock, IdempotencyError handling, Antispam handling, ordering) is always
    # inherited from the host Mastodon version.
    #
    # Upstream flow (Mastodon 4.6.10):
    #   preprocess_attributes!
    #   with_idempotency { validate_media!; scheduled? ? schedule_status! : process_status! }
    #   postprocess_status! + bump_potential_friendship! unless scheduled?
    #
    # A draft takes the `process_status!` branch (scheduling wins if both are
    # given), is persisted as a NewsmastMastodon::DraftedStatus, and skips all
    # post-processing (no distribution, notifications, trends, etc.).
    #
    # `options[:replaced_draft]` is the draft that the new record takes the place
    # of, when a draft is edited or published. It is removed in the transaction
    # that saves the new record, so a rejected edit or post leaves it as it was.
    # Upstream queues the delivery jobs after that, once the post is committed.
    module DraftStatusService
      extend ActiveSupport::Concern

      private

      def preprocess_attributes!
        super
        @drafted = @options[:drafted]
        # Removed from the options because `scheduled_options` saves them.
        @replaced_draft = @options.delete(:replaced_draft)
      end

      def drafted?
        @drafted.present?
      end

      def process_status!
        return replacing_draft { draft_status! } if drafted?

        super
      rescue Antispam::SilentlyDrop
        # A draft that stays behind would tell the author that the post was dropped.
        @replaced_draft&.destroy!
        raise
      end

      def schedule_status!
        replacing_draft { super }
      end

      # A post removes the draft itself when it is saved (StatusConcern). A
      # transaction around all of `process_status!` would also undo what Mastodon
      # did before it rejected the post, such as saving a remote account that
      # is mentioned for the first time.
      def status_attributes
        return super if drafted? || scheduled? || @replaced_draft.nil?

        super.merge(replaced_draft: @replaced_draft)
      end

      # For a new draft or a scheduled post. The old draft goes first, so that it
      # doesn't count towards the draft limits. `lock!` raises RecordNotFound when
      # another request already replaced it.
      def replacing_draft
        return yield if @replaced_draft.nil?

        ApplicationRecord.transaction do
          @replaced_draft.lock!.destroy!
          yield
        end
      end

      def postprocess_status!
        return if drafted?

        super
      end

      def bump_potential_friendship!
        return if drafted?

        super
      end

      def idempotency_duplicate
        return super unless drafted?

        @account.patchwork_drafted_statuses.find(@idempotency_duplicate)
      end

      def draft_status!
        status_for_validation = @account.statuses.build(status_attributes)
        safeguard_private_mention_quote!(status_for_validation)

        antispam = Antispam.new(status_for_validation)
        antispam.local_preflight_check!

        raise ActiveRecord::RecordInvalid unless status_for_validation.valid?

        # Marking the status as destroyed is necessary to prevent the status from being
        # persisted when the associated media attachments get updated when creating the
        # drafted status.
        status_for_validation.destroy

        # The following transaction block is needed to wrap the UPDATEs to
        # the media attachments when the drafted status is created
        ApplicationRecord.transaction do
          @status = @account.patchwork_drafted_statuses.create!(drafted_status_attributes)
        end
      rescue Antispam::SilentlyDrop
        # Mirrors upstream `schedule_status!`: return an unsaved record so the
        # client sees success while nothing is persisted.
        @status = @account.patchwork_drafted_statuses.new(drafted_status_attributes).tap(&:delete)
      end

      def drafted_status_attributes
        {
          media_attachments: @media || [],
          params: scheduled_options
        }
      end
    end
  end
end
