# frozen_string_literal: true

module NewsmastMastodon
  # Reads the `feed:video_local_timeline` Redis feed populated by
  # NewsmastMastodon::VideoLocalTimelineService and re-filters it for the viewer.
  class VideoLocalFeed
    include Redisable

    # @param [Account] account
    # @param [Hash] options
    # @option [Boolean] :exclude_replies
    def initialize(account, options = {})
      @account = account
      @options = options
    end

    # @param [Integer] limit
    # @param [Integer] max_id
    # @param [Integer] since_id
    # @param [Integer] min_id
    # @return [Array<Status>]
    def get(limit, max_id = nil, since_id = nil, min_id = nil)
      status_ids = redis.zrange(NewsmastMastodon::VideoLocalTimelineService::TIMELINE_KEY, 0, -1)
      # Checked on read because BanStatusWorker marks a post after it joins the feed.
      status_ids -= NewsmastMastodon::FeedService.new.excluded_status_ids
      return [] if status_ids.empty?

      scope = Status.where(id: status_ids)
                    .local
                    .where(visibility: :public)
                    .without_reblogs
                    .joins(:account)
                    .merge(Account.without_suspended.without_silenced)
                    .not_excluded_by_account(account)
      scope = scope.without_replies if options[:exclude_replies]

      scope.to_a_paginated_by_id(limit, max_id: max_id, since_id: since_id, min_id: min_id)
    end

    private

    attr_reader :account, :options
  end
end
