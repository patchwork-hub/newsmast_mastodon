# frozen_string_literal: true

require "rails_helper"

RSpec.describe NewsmastMastodon::ImageLocalTimelineService, type: :service do
  subject(:service) { described_class.new }

  let(:redis) { double("Redis", zadd: true, zrem: true, zremrangebyrank: true) }
  let(:key) { "feed:image_local_timeline" }
  let(:account) { double("Account", local?: true, suspended?: false, silenced?: false) }
  let(:image) { double("Image", image?: true) }

  def post(**attributes)
    double("Status", {
      id: 101, local?: true, public_visibility?: true, reblog?: false, discarded?: false,
      account: account, ordered_media_attachment_ids: [ 1 ], ordered_media_attachments: [ image ]
    }.merge(attributes))
  end

  before do
    allow(service).to receive(:redis).and_return(redis)
    allow(redis).to receive(:multi).and_yield(redis)
  end

  it "caches a multi-image post once and trims the sorted set in the same transaction" do
    allow(NewsmastMastodon::ImageTimelineConfig).to receive(:max_items).and_return(25)
    service.sync(post(ordered_media_attachments: [ image, image ]))

    expect(redis).to have_received(:multi).once
    expect(redis).to have_received(:zadd).with(key, 101, 101).once
    expect(redis).to have_received(:zremrangebyrank).with(key, 0, -26)
  end

  {
    "remote" => { local?: false },
    "private" => { public_visibility?: false },
    "a boost" => { reblog?: true },
    "deleted" => { discarded?: true },
    "without attachments" => { ordered_media_attachments: [] }
  }.each do |description, attributes|
    it "removes a post that is #{description}" do
      service.sync(post(**attributes))
      expect(redis).to have_received(:zrem).with(key, 101)
      expect(redis).not_to have_received(:zadd)
    end
  end

  it "rejects remote, silenced and suspended authors" do
    [ { local?: false }, { silenced?: true }, { suspended?: true } ].each do |flags|
      allow(account).to receive_messages(flags)
      expect(service.eligible?(post)).to be(false)
      allow(account).to receive_messages(local?: true, silenced?: false, suspended?: false)
    end
  end

  it "rejects video-only and mixed attachments" do
    video = double("Video", image?: false)
    expect(service.eligible?(post(ordered_media_attachments: [ video ]))).to be(false)
    expect(service.eligible?(post(ordered_media_attachments: [ image, video ]))).to be(false)
  end

  it "skips loading media when the last attachment has been removed" do
    status = post(ordered_media_attachment_ids: [])
    expect(status).not_to receive(:ordered_media_attachments)
    service.sync(status)
    expect(redis).to have_received(:zrem).with(key, 101)
  end

  it "skips the database and content filters for an empty feed" do
    feed = NewsmastMastodon::ImageLocalFeed.new(account)
    allow(feed).to receive(:redis).and_return(redis)
    allow(redis).to receive(:zrange).with(key, 0, -1).and_return([])
    expect(NewsmastMastodon::FeedService).not_to receive(:new)
    expect(feed.get(20)).to eq([])
  end
end
