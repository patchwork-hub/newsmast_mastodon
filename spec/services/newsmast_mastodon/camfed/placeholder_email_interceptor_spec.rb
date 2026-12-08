# frozen_string_literal: true

require "rails_helper"

RSpec.describe NewsmastMastodon::Camfed::PlaceholderEmailInterceptor do
  before do
    stub_const("ENV", ENV.to_hash.merge("CAMFED_PLACEHOLDER_EMAIL_DOMAIN" => "maildrop.example"))
  end

  it "suppresses messages addressed to the placeholder domain" do
    message = Mail.new
    message.to = "CAMA member <member@maildrop.example>"

    described_class.delivering_email(message)

    expect(message.perform_deliveries).to be(false)
  end

  it "leaves unrelated recipients deliverable" do
    message = Mail.new
    message.to = "member@example.org"

    described_class.delivering_email(message)

    expect(message.perform_deliveries).to be(true)
  end
end
