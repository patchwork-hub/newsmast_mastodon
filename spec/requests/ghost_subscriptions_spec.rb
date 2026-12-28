# frozen_string_literal: true

# Needs a Mastodon host: standalone, these examples are pending.
require "rails_helper"
require "httparty"

RSpec.describe "GhostSubscriptions", type: :request do
  let(:user) { Fabricate(:user, email: "anna+news@example.com").tap { |user| user.update_columns(approved: true) } }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: "read write") }
  let(:members) { [] }

  before do
    require_host!
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("GHOST_URL").and_return("https://ghost.example")
    allow(ENV).to receive(:[]).with("GHOST_ADMIN_API_KEY").and_return("id:#{'ab' * 32}")
    allow(HTTParty).to receive(:get).and_return(double("response", success?: true, parsed_response: { "members" => members }))
    allow(HTTParty).to receive(:post).and_return(double("response", success?: true))
    allow(HTTParty).to receive(:put).and_return(double("response", success?: true))
  end

  def subscribe(**params)
    post "/api/v1/accounts/subscribe_leicester", headers: { "Authorization" => "Bearer #{token.token}" }, params: params
  end

  it "subscribes the address of the signed-in user, given or not" do
    [ {}, { email: "" }, { email: "anna+news@example.com" }, { email: " Anna+News@Example.com" } ].each do |params|
      subscribe(subscribe: true, **params)
      expect(response).to have_http_status(:created), "#{params}: #{response.status}"
    end

    expect(HTTParty).to have_received(:post).with("https://ghost.example/ghost/api/admin/members/",
      hash_including(body: { members: [ { email: "anna+news@example.com", subscribed: true } ] }.to_json)).exactly(4).times
  end

  it "asks Ghost for that address only" do
    subscribe(subscribe: true)

    # Without the quotes, Ghost reads the plus sign as "and".
    expect(HTTParty).to have_received(:get).with("https://ghost.example/ghost/api/admin/members/",
      hash_including(query: { filter: "email:'anna+news@example.com'" }))
  end

  it "keeps quotes and backslashes of the address inside the filter" do
    user.update_columns(email: %q(o'neil\'x@example.com))
    subscribe(subscribe: true)

    expect(HTTParty).to have_received(:get).with("https://ghost.example/ghost/api/admin/members/",
      hash_including(query: { filter: %q(email:'o\'neil\\\\\'x@example.com') }))
  end

  context "when Ghost knows the address" do
    let(:members) { [ { "id" => "42" } ] }

    it "unsubscribes it" do
      subscribe(subscribe: false)

      expect(response).to have_http_status(:ok)
      expect(HTTParty).to have_received(:put).with("https://ghost.example/ghost/api/admin/members/42/",
        hash_including(body: { members: [ { subscribed: false } ] }.to_json))
    end
  end

  it "refuses the address of somebody else, without asking Ghost" do
    [ "bert@example.com", "anna@example.com", "x,email:bert@example.com" ].each do |email|
      [ true, false ].each do |value|
        subscribe(email: email, subscribe: value)
        expect(response).to have_http_status(:forbidden), "#{email}: #{response.status}"
      end
    end

    [ :get, :post, :put ].each { |method| expect(HTTParty).not_to have_received(method) }
  end
end
