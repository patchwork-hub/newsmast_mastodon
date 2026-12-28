# frozen_string_literal: true

require "rails_helper"

RSpec.describe NewsmastMastodon::Concerns::OverridePrepareNewUser do
  before do
    require_host!
    Setting.registrations_mode = "open"
  end

  # How many welcome mails a new user gets after confirming the address.
  def welcome_mails(value)
    stub_const("ENV", ENV.to_hash.merge("WELCOME_EMAIL_DISABLED" => value).compact)
    sent = 0
    allow(UserMailer).to receive(:welcome).and_wrap_original { |mail, *args| (sent += 1) && mail.call(*args) }
    user = Fabricate(:user, confirmed_at: nil)
    expect { user.confirm }.to change { user.reload.functional? }.from(false).to(true)
    sent
  end

  it "sends a new user no welcome mail with WELCOME_EMAIL_DISABLED" do
    expect([ "true", "TRUE" ].map { |value| welcome_mails(value) }).to eq([ 0, 0 ])
  end

  it "sends a new user one welcome mail without it" do
    expect([ nil, "", "false" ].map { |value| welcome_mails(value) }).to eq([ 1, 1, 1 ])
  end
end
