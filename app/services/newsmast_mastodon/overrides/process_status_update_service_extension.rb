# frozen_string_literal: true

module NewsmastMastodon
  module Overrides
    # For ActivityPub::ProcessStatusUpdateService: edits of posts from other servers.
    module ProcessStatusUpdateServiceExtension
      private

      def broadcast_updates!
        super
        NewsmastMastodon::BanStatusWorker.perform_async(@status.id, { "update" => true })
      end
    end
  end
end
