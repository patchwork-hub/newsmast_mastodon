# frozen_string_literal: true

module NewsmastMastodon
  module Overrides
    # Keeps "Local Only" posts on this server: only accounts of this server can
    # read them, so visitors who aren't signed in and other servers can't.
    #
    # StatusPolicyExtension decides about a single post, wherever Mastodon asks
    # the policy (its page, ActivityPub object, API, media, polls and quotes).
    # The other modules cover places that list or send posts without asking it.
    # Feeds are covered by PublicFeedConcern, ExtendedAccountStatusesFilter and
    # TrendsStatusesControllerExtension.
    module LocalOnly
      # StatusPolicy
      module StatusPolicyExtension
        def show?
          return false if record.local_only? && !current_account&.local?

          super
        end
      end

      # AccountsController: the RSS feeds of an account
      module AccountsControllerExtension
        private

        def default_statuses
          super.without_local_only
        end
      end

      # Api::OEmbedController, which only checks the visibility
      module OEmbedControllerExtension
        private

        def require_public_status!
          return not_found if @status.local_only?

          super
        end
      end

      # ActivityPub::RepliesController, which includes the author's own replies in full
      module RepliesControllerExtension
        private

        def set_replies
          super
          @replies = @replies.without_local_only
        end
      end

      # ActivityPub::CollectionsController, which includes pinned posts in full
      module CollectionsControllerExtension
        private

        def set_items
          super
          @items = @items.reject { |item| item.is_a?(Status) && item.local_only? } if params[:id] == "featured"
        end
      end

      # The ActivityPub workers that send a status to other servers
      module DistributionWorkerExtension
        def perform(status_id, *)
          return if Status.exists?(id: status_id, local_only: true)

          super
        end
      end

      # ActivityPub::QuoteRequestWorker, which sends the quoting post in full to
      # the server of the quoted one
      module QuoteRequestWorkerExtension
        def perform(quote_id)
          return if Quote.find_by(id: quote_id)&.status&.local_only?

          super
        end
      end

      # Extends the Trends::Statuses::Query of TrendsStatusesControllerExtension
      module TrendsQueryFilter
        def to_arel
          super.without_local_only
        end
      end

      # AnnualReport::TopStatuses. Annual reports have a public share page.
      module TopStatusesExtension
        private

        def base_scope
          super.without_local_only
        end
      end

      # AnnualReportsPresenter: reports generated before the top post was filtered
      module AnnualReportsPresenterExtension
        def statuses
          super.without_local_only
        end
      end
    end
  end
end
