# frozen_string_literal: true

require "rails_helper"

RSpec.describe NewsmastMastodon::SignupProtection do
  before do
    require_host!
    Object.new.extend(Redisable).with_redis do |redis|
      redis.keys("patchwork:signup:*").each { |key| redis.del(key) }
    end
  end

  let(:guard) { described_class.new(ip: "203.0.113.10", client_id: "test-client") }

  it "counts canonical email variants together without storing the address in Redis keys" do
    [ "a.b+one@example.com", "ab+two@example.com", "AB@example.com" ].each do |email|
      expect(guard.signup(email: email, username: "ordinary")).to be_nil
    end

    expect(guard.signup(email: "ab@example.com", username: "ordinary")).to eq(:signup_email)
    keys = Object.new.extend(Redisable).with_redis { |redis| redis.keys("patchwork:signup:*") }
    expect(keys.join).not_to include("example.com", "ab+", "203.0.113")
  end

  it "reports a domain limit without rejecting signup" do
    allow(ENV).to receive(:fetch).and_call_original
    allow(ENV).to receive(:fetch).with("SIGNUP_DOMAIN_LIMIT", nil).and_return("1")
    allow(Rails.logger).to receive(:info)

    expect(guard.signup(email: "one@example.com", username: "ordinary")).to be_nil
    expect(guard.signup(email: "two@example.com", username: "ordinary")).to be_nil
    expect(Rails.logger).to have_received(:info).with(include("rule=signup_domain mode=report")).twice
  end

  it "rejects the configured bot username pattern explicitly" do
    expect(guard.signup(email: "bot@example.com", username: "bp0123456789abcdef")).to eq(:bot_pattern)
  end
end
