# frozen_string_literal: true

# Needs a Mastodon host: standalone, these examples are pending.
require "rails_helper"

RSpec.describe "CustomFeed timelines/@username/feed", type: :request do
  let(:user) { u = Fabricate(:user); u.update_column(:approved, true); u }
  let(:client_app) { Fabricate(:application, scopes: token_scopes) }
  let(:token_scopes) { "read write follow push profile admin:read admin:write read:statuses write:statuses write:conversations" }
  let(:token)   { Fabricate(:accessible_access_token, resource_owner_id: user.id, application: client_app, scopes: token_scopes) }
  let(:headers) { { "Authorization" => "Bearer #{token.token}" } }
  let(:path) { "/api/v1/timelines/@#{user.account.username}/feed" }

  before { require_host! }

  def ids = response.parsed_body.map { |status| status["id"].to_i }

  def add_to_feed(*statuses)
    key = FeedManager.instance.key(:custom, user.account.id)
    statuses.each { |status| RedisConnection.with { |redis| redis.zadd(key, status.id, status.id) } }
  end

  after { RedisConnection.with { |redis| redis.del(FeedManager.instance.key(:custom, user.account.id)) } if mastodon_host_loaded? }

  # Which accounts have a feed is known to the separate ContentFilters gem. It
  # isn't installed here, and neither is its table, so this stands in for it.
  context "when the account is an active boost bot" do
    let(:community_admin) { class_double("ContentFilters::CommunityAdmin", account_statuses: { active: 0 }.with_indifferent_access) }

    before do
      stub_const("ContentFilters::CommunityAdmin", community_admin)
      allow(community_admin).to receive(:exists?).and_return(false)
      allow(community_admin).to receive(:exists?).with(is_boost_bot: true, account_id: user.account.id, account_status: 0).and_return(true)
    end

    it "GET /api/v1/timelines/@username/feed returns the feed's posts, newest first" do
      older, newer, elsewhere = Array.new(3) { Fabricate(:status) }
      reply = Fabricate(:status, thread: older)
      boost = Fabricate(:status, reblog: older)
      suspended = Fabricate(:status, account: Fabricate(:account, suspended: true))
      blocked = Fabricate(:status).tap { |status| user.account.block!(status.account) }
      add_to_feed(older, newer, reply, boost, suspended, blocked)

      get path, headers: headers

      expect(response).to have_http_status(:ok)
      expect(ids).to eq([ newer.id, older.id ])
      expect(ids).not_to include(elsewhere.id)
    end

    it "GET /api/v1/timelines/@username/feed honours max_id/since_id/min_id" do
      first, second, third, fourth = Array.new(4) { Fabricate(:status) }
      add_to_feed(first, second, third, fourth)

      { { max_id: third.id } => [ second, first ],
        { since_id: first.id, limit: 2 } => [ fourth, third ],
        { min_id: first.id, limit: 2 } => [ third, second ] }.each do |params, expected|
        get path, headers: headers, params: params
        expect(response).to have_http_status(:ok)
        expect(ids).to eq(expected.map(&:id)), "#{params}: #{ids}"
      end
    end

    it "GET /api/v1/timelines/@username/feed links to the next and previous page" do
      first, second = Array.new(2) { Fabricate(:status) }
      add_to_feed(first, second)

      get path, headers: headers, params: { limit: 1 }
      expect(ids).to eq([ second.id ])
      links = response.headers["Link"].to_s.scan(/<([^>]+)>; rel="(\w+)"/).to_h(&:reverse)
      expect(links.keys).to contain_exactly("next", "prev")

      get URI(links["next"]).request_uri, headers: headers
      expect(response).to have_http_status(:ok)
      expect(ids).to eq([ first.id ])
    end

    it "GET /api/v1/timelines/@username/feed returns an empty list for an empty feed" do
      get path, headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq([])
    end

    it "GET /api/v1/timelines/@username/feed returns 404 for an account that isn't one" do
      get "/api/v1/timelines/@#{Fabricate(:account).username}/feed", headers: headers

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to eq("error" => "Account is not a community admin")
    end
  end

  it "GET /api/v1/timelines/@username/feed returns 404 without the ContentFilters gem" do
    hide_const("ContentFilters::CommunityAdmin")
    get path, headers: headers

    expect(response).to have_http_status(:not_found)
    expect(response.parsed_body).to eq("error" => "Account is not a community admin")
  end

  it "GET /api/v1/timelines/@username/feed returns 404 for non-existent user" do
    get "/api/v1/timelines/@nonexistentuser_#{SecureRandom.hex(6)}/feed", headers: headers

    expect(response).to have_http_status(:not_found)
    expect(response.parsed_body).to eq("error" => "Account not found")
  end
end
