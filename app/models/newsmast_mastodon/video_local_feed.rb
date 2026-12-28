# frozen_string_literal: true

module NewsmastMastodon
  # Reads the `feed:video_local_timeline` Redis feed populated by
  # NewsmastMastodon::VideoLocalTimelineService and re-filters it for the viewer.
  class VideoLocalFeed < LocalMediaFeed
    TIMELINE_KEY = VideoLocalTimelineService::TIMELINE_KEY
  end
end
