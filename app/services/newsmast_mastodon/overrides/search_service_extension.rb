# frozen_string_literal: true

module NewsmastMastodon
  module Overrides
    module SearchServiceExtension
      private

      def perform_accounts_search!
        # Passed only when asked for, so that a plain search stays Mastodon's.
        local_only = { local_only: true } if @options[:local_only]

        AccountSearchService.new.call(
          @query,
          @account,
          limit: @limit,
          resolve: @resolve,
          offset: @offset,
          use_searchable_text: true,
          following: @following,
          start_with_hashtag: @query.start_with?("#"),
          query_fasp: @options[:query_fasp],
          **local_only.to_h
        )
      end
    end
  end
end
