# frozen_string_literal: true

module NewsmastMastodon::Api::V1::Timelines
  # GET /api/v1/timelines/video_local_timeline
  class VideoLocalTimelineController < LocalMediaTimelineController
    CONFIG = NewsmastMastodon::VideoTimelineConfig
    FEED = NewsmastMastodon::VideoLocalFeed

    def show
      render_statuses(load_statuses.shuffle)
    end

    private

    def next_path
      api_v1_timelines_video_local_timeline_url next_path_params
    end

    def prev_path
      api_v1_timelines_video_local_timeline_url prev_path_params
    end
  end
end
