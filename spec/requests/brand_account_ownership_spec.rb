# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Brand account ownership", type: :request do
  let(:user) { u = Fabricate(:user); u.update_column(:approved, true); u }
  let(:client_app) { Fabricate(:application, scopes: "read write") }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, application: client_app, scopes: "read write") }
  let(:headers) { { "Authorization" => "Bearer #{token.token}" } }
  let(:enabled) { "true" }

  around do |example|
    original_cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    example.run
  ensure
    Rails.cache = original_cache
  end

  before do
    allow(ENV).to receive(:fetch).and_call_original
    allow(ENV).to receive(:fetch).with("BRAND_ACCOUNT_OWNERSHIP_ENABLED", "false").and_return(enabled)
  end

  describe "POST /api/v1/accounts" do
    let(:app_token) { Fabricate(:accessible_access_token, resource_owner_id: nil, application: client_app, scopes: "read write") }
    let(:signup_params) do
      { username: "adidas", email: "brand@example.com", password: "12345678", agreement: "true", locale: "en",
        first_name: "Jane", last_name: "Doe", authenticated_owner: "true", brand_name: "Adidas" }
    end

    before do
      require_host!
      # Mastodon allows 5 signups per IP in 30 minutes. The count is kept in the
      # original Rails.cache, which isn't cleared while it is swapped out above.
      Rack::Attack.reset!
      Setting.registrations_mode = "open"
    end

    it "creates the brand account with its authenticated owner" do
      post "/api/v1/accounts", params: signup_params, headers: { "Authorization" => "Bearer #{app_token.token}" }

      expect(response).to have_http_status(:ok)
      account = Account.find_local("adidas")
      expect(account.display_name).to eq("Adidas")
      owner = account.patchwork_account_owner
      expect(owner).to have_attributes(first_name: "Jane", last_name: "Doe", authenticated_owner: true)
      expect(owner.authenticated_at).to be_present
    end

    it "rejects an authenticated owner without names and creates nothing" do
      post "/api/v1/accounts", params: signup_params.merge(first_name: "", last_name: ""),
                               headers: { "Authorization" => "Bearer #{app_token.token}" }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["details"].keys).to include("first_name", "last_name")
      expect(Account.find_local("adidas")).to be_nil
    end

    it "rejects an invalid brand name without creating the account" do
      post "/api/v1/accounts", params: signup_params.merge(brand_name: "a" * (Account::DISPLAY_NAME_LENGTH_LIMIT + 1)),
                               headers: { "Authorization" => "Bearer #{app_token.token}" }

      expect(response).to have_http_status(:unprocessable_content)
      expect(Account.find_local("adidas")).to be_nil
    end

    it "ignores the brand name when the owner is not authenticated" do
      post "/api/v1/accounts", params: signup_params.merge(authenticated_owner: "false"),
                               headers: { "Authorization" => "Bearer #{app_token.token}" }

      expect(response).to have_http_status(:ok)
      expect(Account.find_local("adidas").display_name).to be_blank
    end

    it "preserves the default display name when no brand name is provided" do
      post "/api/v1/accounts", params: signup_params.except(:brand_name),
                               headers: { "Authorization" => "Bearer #{app_token.token}" }

      expect(response).to have_http_status(:ok)
      expect(Account.find_local("adidas").display_name).to be_blank
    end

    context "when the feature is disabled" do
      let(:enabled) { "false" }

      it "signs up without recording an owner" do
        post "/api/v1/accounts", params: signup_params, headers: { "Authorization" => "Bearer #{app_token.token}" }

        expect(response).to have_http_status(:ok)
        account = Account.find_local("adidas")
        expect(account.patchwork_account_owner).to be_nil
        expect(account.display_name).to be_blank
      end
    end
  end

  describe "PATCH /api/v1/accounts/update_credentials" do
    it "sets the owner and returns it with the account" do
      require_host!

      patch "/api/v1/accounts/update_credentials",
            params: { display_name: "Adidas", first_name: "Jane", last_name: "Doe", authenticated_owner: "true" }, headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["display_name"]).to eq("Adidas")
      expect(response.parsed_body["owner"]).to eq("first_name" => "Jane", "last_name" => "Doe", "authenticated" => true)
    end

    it "rolls back the profile change when the owner is invalid" do
      require_host!

      patch "/api/v1/accounts/update_credentials",
            params: { display_name: "Adidas", authenticated_owner: "true" }, headers: headers

      expect(response).to have_http_status(:unprocessable_content)
      expect(user.account.reload.display_name).not_to eq("Adidas")
      expect(user.account.patchwork_account_owner).to be_nil
    end

    it "rolls back the owner when the profile is invalid" do
      require_host!

      patch "/api/v1/accounts/update_credentials",
            params: { display_name: "a" * (Account::DISPLAY_NAME_LENGTH_LIMIT + 1), first_name: "Jane", last_name: "Doe", authenticated_owner: "true" }, headers: headers

      expect(response).to have_http_status(:unprocessable_content)
      expect(NewsmastMastodon::AccountOwner.find_by(account_id: user.account.id)).to be_nil
    end

    it "leaves the owner untouched when owner params are not sent" do
      require_host!
      NewsmastMastodon::AccountOwner.create!(account: user.account, first_name: "Jane", last_name: "Doe", authenticated_owner: true)

      patch "/api/v1/accounts/update_credentials", params: { display_name: "Adidas" }, headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["owner"]).to include("first_name" => "Jane")
    end
  end

  describe "account JSON" do
    let(:brand) do
      owner_user = Fabricate(:user, account_attributes: { username: "lestaderennais" })
      owner_user.update_column(:approved, true)
      owner_user.account
    end

    before do
      require_host!
      NewsmastMastodon::AccountOwner.create!(account: brand, first_name: "Jane", last_name: "Doe", authenticated_owner: true)
    end

    it "includes the owner in GET /api/v1/accounts/:id" do
      get "/api/v1/accounts/#{brand.id}", headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["owner"]).to eq("first_name" => "Jane", "last_name" => "Doe", "authenticated" => true)
    end

    # The owner is cached for a day.
    it "includes the new owner right after a change" do
      owner = -> { get("/api/v1/accounts/#{brand.id}", headers: headers) && response.parsed_body["owner"] }
      expect(owner.call).to include("first_name" => "Jane")

      brand.patchwork_account_owner.update!(first_name: "John")
      expect(owner.call).to include("first_name" => "John")

      brand.patchwork_account_owner.destroy!
      expect(owner.call).to be_nil
    end

    it "includes the owner in GET /api/v1/accounts/verify_credentials" do
      NewsmastMastodon::AccountOwner.create!(account: user.account, first_name: "John", last_name: "Roe")

      get "/api/v1/accounts/verify_credentials", headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["owner"]).to eq("first_name" => "John", "last_name" => "Roe", "authenticated" => false)
    end

    it "includes the owner in accounts embedded in statuses" do
      status = Fabricate(:status, account: brand, text: "Hello")

      get "/api/v1/statuses/#{status.id}", headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig("account", "owner", "first_name")).to eq("Jane")
    end

    it "includes the owner in muted accounts" do
      user.account.mute!(brand)

      get "/api/v1/mutes", headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.first["owner"]).to include("first_name" => "Jane")
    end

    it "omits the owner for accounts without one" do
      get "/api/v1/accounts/#{user.account.id}", headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).not_to have_key("owner")
    end

    it "omits the owner for remote accounts" do
      remote = Fabricate(:account, username: "remote", domain: "remote.example")
      NewsmastMastodon::AccountOwner.create!(account: remote, first_name: "Jane", last_name: "Doe")

      get "/api/v1/accounts/#{remote.id}", headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).not_to have_key("owner")
    end

    it "omits the owner for suspended accounts" do
      brand.suspend!

      get "/api/v1/accounts/#{brand.id}", headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).not_to have_key("owner")
    end

    context "when the feature is disabled" do
      let(:enabled) { "false" }

      it "omits the owner" do
        get "/api/v1/accounts/#{brand.id}", headers: headers

        expect(response.parsed_body).not_to have_key("owner")
      end
    end
  end
end
