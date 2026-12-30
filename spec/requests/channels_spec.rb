# frozen_string_literal: true

# Needs a Mastodon host: standalone, these examples are pending.
require "rails_helper"

RSpec.describe "Channels", type: :request do
  let(:user) { u = Fabricate(:user); u.update_column(:approved, true); u }
  let(:client_app) { Fabricate(:application, scopes: token_scopes) }
  let(:token_scopes) { "read write follow push profile admin:read admin:write read:statuses write:statuses write:conversations" }
  let(:token)   { Fabricate(:accessible_access_token, resource_owner_id: user.id, application: client_app, scopes: token_scopes) }
  let(:headers) { { "Authorization" => "Bearer #{token.token}" } }

  before { require_host! }

  def data(file) = JSON.parse(File.read(File.join(NEWSMAST_GEM_ROOT, "config/data", file), encoding: "UTF-8"))

  it "GET /api/v1/channels/starter_packs_channels returns cached channel data" do
    get "/api/v1/channels/starter_packs_channels", headers: headers

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body["data"]).to eq(data("twt/starter_pack_list.json"))
  end

  it "GET /api/v1/channels/starter_packs_channels returns the packs of the requested source" do
    get "/api/v1/channels/starter_packs_channels", headers: headers, params: { starter_pack_source: "findout" }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body["data"]).to eq(data("findout/starter_pack_list.json"))
  end

  it "GET /api/v1/channels/:id/starter_packs_detail returns the detail for a specific channel" do
    get "/api/v1/channels/1/starter_packs_detail", headers: headers

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body["channel"]).to eq(data("twt/starter_pack_list.json").find { |pack| pack["id"] == "1" })
    expect(response.parsed_body["followers"]).to eq(data("twt/starter_pack_1.json"))
  end

  it "GET /api/v1/channels/:id/starter_packs_detail answers a repeated conditional request with 304" do
    get "/api/v1/channels/1/starter_packs_detail", headers: headers
    cached = { "If-None-Match" => response.headers["ETag"], "If-Modified-Since" => response.headers["Last-Modified"] }

    get "/api/v1/channels/1/starter_packs_detail", headers: headers.merge(cached)
    expect(response).to have_http_status(:not_modified)
    expect(response.body).to be_empty

    get "/api/v1/channels/2/starter_packs_detail", headers: headers.merge(cached)
    expect(response).to have_http_status(:ok)
  end

  it "GET /api/v1/channels/:id/starter_packs_detail returns 404 for a missing channel" do
    get "/api/v1/channels/999999/starter_packs_detail", headers: headers

    expect(response).to have_http_status(:not_found)
    expect(response.parsed_body).to eq("error" => "Channel not found")
  end

  it "requires a signed-in user" do
    %w[starter_packs_channels 1/starter_packs_detail].each do |path|
      get "/api/v1/channels/#{path}"
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body.keys).to eq([ "error" ])
    end
  end
end
