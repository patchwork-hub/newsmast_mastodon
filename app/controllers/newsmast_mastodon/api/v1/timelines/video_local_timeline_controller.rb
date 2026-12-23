# frozen_string_literal: true

module NewsmastMastodon::Api::V1::Timelines
  # GET /api/v1/timelines/video_local_timeline
  #
  # Local public statuses linking to a configured video host
  # (VIDEO_LOCAL_TIMELINE_URL_PREFIXES), read from the `feed:video_local_timeline`
  # Redis feed. Pages are selected newest-first (max_id / since_id / min_id) and
  # each page is shuffled on every request. Returns 404 unless
  # VIDEO_LOCAL_TIMELINE_ENABLED is true and at least one prefix is configured.
  class VideoLocalTimelineController < ::Api::V1::Timelines::BaseController
    include NewsmastMastodon::Overrides::TimelinePatchworkPostReactions

    before_action :require_video_local_timeline_enabled!
    before_action -> { doorkeeper_authorize! :read, :'read:statuses' }
    before_action :require_user!

    PERMITTED_PARAMS = %i[limit exclude_replies].freeze

    def show
      @statuses = load_statuses.shuffle
      @patchwork_post_reactions = build_patchwork_post_reactions(@statuses)

      render json: @statuses,
             each_serializer: REST::StatusSerializer,
             relationships: StatusRelationshipsPresenter.new(@statuses, current_user&.account_id),
             include_patchwork_post_reactions: true,
             patchwork_post_reactions: @patchwork_post_reactions
    end

    private

    def require_video_local_timeline_enabled!
      return if NewsmastMastodon::VideoTimelineConfig.enabled?

      render json: { error: "Record not found" }, status: :not_found
    end

    def load_statuses
      preload_collection(video_local_statuses, Status)
    end

    def video_local_statuses
      NewsmastMastodon::VideoLocalFeed.new(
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

    def next_path
      api_v1_timelines_video_local_timeline_url next_path_params
    end

    def prev_path
      api_v1_timelines_video_local_timeline_url prev_path_params
    end
  end
end
