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

  it "accepts a bearer token with additional whitespace and rejects a whitespace-only token" do
    require_host!
    allow(NewsmastMastodon::Camfed::Config).to receive(:session_enabled?).and_return(true)
    verifier = instance_double(NewsmastMastodon::Camfed::CognitoTokenVerifier)
    allow(NewsmastMastodon::Camfed::CognitoTokenVerifier).to receive(:new).and_return(verifier)
    allow(verifier).to receive(:verify!).and_raise(NewsmastMastodon::Camfed::CognitoTokenVerifier::Invalid)

    post "/api/v1/camfed/session", headers: { "Authorization" => "bEaReR \t token  " }
    expect(verifier).to have_received(:verify!).with("token")
    expect(response).to have_http_status(:unauthorized)

    post "/api/v1/camfed/session", headers: { "Authorization" => "Bearer " + (" " * 10_000) }
    expect(verifier).to have_received(:verify!).with(nil)
    expect(response).to have_http_status(:unauthorized)
  end

  it "provisions separate accounts when distinct Cognito subjects share a verified Gmail address" do
    require_host!
    app = Fabricate(:application, scopes: "read write follow push", confidential: false)
    stub_const("ENV", ENV.to_hash.merge(
      "COGNITO_REGION" => "us-east-1",
      "COGNITO_USER_POOL_ID" => "test-pool",
      "COGNITO_APP_CLIENT_IDS" => "test-client",
      "CAMFED_OAUTH_APP_ID" => app.id.to_s,
      "CAMFED_PLACEHOLDER_EMAIL_DOMAIN" => "maildrop.example",
      "CAMFED_PENDING_ROLE" => Fabricate(:user_role, name: "CAMA Pending #{SecureRandom.hex(4)}", position: 1).name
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
    expect(response.parsed_body.dig("account", "role")).to eq("pending")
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

  it "provisions +n aliases through the signed provision endpoint when the email is already used" do
    require_host!
    app = Fabricate(:application, scopes: "read write follow push", confidential: false)
    stub_const("ENV", ENV.to_hash.merge(
      "COMMUNITY_HMAC_SECRET" => secret,
      "COGNITO_REGION" => "us-east-1",
      "COGNITO_USER_POOL_ID" => "test-pool",
      "COGNITO_APP_CLIENT_IDS" => "test-client",
      "CAMFED_OAUTH_APP_ID" => app.id.to_s,
      "CAMFED_PLACEHOLDER_EMAIL_DOMAIN" => "maildrop.example",
      "CAMFED_PENDING_ROLE" => Fabricate(:user_role, name: "CAMA Pending #{SecureRandom.hex(4)}", position: 1).name
    ))
    Fabricate(:user, email: "userabc@gmail.com")
    Fabricate(:user, email: "member@example.org")

    emails = %w[userabc@gmail.com userabc@gmail.com member@example.org].each_with_index.map do |email, index|
      raw_body = { sub: SecureRandom.uuid, username: "cama_provision_#{index}_#{SecureRandom.hex(3)}", email: email }.to_json
      post "/api/v1/camfed/provision", params: raw_body, headers: signed_headers(raw_body, timestamp)
      expect(response).to have_http_status(:ok), response.body
      expect(response.parsed_body).to include("created" => true)
      Account.find(response.parsed_body["account_id"]).user.email
    end

    expect(emails).to eq(%w[userabc+n1@gmail.com userabc+n2@gmail.com member+n1@example.org])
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

  describe "POST /api/v1/camfed/members/:sub/role" do
    let(:sub) { SecureRandom.uuid }
    let(:path) { "/api/v1/camfed/members/#{sub}/role" }
    let(:pending_role) { Fabricate(:user_role, name: "CAMA Pending #{SecureRandom.hex(4)}", position: 1) }
    let(:user) { Fabricate(:user, role: pending_role) }
    let(:fields) { [ { "name" => "Website", "value" => "https://example.com" }, { "name" => "Status", "value" => "Active" } ] }

    before do
      require_host!
      stub_const("ENV", ENV.to_hash.merge(
        "COMMUNITY_HMAC_SECRET" => secret, "CAMFED_PENDING_ROLE" => pending_role.name, "COGNITO_IDENTITY_PROVIDER" => "openid_connect"
      ))
      Identity.create!(provider: "openid_connect", uid: sub, user: user)
      user.account.update!(fields_attributes: fields.map(&:symbolize_keys))
    end

    it "removes the Pending role and leaves profile fields untouched" do
      raw_body = '{"role":"member"}'

      post path, params: raw_body, headers: signed_headers(raw_body, timestamp)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq("message" => "The Pending role has been removed", "data" => { "role" => nil })
      expect(user.reload.role_id).to be_nil
      expect(user.account.reload.fields.map { |field| field.to_h.stringify_keys.slice("name", "value") }).to eq(fields)
    end

    it "accepts an empty body and is idempotent" do
      post path, headers: signed_headers("", timestamp)
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["message"]).to eq("The Pending role has been removed")

      post path, headers: signed_headers("", timestamp)
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["message"]).to eq("This user does not have the Pending role")
    end

    it "keeps a different role" do
      other_role = Fabricate(:user_role)
      user.update!(role: other_role)

      post path, headers: signed_headers("", timestamp)

      expect(response.parsed_body).to eq("message" => "This user does not have the Pending role", "data" => { "role" => other_role.name })
      expect(user.reload.role_id).to eq(other_role.id)
    end

    it "also removes a legacy Status: Pending field" do
      user.update!(role: nil)
      user.account.update!(fields_attributes: fields.map(&:symbolize_keys) + [ { name: "Status", value: "Pending" } ])

      post path, headers: signed_headers("", timestamp)

      expect(response.parsed_body["message"]).to eq("The Pending role has been removed")
      expect(user.account.reload.fields.map { |field| field.to_h.stringify_keys.slice("name", "value") }).to eq(fields)
    end

    it "rejects requests to set a role" do
      raw_body = '{"role":"pending"}'

      post path, params: raw_body, headers: signed_headers(raw_body, timestamp)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body).to include("error" => "invalid_request")
      expect(user.reload.role_id).to eq(pending_role.id)
    end
  end

  describe "member moderation with OAuth client credentials" do
    let(:sub) { SecureRandom.uuid }
    let(:member_path) { "/api/v1/camfed/members/#{sub}" }
    let(:member) { Fabricate(:user) }
    let(:moderator) do
      role = Fabricate(:user_role, position: 10, permissions: UserRole::FLAGS.fetch(:manage_reports))
      Fabricate(:user, role: role).tap(&:approve!)
    end
    let(:application) { Fabricate(:application, owner: moderator) }
    let(:credentials) { { client_id: application.uid, client_secret: application.secret } }

    before do
      require_host!
      stub_const("ENV", ENV.to_hash.except("COMMUNITY_HMAC_SECRET").merge("COGNITO_IDENTITY_PROVIDER" => "openid_connect"))
      Identity.create!(provider: "openid_connect", uid: sub, user: member)
    end

    it "suspends the member like the Patchwork suspension endpoint" do
      token = Fabricate(:accessible_access_token, resource_owner_id: member.id)

      post "#{member_path}/suspend", params: credentials.merge(text: "Spam")

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include("message" => "Account suspended")
      expect(response.parsed_body["data"]).to include("id" => member.account_id.to_s, "suspended" => true)
      expect(member.account.reload).to be_suspended_locally
      expect(member.account.strikes.last).to have_attributes(action: "suspend", text: "Spam", account_id: moderator.account_id)
      expect(Admin::ActionLog.where(account: moderator.account, action: "suspend", target: member.account)).to exist
      expect(token.reload.revoked_at).to be_present
    end

    it "returns 422 when the member is already suspended" do
      member.account.suspend!(origin: :local)

      post "#{member_path}/suspend", params: credentials

      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "returns 403 when the app owner cannot suspend accounts" do
      regular_app = Fabricate(:application, owner: Fabricate(:user))
      token = Fabricate(:accessible_access_token, resource_owner_id: member.id)

      post "#{member_path}/suspend", params: { client_id: regular_app.uid, client_secret: regular_app.secret }

      expect(response).to have_http_status(:forbidden)
      expect(member.account.reload).not_to be_suspended
      expect(token.reload.revoked_at).to be_nil
    end

    it "returns 401 with a wrong client secret" do
      post "#{member_path}/suspend", params: credentials.merge(client_secret: "wrong")

      expect(response).to have_http_status(:unauthorized)
      expect(member.account.reload).not_to be_suspended
    end

    it "returns 404 for an unlinked Cognito subject" do
      post "/api/v1/camfed/members/#{SecureRandom.uuid}/suspend", params: credentials

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to include("error" => "not_found")
    end

    it "does not suspend or queue deletion without Delete user data permission" do
      delete member_path, params: credentials

      expect(response).to have_http_status(:forbidden)
      expect(member.account.reload).not_to be_suspended
      expect(AccountDeletionWorker).not_to have_enqueued_sidekiq_job(member.account_id, { "reserve_username" => false })
    end

    it "suspends the member and queues deletion with Delete user data permission" do
      moderator.role.update!(permissions: moderator.role.permissions | UserRole::FLAGS.fetch(:delete_user_data))

      delete member_path, params: credentials

      expect(response).to have_http_status(:accepted)
      expect(response.parsed_body).to include("account_id" => member.account_id.to_s, "status" => "deleting")
      expect(member.account.reload).to be_suspended_locally
      expect(AccountDeletionWorker).to have_enqueued_sidekiq_job(member.account_id, { "reserve_username" => false })
    end
  end
end
