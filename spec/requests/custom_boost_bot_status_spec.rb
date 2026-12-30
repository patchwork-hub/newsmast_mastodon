# frozen_string_literal: true

# Needs a Mastodon host: standalone, these examples are pending.
require "rails_helper"

RSpec.describe "CustomBoostBot statuses", type: :request do
  # Users that Mastodon's default registrations_mode leaves unapproved are refused.
  def user_who_can(*permissions)
    role = UserRole.create!(name: "Role #{SecureRandom.hex(4)}", position: 10, permissions_as_keys: permissions.map(&:to_s))
    Fabricate(:user).tap { |user| user.update_columns(approved: true, role_id: role.id) }
  end

  def credentials_of(app) = { client_id: app.uid, client_secret: app.secret }
  def app_of(owner) = Fabricate(:application, owner: owner)

  def add(credentials, url: status_url)
    post "/api/v1/custom_statuses/add_custom_boost_bot_status", params: { status_url: url, **credentials }.compact
  end

  def remove(credentials, id: status.id)
    post "/api/v1/custom_statuses/remove_custom_boost_bot_status", params: { status_id: id, **credentials }.compact
  end

  def redis(&block) = Object.new.extend(Redisable).with_redis(&block)
  def timeline = redis { |redis| redis.zrange("feed:mix_channel_local_timeline", 0, -1) }.map(&:to_i)

  let(:credentials) { credentials_of(app_of(user_who_can(:manage_taxonomies))) }
  let(:status) { Fabricate(:status, visibility: :public) }
  let(:status_url) { ActivityPub::TagManager.instance.url_for(status) }

  before do
    require_host!
    redis { |redis| redis.del("feed:mix_channel_local_timeline") }
  end

  after { redis { |redis| redis.del("feed:mix_channel_local_timeline") } if defined?(Redisable) }

  it "POST /api/v1/custom_statuses/add_custom_boost_bot_status returns 404 when the URL has no status" do
    stub_request(:get, "https://mastodon.social/@test/123").to_return(status: 404, body: "", headers: {})
    add(credentials, url: "https://mastodon.social/@test/123")

    expect(response).to have_http_status(:not_found)
  end

  it "POST /api/v1/custom_statuses/remove_custom_boost_bot_status removes status by id" do
    remove(credentials, id: "999999999")

    expect(response).to have_http_status(:not_found)
  end

  it "adds a post to the timeline and removes it, for an app whose owner may review what is trending" do
    add(credentials)
    expect(response).to have_http_status(:ok), response.body
    expect(timeline).to eq([ status.id ])

    remove(credentials)
    expect(response).to have_http_status(:ok), response.body
    expect(timeline).to be_empty
  end

  it "accepts the app of an administrator, with a JSON body as the gem sends it" do
    post "/api/v1/custom_statuses/add_custom_boost_bot_status",
      params: { status_url: status_url, **credentials_of(app_of(user_who_can(:administrator))) }.to_json,
      headers: { "Content-Type" => "application/json" }

    expect(response).to have_http_status(:ok), response.body
    expect(timeline).to eq([ status.id ])
  end

  # POST /api/v1/apps gives anyone an app, without signing in.
  it "refuses an app that anyone can register, and those of owners who may not" do
    post "/api/v1/apps", params: { client_name: "Anyone", redirect_uris: "urn:ietf:wg:oauth:2.0:oob" }
    registered = response.parsed_body.slice("client_id", "client_secret").symbolize_keys
    expect(registered.values).to all(be_present)

    disabled = user_who_can(:administrator).tap { |user| user.update_columns(disabled: true) }
    refused = { "registered by anyone" => registered,
                "of a user without a role" => credentials_of(app_of(Fabricate(:user).tap { |user| user.update_columns(approved: true) })),
                "of a user with other permissions" => credentials_of(app_of(user_who_can(:manage_reports, :manage_users))),
                "of a disabled administrator" => credentials_of(app_of(disabled)) }
    other = Fabricate(:status)
    NewsmastMastodon::CustomTimelineService.new.add_custom_public_status(other.id)

    refused.each do |name, given|
      add(given)
      expect(response).to have_http_status(:forbidden), "add, app #{name}: #{response.status}"
      remove(given, id: other.id)
      expect(response).to have_http_status(:forbidden), "remove, app #{name}: #{response.status}"
    end
    expect(timeline).to eq([ other.id ])
  end

  it "refuses missing and wrong credentials" do
    { {} => :bad_request, { client_id: credentials[:client_id] } => :bad_request,
      { **credentials, client_secret: "wrong" } => :unauthorized, { **credentials, client_id: "unknown" } => :unauthorized }.each do |given, result|
      add(given)
      expect(response).to have_http_status(result), "add #{given.keys}: #{response.status}"
      remove(given)
      expect(response).to have_http_status(result), "remove #{given.keys}: #{response.status}"
    end
    expect(timeline).to be_empty
  end

  # The server that calls ignores the answer, so nobody would notice.
  it "logs which app it refused, without the secret" do
    app = app_of(nil)
    allow(Rails.logger).to receive(:warn)
    add(credentials_of(app))

    expect(Rails.logger).to have_received(:warn).with(a_string_including(app.uid).and(satisfy { |line| line.exclude?(app.secret) }))
  end
end
