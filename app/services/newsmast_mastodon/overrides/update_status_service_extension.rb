# frozen_string_literal: true


module NewsmastMastodon
  module Overrides
    module UpdateStatusServiceExtension
      private

      def broadcast_updates!
        DistributionWorker.perform_async(@status.id, { "update" => true })
        ActivityPub::StatusUpdateDistributionWorker.perform_async(@status.id) unless @status.local_only?

        # An edit can add a filtered keyword or hashtag.
        NewsmastMastodon::BanStatusWorker.perform_async(@status.id, { "update" => true })
      end
    end
  end
end
