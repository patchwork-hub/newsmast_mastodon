# frozen_string_literal: true

module NewsmastMastodon
  class LocalMediaTimelineService < BaseService
    include Redisable

    def timeline_key
      self.class::TIMELINE_KEY
    end

    # Trim the feed to its maximum size by removing older items
    def trim(connection = redis)
      connection.zremrangebyrank(timeline_key, 0, -(self.class::CONFIG.max_items + 1))
    end

    def add_status(status_id)
      return unless status_id

      redis.multi do |transaction|
        transaction.zadd(timeline_key, status_id, status_id)
        trim(transaction)
      end
    end

    def remove_status(status_id)
      return unless status_id

      redis.zrem(timeline_key, status_id)
    end

    # Adds the status when it qualifies, otherwise removes it.
    #
    # @param status [Status, nil]
    def sync(status)
      return if status.nil?

      eligible?(status) ? add_status(status.id) : remove_status(status.id)
    end

    # @param status [Status]
    # @return [Boolean]
    def eligible?(status)
      return false unless status.local? && status.public_visibility? && !status.reblog?
      return false if status.discarded?

      account = status.account
      !account.nil? && !account.suspended? && !account.silenced?
    end
  end
end
