# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Remove badge", type: :request do
  let(:user) { u = Fabricate(:user); u.update_column(:approved, true); u }
  let(:client_app) { Fabricate(:application, scopes: token_scopes) }
  let(:token_scopes) { "read write" }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, application: client_app, scopes: token_scopes) }
  let(:headers) { { "Authorization" => "Bearer #{token.token}" } }

  it "DELETE /api/v1/accounts/remove_badge removes only the Status: Pending field" do
    require_host!
    user.account.update!(fields_attributes: [ { name: "Website", value: "https://example.com" }, { name: "Status", value: "Pending" } ])

    delete "/api/v1/accounts/remove_badge", headers: headers

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body["message"]).to eq('The "Status: Pending" badge has been removed')
    expect(response.parsed_body.dig("data", "fields").map { |f| f.slice("name", "value") })
      .to eq([ { "name" => "Website", "value" => "https://example.com" } ])
    expect(user.account.reload.fields.map(&:name)).to eq([ "Website" ])
  end

  it "DELETE /api/v1/accounts/remove_badge reports when the badge is absent" do
    require_host!
    user.account.update!(fields_attributes: [ { name: "Website", value: "https://example.com" } ])

    delete "/api/v1/accounts/remove_badge", headers: headers

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body["message"]).to eq('This user does not have the "Status: Pending" badge')
    expect(user.account.reload.fields.map(&:name)).to eq([ "Website" ])
  end

  it "DELETE /api/v1/accounts/remove_badge unauthenticated returns 401" do
    require_host!

    delete "/api/v1/accounts/remove_badge"

    expect(response).to have_http_status(:unauthorized)
  end

  context "with a read-only token" do
    let(:token_scopes) { "read" }

    it "DELETE /api/v1/accounts/remove_badge returns 403" do
      require_host!

      delete "/api/v1/accounts/remove_badge", headers: headers

      expect(response).to have_http_status(:forbidden)
    end
  end
end
