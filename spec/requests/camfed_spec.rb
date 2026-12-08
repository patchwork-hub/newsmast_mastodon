# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Camfed API", type: :request do
  let(:secret) { "cama-request-spec-secret" }
  let(:timestamp) { Time.now.to_i.to_s }
  let(:body) { '{"sub":"subject-123","username":"cama_member","email":null,"display_name":null}' }

  def signed_headers(raw_body, timestamp_value)
    signature = OpenSSL::HMAC.hexdigest("SHA256", secret, "#{timestamp_value}.#{raw_body}")
    {
      "CONTENT_TYPE" => "application/json",
      "X-CAMA-Timestamp" => timestamp_value,
      "X-CAMA-Signature" => signature
    }
  end

  it "accepts a valid Lambda signature over the exact raw body" do
    require_host!
    stub_const("ENV", ENV.to_hash.merge("COMMUNITY_HMAC_SECRET" => secret))
    allow(NewsmastMastodon::Camfed::Config).to receive(:provisioning_enabled?).and_return(true)
    account = double(id: 123, username: "cama_member", acct: "cama_member", unavailable?: false)
    user = double(account: account)
    provisioner = instance_double(NewsmastMastodon::Camfed::AccountProvisioner, find_or_create!: [ user, true ])
    allow_any_instance_of(NewsmastMastodon::Api::V1::Camfed::ProvisionsController).to receive(:provisioner).and_return(provisioner)

    post "/api/v1/camfed/provision", params: body, headers: signed_headers(body, timestamp)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include("account_id" => "123", "username" => "cama_member", "created" => true)
  end

  it "rejects a signature when the body has changed" do
    require_host!
    stub_const("ENV", ENV.to_hash.merge("COMMUNITY_HMAC_SECRET" => secret))
    signed_body = body

    post "/api/v1/camfed/provision", params: signed_body + " ", headers: signed_headers(signed_body, timestamp)

    expect(response).to have_http_status(:unauthorized)
    expect(response.parsed_body).to include("error" => "bad_signature")
  end

  it "rejects Lambda timestamps older than five minutes" do
    require_host!
    stub_const("ENV", ENV.to_hash.merge("COMMUNITY_HMAC_SECRET" => secret))
    stale_timestamp = (Time.now.to_i - 360).to_s

    post "/api/v1/camfed/provision", params: body, headers: signed_headers(body, stale_timestamp)

    expect(response).to have_http_status(:unauthorized)
    expect(response.parsed_body).to include("error" => "bad_signature")
  end

  it "rejects an invalid Cognito ID token" do
    require_host!
    allow(NewsmastMastodon::Camfed::Config).to receive(:session_enabled?).and_return(true)
    allow_any_instance_of(NewsmastMastodon::Camfed::CognitoTokenVerifier)
      .to receive(:verify!)
      .and_raise(NewsmastMastodon::Camfed::CognitoTokenVerifier::Invalid)

    post "/api/v1/camfed/session", headers: { "Authorization" => "Bearer invalid" }

    expect(response).to have_http_status(:unauthorized)
    expect(response.parsed_body).to include("error" => "invalid_token")
  end

  it "provisions separate accounts when distinct Cognito subjects share a verified Gmail address" do
    require_host!
    app = Fabricate(:application, scopes: "read write follow push", confidential: false)
    stub_const("ENV", ENV.to_hash.merge(
      "COGNITO_REGION" => "us-east-1",
      "COGNITO_USER_POOL_ID" => "test-pool",
      "COGNITO_APP_CLIENT_IDS" => "test-client",
      "CAMFED_OAUTH_APP_ID" => app.id.to_s,
      "CAMFED_PLACEHOLDER_EMAIL_DOMAIN" => "maildrop.example"
    ))
    existing_user = Fabricate(:user, email: "userabc@gmail.com", external: true)
    first_sub = SecureRandom.uuid
    second_sub = SecureRandom.uuid
    allow_any_instance_of(NewsmastMastodon::Camfed::CognitoTokenVerifier).to receive(:verify!).with("first-id-token").and_return(
      "sub" => first_sub, "preferred_username" => "cama_first", "email" => existing_user.email, "email_verified" => true
    )
    allow_any_instance_of(NewsmastMastodon::Camfed::CognitoTokenVerifier).to receive(:verify!).with("second-id-token").and_return(
      "sub" => second_sub, "preferred_username" => "cama_second", "email" => existing_user.email, "email_verified" => true
    )

    post "/api/v1/camfed/session", headers: { "Authorization" => "Bearer first-id-token" }
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include("account_created" => true)
    first_account_id = response.parsed_body.dig("account", "id")

    post "/api/v1/camfed/session", headers: { "Authorization" => "Bearer second-id-token" }
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include("account_created" => true)

    post "/api/v1/camfed/session", headers: { "Authorization" => "Bearer first-id-token" }
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include("account_created" => false)
    expect(response.parsed_body.dig("account", "id")).to eq(first_account_id)

    first_user = Identity.find_by!(provider: "openid_connect", uid: first_sub).user
    second_user = Identity.find_by!(provider: "openid_connect", uid: second_sub).user
    expect(first_user.email).to eq("userabc+n1@gmail.com")
    expect(second_user.email).to eq("userabc+n2@gmail.com")
    expect([ existing_user.id, first_user.id, second_user.id ].uniq.size).to eq(3)
    expect(existing_user.reload.email).to eq("userabc@gmail.com")
  end

  it "reports username availability" do
    require_host!
    allow(NewsmastMastodon::Camfed::Config).to receive(:session_enabled?).and_return(true)
    result = NewsmastMastodon::Camfed::UsernamePolicy::Result.new(available: false, reason: "taken")
    allow_any_instance_of(NewsmastMastodon::Camfed::UsernamePolicy).to receive(:check).and_return(result)

    get "/api/v1/camfed/usernames/cama_member/availability"

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include("available" => false, "reason" => "taken")
  end

  it "reports member after badge removal even if a legacy Pending role remains" do
    require_host!
    stub_const("ENV", ENV.to_hash.except("CAMFED_MEMBER_ROLE").merge("COMMUNITY_HMAC_SECRET" => secret))
    account = double(id: 123, fields: [])
    role = double(name: "Pending")
    user = double(account: account, role: role)
    provisioner = instance_double(NewsmastMastodon::Camfed::AccountProvisioner, set_role!: user)
    allow_any_instance_of(NewsmastMastodon::Api::V1::Camfed::MembersController).to receive(:provisioner).and_return(provisioner)
    raw_body = '{"role":"member"}'

    post "/api/v1/camfed/members/subject-123/role", params: raw_body, headers: signed_headers(raw_body, timestamp)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include("account_id" => "123", "role" => "member")
  end

  it "reports pending from the badge without a Mastodon user role" do
    require_host!
    stub_const("ENV", ENV.to_hash.merge("COMMUNITY_HMAC_SECRET" => secret))
    account = double(id: 123, fields: [ double(name: "Status", value: "Pending") ])
    user = double(account: account, role: nil)
    provisioner = instance_double(NewsmastMastodon::Camfed::AccountProvisioner, set_role!: user)
    allow_any_instance_of(NewsmastMastodon::Api::V1::Camfed::MembersController).to receive(:provisioner).and_return(provisioner)
    raw_body = '{"role":"pending"}'

    post "/api/v1/camfed/members/subject-123/role", params: raw_body, headers: signed_headers(raw_body, timestamp)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include("account_id" => "123", "role" => "pending")
  end

  it "suspends a member through the signed endpoint" do
    require_host!
    stub_const("ENV", ENV.to_hash.merge("COMMUNITY_HMAC_SECRET" => secret))
    user = double(account: double(id: 123))
    provisioner = instance_double(NewsmastMastodon::Camfed::AccountProvisioner, suspend!: [ user, 2 ])
    allow_any_instance_of(NewsmastMastodon::Api::V1::Camfed::MembersController).to receive(:provisioner).and_return(provisioner)
    raw_body = "{}"

    post "/api/v1/camfed/members/subject-123/suspend", params: raw_body, headers: signed_headers(raw_body, timestamp)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include("account_id" => "123", "status" => "suspended", "tokens_revoked" => 2)
  end

  it "queues member deletion through the signed endpoint" do
    require_host!
    stub_const("ENV", ENV.to_hash.merge("COMMUNITY_HMAC_SECRET" => secret))
    user = double(account: double(id: 123))
    provisioner = instance_double(NewsmastMastodon::Camfed::AccountProvisioner, delete!: user)
    allow_any_instance_of(NewsmastMastodon::Api::V1::Camfed::MembersController).to receive(:provisioner).and_return(provisioner)
    raw_body = "{}"

    delete "/api/v1/camfed/members/subject-123", params: raw_body, headers: signed_headers(raw_body, timestamp)

    expect(response).to have_http_status(:accepted)
    expect(response.parsed_body).to include("account_id" => "123", "status" => "deleting")
  end
end
