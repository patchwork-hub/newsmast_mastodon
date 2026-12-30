# frozen_string_literal: true

module NewsmastMastodon
  module Overrides
    module TrendsStatusesControllerExtension
      include TimelinePatchworkPostReactions

      def index
        super
        decorate_statuses_response!
      end

      private

      # Visitors who aren't signed in don't get local-only posts. Each call that
      # Mastodon chains onto the query clones it, and a clone keeps the module.
      def statuses_from_trends
        current_account.nil? ? super.extend(LocalOnly::TrendsQueryFilter) : super
      end
    end
  end
end
