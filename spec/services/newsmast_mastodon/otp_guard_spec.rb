# frozen_string_literal: true

require "rails_helper"

RSpec.describe NewsmastMastodon::OtpGuard do
  def digits(value)
    allow(ENV).to receive(:fetch).and_call_original
    allow(ENV).to receive(:fetch).with("OTP_CODE_LENGTH", anything).and_return(value)
    described_class.code_length
  end

  it "makes codes of 4 digits, which the published apps need, unless it is told otherwise" do
    expect(digits(nil)).to eq(4)
    expect(digits("6")).to eq(6)
    expect(digits("8")).to eq(8)
  end

  it "never makes shorter codes, and ignores what isn't a length" do
    [ "", "0", "3", "-6", "9", "100", "six", "6.5", "6 digits" ].each { |value| expect(digits(value)).to eq(4), value }
  end

  it "mails and stores a code of that length, zeros included" do
    require_host!
    user = Fabricate(:user)
    digits("6")
    allow(SecureRandom).to receive(:random_number).with(1_000_000).and_return(42)

    expect(described_class.new(user).new_code!(:reset)).to eq("000042")
    expect(described_class.new(user).code?(:reset, "000042")).to be(true)
    expect(described_class.new(user).code?(:reset, "0042")).to be(false)
  end

  it "expires signup codes after ten minutes and gives each code five attempts" do
    require_host!
    user = Fabricate(:user)
    guard = described_class.new(user)
    guard.new_code!(:token)
    key = "patchwork:otp:code:token:#{user.id}"
    ttl = Object.new.extend(Redisable).with_redis { |redis| redis.ttl(key) }

    expect(ttl).to be_between(1, 10.minutes.to_i)
    5.times { expect(guard.attempt?(:token)).to be(true) }
    expect(guard.attempt?(:token)).to be(false)
    guard.new_code!(:token)
    expect(guard.attempt?(:token)).to be(true)
  end
end
