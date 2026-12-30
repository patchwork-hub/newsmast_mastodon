# frozen_string_literal: true

require "rails_helper"

RSpec.describe NewsmastMastodon::Camfed::CognitoTokenVerifier do
  let(:private_key) { OpenSSL::PKey::RSA.generate(2048) }
  let(:jwk) { JWT::JWK.new(private_key.public_key, kid: "cama-test-key").export }
  let(:verifier) { described_class.new }

  before do
    stub_const("ENV", ENV.to_hash.merge(
      "COGNITO_REGION" => "us-east-1",
      "COGNITO_USER_POOL_ID" => "test_pool",
      "COGNITO_APP_CLIENT_IDS" => "mobile-client",
      "COGNITO_APP_CLIENT_IDS_TESTING" => "cli-client"
    ))
    Rails.cache.delete("camfed:cognito:jwks:us-east-1:test_pool")
    allow(verifier).to receive(:fetch_jwks).and_return("keys" => [ jwk ])
  end

  def issue_token(claim_overrides = {}, key: private_key, kid: "cama-test-key")
    claims = {
      "iss" => "https://cognito-idp.us-east-1.amazonaws.com/test_pool",
      "aud" => "mobile-client",
      "sub" => "cognito-subject",
      "token_use" => "id",
      "iat" => Time.now.to_i,
      "exp" => Time.now.to_i + 3600
    }.merge(claim_overrides)
    JWT.encode(claims, key, "RS256", { "kid" => kid })
  end

  it "accepts a valid ID token for the mobile client" do
    expect(verifier.verify!(issue_token)).to include("sub" => "cognito-subject")
  end

  it "accepts the configured staging test client audience" do
    claims = verifier.verify!(issue_token({ "aud" => "cli-client" }))

    expect(claims["aud"]).to eq("cli-client")
  end

  it "rejects tokens from another pool" do
    expect { verifier.verify!(issue_token({ "iss" => "https://issuer.example" })) }
      .to raise_error(described_class::Invalid)
  end

  it "rejects tokens for an unconfigured client" do
    expect { verifier.verify!(issue_token({ "aud" => "other-client" })) }
      .to raise_error(described_class::Invalid)
  end

  it "rejects access tokens" do
    expect { verifier.verify!(issue_token({ "token_use" => "access" })) }
      .to raise_error(described_class::Invalid)
  end

  it "rejects expired tokens" do
    expect { verifier.verify!(issue_token({ "exp" => Time.now.to_i - 1 })) }
      .to raise_error(described_class::Invalid)
  end

  # JWT.encode refuses a non-numeric nbf, so sign the token by hand, as an
  # issuer with a lax serializer would.
  def issue_raw_token(claim_overrides, key: private_key, kid: "cama-test-key")
    claims = {
      "iss" => "https://cognito-idp.us-east-1.amazonaws.com/test_pool",
      "aud" => "mobile-client",
      "sub" => "cognito-subject",
      "token_use" => "id",
      "iat" => Time.now.to_i,
      "exp" => Time.now.to_i + 3600
    }.merge(claim_overrides)
    header = { "alg" => "RS256", "kid" => kid }
    signing_input = [ header, claims ].map { |part| Base64.urlsafe_encode64(part.to_json, padding: false) }.join(".")
    signature = Base64.urlsafe_encode64(key.sign(OpenSSL::Digest.new("SHA256"), signing_input), padding: false)
    "#{signing_input}.#{signature}"
  end

  it "accepts a numeric nbf in the past" do
    expect(verifier.verify!(issue_token({ "nbf" => Time.now.to_i - 60 }))).to include("sub" => "cognito-subject")
  end

  it "rejects a numeric nbf in the future" do
    expect { verifier.verify!(issue_token({ "nbf" => Time.now.to_i + 3600 })) }
      .to raise_error(described_class::Invalid)
  end

  it "signs the hand-built token the same way as JWT.encode" do
    expect(verifier.verify!(issue_raw_token({ "nbf" => Time.now.to_i - 60 }))).to include("sub" => "cognito-subject")
  end

  [ "never", "", "NaN", "0", (Time.now.to_i - 60).to_s, nil ].each do |nbf|
    it "rejects a non-numeric nbf (#{nbf.inspect}) (GHSA-gp6v-qjfx-hrxc)" do
      expect { verifier.verify!(issue_raw_token({ "nbf" => nbf })) }
        .to raise_error(described_class::Invalid)
    end
  end

  it "refetches JWKS when the token key ID is unknown" do
    other_key = OpenSSL::PKey::RSA.generate(2048)
    other_jwk = JWT::JWK.new(other_key.public_key, kid: "rotated-key").export
    allow(verifier).to receive(:fetch_jwks).and_return({ "keys" => [ jwk ] }, { "keys" => [ other_jwk ] })

    expect(verifier.verify!(issue_token({}, key: other_key, kid: "rotated-key"))["sub"]).to eq("cognito-subject")
    expect(verifier).to have_received(:fetch_jwks).twice
  end

  it "reports JWKS fetch failures as unavailable" do
    allow(verifier).to receive(:fetch_jwks).and_raise(described_class::Unavailable)

    expect { verifier.verify!(issue_token) }.to raise_error(described_class::Unavailable)
  end
end
