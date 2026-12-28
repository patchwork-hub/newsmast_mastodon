# frozen_string_literal: true

require "rails_helper"

RSpec.describe NewsmastMastodon::VideoLocalTimelineService, type: :service do
  subject(:service) do
    redis = fake_redis
    described_class.new.tap { |instance| instance.define_singleton_method(:redis) { redis } }
  end

  let(:fake_redis) { double("Redis", zadd: true, zrem: true, zremrangebyrank: true) }
  let(:key) { "feed:video_local_timeline" }
  let(:account) { double("Account", suspended?: false, silenced?: false) }
  let(:link) { nil }
  let(:preview_cards_status_class) { double("PreviewCardsStatus") }

  def status_double(**overrides)
    double(
      "Status",
      {
        id: 100, local?: true, public_visibility?: true, reblog?: false, discarded?: false,
        account: account, text: "Watch https://buehne-ptube.channel.org/w/abc"
      }.merge(overrides)
    )
  end

  around do |example|
    original = ENV.fetch("VIDEO_LOCAL_TIMELINE_URL_PREFIXES", nil)
    ENV["VIDEO_LOCAL_TIMELINE_URL_PREFIXES"] = "https://buehne-ptube.channel.org"
    example.run
  ensure
    original.nil? ? ENV.delete("VIDEO_LOCAL_TIMELINE_URL_PREFIXES") : ENV["VIDEO_LOCAL_TIMELINE_URL_PREFIXES"] = original
  end

  before do
    allow(fake_redis).to receive(:multi).and_yield(fake_redis)
    stub_const("PreviewCardsStatus", preview_cards_status_class)
    allow(preview_cards_status_class).to receive_message_chain(:includes, :find_by).and_return(link)
  end

  it "#add_status adds the status and trims the feed to the max size" do
    service.add_status(100)

    expect(fake_redis).to have_received(:zadd).with(key, 100, 100)
    expect(fake_redis).to have_received(:zremrangebyrank).with(key, 0, -401)
  end

  it "#remove_status removes the status" do
    service.remove_status(100)

    expect(fake_redis).to have_received(:zrem).with(key, 100)
  end

  describe "#sync" do
    it "adds a local public status whose text links to the video host" do
      service.sync(status_double)

      expect(fake_redis).to have_received(:zadd).with(key, 100, 100)
    end

    context "when only the preview card URL matches" do
      let(:link) do
        double("PreviewCardsStatus", url: "https://short.link/x",
                                     preview_card: double("PreviewCard", url: "https://buehne-ptube.channel.org/w/abc"))
      end

      it "adds the status" do
        service.sync(status_double(text: "Watch https://short.link/x"))

        expect(fake_redis).to have_received(:zadd).with(key, 100, 100)
      end
    end

    {
      "remote" => { local?: false },
      "not public" => { public_visibility?: false },
      "a reblog" => { reblog?: true },
      "deleted" => { discarded?: true },
      "not linking to the video host" => { text: "Watch https://youtube.com/watch?v=1" }
    }.each do |description, overrides|
      it "removes the status when it is #{description}" do
        service.sync(status_double(**overrides))

        expect(fake_redis).not_to have_received(:zadd)
        expect(fake_redis).to have_received(:zrem).with(key, 100)
      end
    end

    it "removes the status when its account is suspended" do
      service.sync(status_double(account: double("Account", suspended?: true, silenced?: false)))

      expect(fake_redis).to have_received(:zrem).with(key, 100)
    end
  end
end
