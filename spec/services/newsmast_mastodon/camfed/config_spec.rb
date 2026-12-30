# frozen_string_literal: true

require "rails_helper"

RSpec.describe NewsmastMastodon::Camfed::Config do
  before do
    stub_const("ENV", ENV.to_hash.merge(
      "COGNITO_REGION" => "us-west-2",
      "COGNITO_USER_POOL_ID" => "pool-example",
      "COGNITO_APP_CLIENT_IDS" => "mobile, shared",
      "COGNITO_APP_CLIENT_IDS_TESTING" => "cli, shared",
      "CAMFED_OAUTH_APP_ID" => "123",
      "CAMFED_PLACEHOLDER_EMAIL_DOMAIN" => "maildrop.example",
      "COMMUNITY_HMAC_SECRET" => "dummy-secret"
    ))
  end

  it "derives issuer and JWKS URL from pool settings" do
    expect(described_class.issuer).to eq("https://cognito-idp.us-west-2.amazonaws.com/pool-example")
    expect(described_class.jwks_uri).to eq("https://cognito-idp.us-west-2.amazonaws.com/pool-example/.well-known/jwks.json")
  end

  it "combines and de-duplicates production and testing client IDs" do
    expect(described_class.allowed_client_ids).to eq(%w[mobile shared cli])
  end

  it "defaults the Pending role name and allows overriding it" do
    stub_const("ENV", ENV.to_hash.except("CAMFED_PENDING_ROLE"))
    expect(described_class.pending_role_name).to eq("Pending")

    stub_const("ENV", ENV.to_hash.merge("CAMFED_PENDING_ROLE" => " Awaiting review "))
    expect(described_class.pending_role_name).to eq("Awaiting review")
  end

  it "enables Lambda authentication only when the shared secret is configured" do
    expect(described_class.lambda_enabled?).to be(true)
    stub_const("ENV", ENV.to_hash.except("COMMUNITY_HMAC_SECRET"))
    expect(described_class.lambda_enabled?).to be(false)
  end
end
