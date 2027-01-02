# frozen_string_literal: true

require "rails_helper"

RSpec.describe "AccountDeletion", type: :request do
  let(:user) { u = Fabricate(:user); u.update_column(:approved, true); u }
  let(:client_app) { Fabricate(:application, scopes: token_scopes) }
  let(:token_scopes) { "read write follow push profile admin:read admin:write read:statuses write:statuses write:conversations" }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, application: client_app, scopes: token_scopes) }
  let(:headers) { { "Authorization" => "Bearer #{token.token}" } }

  describe "POST /api/v1/delete_account" do
    before { require_host! }

    it "suspends the caller and queues deletion with the correct password" do
      post "/api/v1/delete_account", headers: headers, params: { password: "123456789" }

      expect(response).to have_http_status(:ok)
      expect(user.account.reload).to be_suspended
      expect(AccountDeletionWorker).to have_enqueued_sidekiq_job(user.account_id, { "reserve_username" => true })
    end

    it "leaves the account active with an incorrect password" do
      post "/api/v1/delete_account", headers: headers, params: { password: "incorrect" }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(user.account.reload).not_to be_suspended
      expect(AccountDeletionWorker).not_to have_enqueued_sidekiq_job(user.account_id, { "reserve_username" => true })
    end
  end

  it "DELETE /api/v1/patchwork/account_deletion/:id deletes account and returns accepted" do
    require_host!
    service = instance_double(DeleteAccountService, call: nil)

    allow(DeleteAccountService).to receive(:new).and_return(service)

    delete "/api/v1/patchwork/account_deletion/#{user.account.id}", headers: headers

    expect(DeleteAccountService).to have_received(:new)
    expect(service).to have_received(:call).with(user.account, reserve_email: false, reserve_username: false)
    expect(response).to have_http_status(:accepted)
    expect(response.parsed_body).to have_key("data")
  end

  it "DELETE /api/v1/patchwork/account_deletion/:id with unknown account returns 404" do
    require_host!

    delete "/api/v1/patchwork/account_deletion/-1", headers: headers

    expect(response).to have_http_status(:not_found)
    expect(response.parsed_body).to have_key("error")
  end

  it "DELETE /api/v1/patchwork/account_deletion/:id unauthenticated returns 401" do
    require_host!

    delete "/api/v1/patchwork/account_deletion/#{user.account.id}"

    expect(response).to have_http_status(:unauthorized)
  end

  it "DELETE /api/v1/patchwork/account_deletion/:id with another account's id returns 404 and deletes nothing" do
    require_host!
    other = Fabricate(:user).account

    delete "/api/v1/patchwork/account_deletion/#{other.id}", headers: headers

    expect(response).to have_http_status(:not_found)
    expect(response.parsed_body).to have_key("error")
    expect(Account.exists?(other.id)).to be(true)
    expect(User.exists?(other.user.id)).to be(true)
    expect(Account.exists?(user.account.id)).to be(true)
  end

  it "DELETE /api/v1/patchwork/account_deletion/:id with the own id really deletes only the own account" do
    require_host!
    other = Fabricate(:user).account

    delete "/api/v1/patchwork/account_deletion/#{user.account.id}", headers: headers

    expect(response).to have_http_status(:accepted)
    expect(Account.exists?(user.account.id)).to be(false)
    expect(Account.exists?(other.id)).to be(true)
  end

  context "with a read-only token" do
    let(:token_scopes) { "read" }

    it "DELETE /api/v1/patchwork/account_deletion/:id returns 403 and deletes nothing" do
      require_host!

      delete "/api/v1/patchwork/account_deletion/#{user.account.id}", headers: headers

      expect(response).to have_http_status(:forbidden)
      expect(Account.exists?(user.account.id)).to be(true)
    end
  end
end
