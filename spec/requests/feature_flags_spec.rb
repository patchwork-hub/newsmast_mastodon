# frozen_string_literal: true

require "rails_helper"

# What each setting does when it is on, off or unusable, and what happens to
# accounts and posts that are already there when it is changed.
RSpec.describe "Feature flags", type: :request do
  let(:user) { Fabricate(:user).tap { |user| user.update_column(:approved, true) } }
  let(:client_app) { Fabricate(:application, scopes: "read write") }
  let(:headers) { bearer(user) }

  before { require_host! }

  def bearer(user)
    token = Fabricate(:accessible_access_token, resource_owner_id: user&.id, application: client_app, scopes: "read write")
    { "Authorization" => "Bearer #{token.token}" }
  end

  def env(values)
    stub_const("ENV", ENV.to_hash.merge(values).compact)
  end

  def server_setting(name, value)
    NewsmastMastodon::ServerSetting.where(name: name).first_or_initialize.update!(value: value)
  end

  def sign_up(email:, **params)
    Rack::Attack.reset!
    Setting.registrations_mode = "open"
    post "/api/v1/accounts", headers: bearer(nil),
      params: { username: "new_#{SecureRandom.hex(4)}", email: email, password: "a long password", agreement: "true", **params }
    User.find_by(email: email)
  end

  describe "brand account ownership" do
    let(:owner) { { first_name: "Jane", last_name: "Doe", authenticated_owner: "true" } }

    it "changes the profile but not the owner while it is off" do
      env("BRAND_ACCOUNT_OWNERSHIP_ENABLED" => "false")
      patch "/api/v1/accounts/update_credentials", params: { display_name: "Adidas", **owner }, headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include("display_name" => "Adidas")
      expect(response.parsed_body).not_to have_key("owner")
      expect(NewsmastMastodon::AccountOwner.where(account: user.account)).to be_empty
    end

    it "hides the owner of an existing account while it is off, and shows the same one when it is on again" do
      NewsmastMastodon::AccountOwner.create!(account: user.account, first_name: "Jane", last_name: "Doe", authenticated_owner: true)

      env("BRAND_ACCOUNT_OWNERSHIP_ENABLED" => "false")
      patch "/api/v1/accounts/update_credentials", params: { first_name: "Someone", last_name: "Else" }, headers: headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).not_to have_key("owner")

      env("BRAND_ACCOUNT_OWNERSHIP_ENABLED" => "true")
      get "/api/v1/accounts/verify_credentials", headers: headers
      expect(response.parsed_body["owner"]).to eq("first_name" => "Jane", "last_name" => "Doe", "authenticated" => true)
    end

    it "is off without a value, and for an empty one, 0 and off" do
      [ nil, "", "0", "off" ].each do |value|
        env("BRAND_ACCOUNT_OWNERSHIP_ENABLED" => value)
        patch "/api/v1/accounts/update_credentials", params: owner, headers: headers

        expect(response).to have_http_status(:ok)
        expect(NewsmastMastodon::AccountOwner.where(account: user.account)).to be_empty, "is on for #{value.inspect}"
      end
    end
  end

  describe "local-only posts" do
    def offered
      get "/api/v1/local_only_posts/getLocalOnlySetting", headers: headers
      expect(response).to have_http_status(:ok)
      response.parsed_body["local_only"]
    end

    it "tells apps whether the server allows them, and only people who are signed in" do
      NewsmastMastodon::ServerSetting.where(name: "Local only posts").destroy_all
      expect(offered).to be(false)
      server_setting("Local only posts", false)
      expect(offered).to be(false)
      server_setting("Local only posts", true)
      expect(offered).to be(true)

      get "/api/v1/local_only_posts/getLocalOnlySetting"
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body).not_to have_key("local_only")
    end

    it "keeps the posts that are already there private after it is turned off" do
      server_setting("Local only posts", true)
      post "/api/v1/statuses", params: { status: "For this server", local_only: true }, headers: headers
      expect(response).to have_http_status(:ok)
      id = response.parsed_body["id"]

      server_setting("Local only posts", false)
      get "/api/v1/statuses/#{id}"
      expect(response).to have_http_status(:not_found)
      get "/api/v1/statuses/#{id}", headers: bearer(Fabricate(:user))
      expect(response).to have_http_status(:ok)
    end

    it "never sends a post to other servers that an app asked to keep local while it is off" do
      server_setting("Local only posts", false)
      allow(ActivityPub::DistributionWorker).to receive(:perform_async)

      post "/api/v1/statuses", params: { status: "For this server", local_only: true }, headers: headers
      expect(response).to have_http_status(:ok)
      expect(Status.find(response.parsed_body["id"])).to be_local_only
      expect(ActivityPub::DistributionWorker).not_to have_received(:perform_async)

      post "/api/v1/statuses", params: { status: "For everyone" }, headers: headers
      expect(ActivityPub::DistributionWorker).to have_received(:perform_async).with(response.parsed_body["id"].to_i).once
    end
  end

  describe "registration" do
    it "signs up only addresses of the allowed domains, in any case" do
      env("ALLOWED_SIGNUP_EMAIL_DOMAIN" => " Example.org , example.net")

      expect(sign_up(email: "ann@example.com")).to be_nil
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["details"].keys).to include("email")
      expect(sign_up(email: "ann@example.org.example.com")).to be_nil
      expect(sign_up(email: "ann@sub.example.org")).to be_nil

      expect(sign_up(email: "ann@example.org")).to be_present
      expect(sign_up(email: "bob@example.net")).to be_present
    end

    it "signs up any address without allowed domains" do
      [ nil, "", " " ].each_with_index do |value, index|
        env("ALLOWED_SIGNUP_EMAIL_DOMAIN" => value)
        expect(sign_up(email: "ann#{index}@example.com")).to be_present, "refused for #{value.inspect}"
      end
    end

    it "leaves existing users with another address alone when the domains are limited" do
      user
      env("ALLOWED_SIGNUP_EMAIL_DOMAIN" => "example.org")
      patch "/api/v1/accounts/update_credentials", params: { display_name: "Ann", source: { privacy: "unlisted" } }, headers: headers

      expect(response).to have_http_status(:ok)
      expect(user.account.reload.display_name).to eq("Ann")
      expect(User.find(user.id).setting_default_privacy).to eq("unlisted")
    end

    it "marks only new accounts as pending, and only while that is on" do
      env("ACCOUNT_SIGNUP_PENDING_STATUS_FIELD_ENABLED" => "true")
      expect(sign_up(email: "ann@example.com").account.fields.map { |field| [ field.name, field.value ] }).to eq([ %w[Status Pending] ])
      expect(user.account.reload.fields).to be_empty

      [ nil, "", "false" ].each_with_index do |value, index|
        env("ACCOUNT_SIGNUP_PENDING_STATUS_FIELD_ENABLED" => value)
        expect(sign_up(email: "bob#{index}@example.com").account.fields).to be_empty
      end
    end

    # Every pair of values of the three settings that change a sign-up.
    [ [ false, false, false ], [ false, true, true ], [ true, false, true ], [ true, true, false ] ].each do |owner, pending, role|
      on = { "an owner" => owner, "the pending status" => pending, "a CiviCRM role" => role }.select { |_, value| value }.keys

      it "signs up with #{on.to_sentence.presence || 'none of the settings on'}" do
        env("BRAND_ACCOUNT_OWNERSHIP_ENABLED" => owner.to_s, "ACCOUNT_SIGNUP_PENDING_STATUS_FIELD_ENABLED" => pending.to_s,
          "CSID_ROLE_ASSIGNMENT_ENABLED" => role.to_s)
        allow(NewsmastMastodon::CivicrmRoleAssignmentWorker).to receive(:perform_async)
        created = sign_up(email: "ann@example.com", first_name: "Jane", last_name: "Doe", authenticated_owner: "true", brand_name: "Adidas")

        expect(response).to have_http_status(:ok)
        expect(created.account.patchwork_account_owner.present?).to be(owner)
        expect(created.account.display_name).to eq(owner ? "Adidas" : "")
        expect(created.account.fields.map(&:value)).to eq(pending ? [ "Pending" ] : [])
        expect(NewsmastMastodon::CivicrmRoleAssignmentWorker).to have_received(:perform_async).with(created.id).exactly(role ? 1 : 0).times
      end
    end
  end

  describe "content and spam filters" do
    let(:author) { Fabricate(:user).account }

    # The database is rolled back after each example, but Redis isn't.
    def forget_filters
      RedisConnection.with do |redis|
        redis.del("content_filters", "spam_filters", "channel:content_filters", "channel:spam_filters",
          "excluded_status_ids", "content_filters_banned_status_ids", "spam_filters_banned_status_ids")
      end
    end

    after { forget_filters if HOST_ENVIRONMENT_LOADED }

    before do
      forget_filters
      Setting.local_live_feed_access = "public"
      keyword("content_filters", "casino")
      keyword("spam_filters", "lottery")
    end

    def keyword(list, word, **values)
      entry = { keyword: word, filter_type: "both", is_active: true, **values }.to_json
      RedisConnection.with { |redis| redis.hset(list, word, entry) }
    end

    def publish(text)
      Sidekiq::Testing.inline! { PostStatusService.new.call(author, text: text) }
    end

    def shown
      get "/api/v1/timelines/public", params: { local: true }, headers: headers
      expect(response).to have_http_status(:ok)
      response.parsed_body.map { |status| Nokogiri::HTML5.fragment(status["content"]).text }
    end

    {
      [ true, true ] => [],
      [ true, false ] => [ "lottery" ],
      [ false, true ] => [ "casino" ],
      [ false, false ] => %w[casino lottery]
    }.each do |(content, spam), visible|
      it "shows #{visible.presence&.to_sentence || 'neither'} with content filters #{content ? 'on' : 'off'} and spam filters #{spam ? 'on' : 'off'}" do
        server_setting("Content filters", content)
        server_setting("Spam filters", spam)
        [ "casino", "lottery", "Good evening" ].each { |text| publish(text) }

        expect(shown).to match_array(visible + [ "Good evening" ])
      end
    end

    it "filters with one of the two settings when the server doesn't have the other" do
      NewsmastMastodon::ServerSetting.where(name: "Spam filters").destroy_all
      server_setting("Content filters", true)
      [ "casino", "Good evening" ].each { |text| publish(text) }
      expect(shown).to eq([ "Good evening" ])

      NewsmastMastodon::ServerSetting.where(name: "Content filters").destroy_all
      server_setting("Spam filters", true)
      publish("lottery")
      expect(shown).to contain_exactly("Good evening", "casino")
    end

    it "shows existing posts again after it is turned off, and leaves older ones alone when it is turned on" do
      server_setting("Spam filters", false)
      server_setting("Content filters", false)
      publish("casino before")
      server_setting("Content filters", true)
      publish("casino after")
      expect(shown).to eq([ "casino before" ])

      server_setting("Content filters", false)
      expect(shown).to contain_exactly("casino before", "casino after")
    end

    it "ignores a keyword that is turned off" do
      server_setting("Spam filters", false)
      server_setting("Content filters", true)
      keyword("content_filters", "casino", is_active: false)
      publish("casino")

      expect(shown).to eq([ "casino" ])
    end
  end

  describe "Cognito" do
    let(:settings) do
      { "COGNITO_REGION" => "us-east-1", "COGNITO_USER_POOL_ID" => "test-pool", "COGNITO_APP_CLIENT_IDS" => "test-client",
        "CAMFED_OAUTH_APP_ID" => client_app.id.to_s, "CAMFED_PLACEHOLDER_EMAIL_DOMAIN" => "maildrop.example" }
    end
    let(:logout) do
      { "OIDC_ENABLED" => "true", "OIDC_CLIENT_ID" => "web client", "COGNITO_DOMAIN" => "login.example.org",
        "COGNITO_LOGOUT_URI" => "https://social.example.org/auth/sign_in?from=cognito" }
    end

    def sign_in
      Rails.cache.clear # Ten requests a minute are allowed.
      post "/api/v1/camfed/session", headers: { "Authorization" => "Bearer an-id-token" }
      [ response.status, response.parsed_body["error"] ]
    end

    it "signs nobody in unless every setting is there" do
      verifier = instance_double(NewsmastMastodon::Camfed::CognitoTokenVerifier)
      allow(NewsmastMastodon::Camfed::CognitoTokenVerifier).to receive(:new).and_return(verifier)
      allow(verifier).to receive(:verify!).and_raise(NewsmastMastodon::Camfed::CognitoTokenVerifier::Invalid)

      env(settings)
      expect(sign_in).to eq([ 401, "invalid_token" ])
      settings.each_key do |name|
        [ nil, " " ].each do |value|
          env(settings.merge(name => value))
          expect(sign_in).to eq([ 404, "not_configured" ]), "accepted #{name}=#{value.inspect}"
        end
      end
      expect(verifier).to have_received(:verify!).once
    end

    it "creates no account through the signed address while the secret is missing" do
      env(settings.merge("COMMUNITY_HMAC_SECRET" => nil))
      body = { sub: SecureRandom.uuid, username: "cama_member" }.to_json
      time = Time.now.to_i.to_s
      post "/api/v1/camfed/provision", params: body, headers: { "CONTENT_TYPE" => "application/json", "X-CAMA-Timestamp" => time,
        "X-CAMA-Signature" => OpenSSL::HMAC.hexdigest("SHA256", "", "#{time}.#{body}") }

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to include("error" => "not_configured")
      expect(Account.find_local("cama_member")).to be_nil
    end

    it "keeps an existing member signed in after it is turned off" do
      member = Fabricate(:user, external: true)
      member_headers = bearer(member)
      env(settings.transform_values { nil })

      get "/api/v1/accounts/verify_credentials", headers: member_headers
      expect(response).to have_http_status(:ok)
    end

    it "sends the browser to Cognito to sign out, and back to the configured address" do
      env(logout)
      get "/auth/cognito/logout"

      expect(response).to have_http_status(:redirect)
      expect(response.location).to eq("https://login.example.org/logout?client_id=web+client&logout_uri=https%3A%2F%2Fsocial.example.org%2Fauth%2Fsign_in%3Ffrom%3Dcognito")
    end

    it "sends the browser nowhere while signing out of Cognito is off or an address is unusable" do
      [
        *logout.keys.map { |name| { name => nil } },
        { "OIDC_ENABLED" => "false" },
        { "COGNITO_DOMAIN" => "http://login.example.org" },
        { "COGNITO_DOMAIN" => "https://user@login.example.org" },
        { "COGNITO_DOMAIN" => "not a host" },
        { "COGNITO_LOGOUT_URI" => "http://social.example.org" },
        { "COGNITO_LOGOUT_URI" => "/auth/sign_in" }
      ].each do |change|
        env(logout.merge(change))
        get "/auth/cognito/logout"

        expect(response).to have_http_status(:not_found), "redirected with #{change}"
      end
    end
  end
end
