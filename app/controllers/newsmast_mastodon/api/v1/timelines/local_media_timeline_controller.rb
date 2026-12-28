# frozen_string_literal: true

module NewsmastMastodon::Api::V1::Timelines
  class LocalMediaTimelineController < ::Api::V1::Timelines::BaseController
    include NewsmastMastodon::Overrides::TimelinePatchworkPostReactions

    before_action :require_local_media_timeline_enabled!
    before_action -> { doorkeeper_authorize! :read, :'read:statuses' }
    before_action :require_user!

    PERMITTED_PARAMS = %i[limit exclude_replies].freeze

    private

    def render_statuses(statuses)
      @statuses = statuses
      @patchwork_post_reactions = build_patchwork_post_reactions(@statuses)

      render json: @statuses,
             each_serializer: REST::StatusSerializer,
             relationships: StatusRelationshipsPresenter.new(@statuses, current_user&.account_id),
             include_patchwork_post_reactions: true,
             patchwork_post_reactions: @patchwork_post_reactions
    end

    def require_local_media_timeline_enabled!
      return if self.class::CONFIG.enabled?

      render json: { error: "Record not found" }, status: :not_found
    end

    def load_statuses
      preload_collection(local_media_statuses, Status)
    end

    def local_media_statuses
      self.class::FEED.new(
        current_account,
        exclude_replies: truthy_param?(:exclude_replies)
      ).get(
        limit_param(DEFAULT_STATUSES_LIMIT),
        params[:max_id],
        params[:since_id],
        params[:min_id]
      )
    end

    # The page is shuffled, so take the boundaries from the ids rather than
    # from the first/last element.
    def pagination_max_id
      @statuses.map(&:id).min
    end

    def pagination_since_id
      @statuses.map(&:id).max
    end
  end
end
