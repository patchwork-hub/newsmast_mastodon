# frozen_string_literal: true

require "rails_helper"

RSpec.describe NewsmastMastodon::RelayEnvSyncWorker, type: :worker do
  before do
    require_host!
    allow(ActivityPub::DeliveryWorker).to receive(:perform_async)
  end

  def sync(domains)
    stub_const("ENV", ENV.to_hash.merge("CUSTOM_RELAY_DOMAINS" => domains))
    described_class.new.perform
  end

  it "leaves scheduling to the host" do
    expect(Rails.root.join("config/sidekiq.yml").read).not_to include(described_class.name)
    expect(Sidekiq.schedule.to_h.values.map { |job| job["class"].to_s }).not_to include(described_class.name)
  end

  it "adds each missing relay once and keeps previous subscriptions and timelines" do
    old_domain = "old-#{SecureRandom.hex(6)}.test"
    old_url = NewsmastMastodon::CustomRelayConfig.inbox_url_for(old_domain)
    new_url = NewsmastMastodon::CustomRelayConfig.inbox_url_for("new.test")
    previous = Relay.create!(inbox_url: old_url, state: :accepted)
    key = NewsmastMastodon::RelayFeed.timeline_key(old_domain)

    Object.new.extend(Redisable).with_redis do |redis|
      redis.zadd(key, 1, "123")
      expect(sync(old_domain)).to include(added: 0, removed: 0)
      expect(sync("new.test")).to include(added: 1, removed: 0)
      added = Relay.find_by!(inbox_url: new_url)
      expect(added).to be_pending
      expect(sync("new.test")).to include(added: 0, removed: 0)
      expect(sync("")).to include(added: 0, removed: 0)

      expect(previous.reload).to be_accepted
      expect(added.reload).to be_pending
      expect(redis.zrange(key, 0, -1)).to eq([ "123" ])
      expect(ActivityPub::DeliveryWorker).to have_received(:perform_async).once
      expect(ActivityPub::DeliveryWorker).to have_received(:perform_async).with(
        satisfy { |payload| JSON.parse(payload)["type"] == "Follow" }, anything, new_url
      )
    ensure
      redis.del(key)
    end
  end
end
