# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Account suspensions", type: :request do
  # Mastodon's default `registrations_mode: 'none'` creates users unapproved,
  # and an app owned by an unapproved user is refused before any permission
  # check. Approve the owners explicitly, like the other request specs do.
  let(:moderator) { Fabricate(:moderator_user).tap { |user| user.update_column(:approved, true) } }
  let(:application) { Fabricate(:application, owner: moderator) }
  let(:credentials) { { client_id: application.uid, client_secret: application.secret } }
  let(:target) { Fabricate(:user).account }

  describe "POST /api/v1/patchwork/accounts/:id/suspend" do
    it "suspends the account like the admin dashboard" do
      require_host!

      post "/api/v1/patchwork/accounts/#{target.id}/suspend", params: credentials.merge(text: "Spam")

      expect(response).to have_http_status(:ok), response.body
      expect(response.parsed_body.dig("data", "suspended")).to be(true)
      expect(target.reload).to be_suspended_locally
      expect(target.strikes.last).to have_attributes(action: "suspend", text: "Spam", account_id: moderator.account_id)
      expect(Admin::ActionLog.where(account: moderator.account, action: "suspend", target: target)).to exist
    end

    it "returns 422 when the account is already suspended" do
      require_host!
      target.suspend!

      post "/api/v1/patchwork/accounts/#{target.id}/suspend", params: credentials

      expect(response).to have_http_status(:unprocessable_entity), response.body
    end

    it "returns 400 without credentials" do
      require_host!

      post "/api/v1/patchwork/accounts/#{target.id}/suspend"

      expect(response).to have_http_status(:bad_request), response.body
    end

    it "returns 401 with a wrong secret" do
      require_host!

      post "/api/v1/patchwork/accounts/#{target.id}/suspend", params: credentials.merge(client_secret: "wrong")

      expect(response).to have_http_status(:unauthorized), response.body
      expect(target.reload).not_to be_suspended
    end

    it "returns 403 for an app without an owner" do
      require_host!
      ownerless = Fabricate(:application, owner: nil)

      post "/api/v1/patchwork/accounts/#{target.id}/suspend", params: { client_id: ownerless.uid, client_secret: ownerless.secret }

      expect(response).to have_http_status(:forbidden), response.body
      expect(target.reload).not_to be_suspended
    end

    it "returns 403 when the app owner cannot suspend accounts" do
      require_host!
      regular_user = Fabricate(:user).tap { |user| user.update_column(:approved, true) }
      regular_app = Fabricate(:application, owner: regular_user)

      post "/api/v1/patchwork/accounts/#{target.id}/suspend", params: { client_id: regular_app.uid, client_secret: regular_app.secret }

      expect(response).to have_http_status(:forbidden), response.body
      expect(response.body).not_to include(I18n.t("api.client_credentials.errors.owner_not_permitted"))
      expect(target.reload).not_to be_suspended
    end

    it "returns 404 for an unknown account" do
      require_host!

      post "/api/v1/patchwork/accounts/0/suspend", params: credentials

      expect(response).to have_http_status(:not_found), response.body
    end
  end

  describe "POST /api/v1/patchwork/accounts/:id/unsuspend" do
    it "unsuspends a locally suspended account" do
      require_host!
      target.suspend!(origin: :local)

      post "/api/v1/patchwork/accounts/#{target.id}/unsuspend", params: credentials

      expect(response).to have_http_status(:ok), response.body
      expect(target.reload).not_to be_suspended
      expect(Admin::ActionLog.where(account: moderator.account, action: "unsuspend", target: target)).to exist
    end

    it "returns 422 when the account is not suspended" do
      require_host!

      post "/api/v1/patchwork/accounts/#{target.id}/unsuspend", params: credentials

      expect(response).to have_http_status(:unprocessable_entity), response.body
    end
  end
end
