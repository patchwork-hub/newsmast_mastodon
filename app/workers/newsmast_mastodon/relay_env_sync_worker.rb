# frozen_string_literal: true

module NewsmastMastodon
  # The gem does not schedule this worker. Hosts can schedule it or enqueue
  # it manually to subscribe to missing CUSTOM_RELAY_DOMAINS entries.
  #
  #   NewsmastMastodon::RelayEnvSyncWorker.perform_async
  class RelayEnvSyncWorker
    include Sidekiq::Worker

    sidekiq_options queue: "scheduler", retry: 0,
                    lock: :until_executed,
                    lock_ttl: 5.minutes.to_i

    def perform
      NewsmastMastodon::SyncCustomRelaysService.new.call
    end
  end
end
