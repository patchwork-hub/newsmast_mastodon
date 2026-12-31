# frozen_string_literal: true

require "rails_helper"

RSpec.describe NewsmastMastodon::ResetHandle do
  before { require_host! }

  it "maps only a fresh public handle to the matching reset and revokes it" do
    user = Fabricate(:user)
    user.update!(reset_password_token: SecureRandom.hex(16), reset_password_sent_at: Time.now.utc)
    handle = described_class.new
    public_id = handle.issue(user)

    expect(public_id).not_to eq(user.reset_password_token)
    expect(handle.user(public_id)).to eq(user)
    expect(handle.user(user.reset_password_token)).to be_nil
    user.update!(reset_password_sent_at: 31.minutes.ago)
    expect(handle.user(public_id)).to be_nil
    user.update!(reset_password_sent_at: Time.now.utc)
    user.update!(reset_password_token: SecureRandom.hex(16))
    expect(handle.user(public_id)).to be_nil

    replacement = handle.issue(user)
    handle.revoke(replacement)
    expect(handle.user(replacement)).to be_nil
    expect(handle.user(handle.issue)).to be_nil
  end
end
