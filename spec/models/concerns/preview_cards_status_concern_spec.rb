# frozen_string_literal: true

require "rails_helper"

# Mastodon finds a link's preview after the post is published. The video feed
# also goes by the address in the preview, so it looks at the post again then.
RSpec.describe NewsmastMastodon::Concerns::PreviewCardsStatusConcern, type: :model do
  before { require_host! }

  let(:service) { instance_double(NewsmastMastodon::VideoLocalTimelineService, sync: nil) }
  let!(:local) { Fabricate(:status) }
  let!(:remote) { Fabricate(:status, account: Fabricate(:account, domain: "remote.example")) }

  before { allow(NewsmastMastodon::VideoLocalTimelineService).to receive(:new).and_return(service) }

  def add_previews(video_feed:)
    allow(NewsmastMastodon::VideoTimelineConfig).to receive(:enabled?).and_return(video_feed)
    card = PreviewCard.create!(url: "https://video.example/w/1", title: "A video")
    [ local, remote ].each { |status| PreviewCardsStatus.create!(status: status, preview_card: card) }
  end

  it "checks a local post for the video feed again when it gets a preview" do
    add_previews(video_feed: true)

    expect(service).to have_received(:sync).with(local).once
    expect(service).not_to have_received(:sync).with(remote)
  end

  it "does nothing while the video feed is turned off" do
    add_previews(video_feed: false)

    expect(service).not_to have_received(:sync)
  end
end
