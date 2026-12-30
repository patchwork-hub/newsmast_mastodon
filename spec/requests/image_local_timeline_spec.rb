# frozen_string_literal: true

require "rails_helper"

RSpec.describe "ImageLocalTimeline", type: :request do
  let(:path) { "/api/v1/timelines/image_local_timeline" }
  let(:user) { Fabricate(:user).tap { |u| u.update_column(:approved, true) } }
  let(:application) { Fabricate(:application, scopes: "read:statuses") }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, application: application, scopes: "read:statuses") }
  let(:headers) { { "Authorization" => "Bearer #{token.token}" } }
  let(:timeline) { NewsmastMastodon::ImageLocalTimelineService.new }
  let(:enabled) { true }

  def image_post(account = user.account)
    media = Rails.root.join("spec/fixtures/files/attachment.jpg").open do |file|
      Fabricate(:media_attachment, account: account, file: file)
    end
    Fabricate(:status, account: account, media_attachments: [ media ], ordered_media_attachment_ids: [ media.id ])
  end

  def cached_ids
    RedisConnection.with { |redis| redis.zrange(timeline.timeline_key, 0, -1) }
  end

  before do
    require_host!
    allow(NewsmastMastodon::ImageTimelineConfig).to receive(:enabled?).and_return(enabled)
    RedisConnection.with { |redis| redis.del(timeline.timeline_key) }
  end

  after do
    RedisConnection.with { |redis| redis.del(timeline.timeline_key) } if HOST_ENVIRONMENT_LOADED
  end

  it "requires authentication" do
    get path
    expect(response).to have_http_status(:unauthorized)
  end

  it "only returns local image posts even with stale Redis entries" do
    local = image_post
    remote = image_post(Fabricate(:account, domain: "remote.example"))
    text = Fabricate(:status)
    removed = image_post
    removed.update!(ordered_media_attachment_ids: [])
    expect(cached_ids).to eq([ local.id.to_s ])

    [ remote, text, removed ].each { |status| timeline.add_status(status.id) }
    get path, headers: headers
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.pluck("id")).to eq([ local.id.to_s ])
  end

  it "trims older posts and resyncs visibility changes" do
    allow(NewsmastMastodon::ImageTimelineConfig).to receive(:max_items).and_return(1)
    image_post
    latest = image_post
    expect(cached_ids).to eq([ latest.id.to_s ])

    latest.update!(visibility: :private)
    expect(cached_ids).to be_empty
    latest.update!(visibility: :public)
    expect(cached_ids).to eq([ latest.id.to_s ])
  end

  it "shuffles each request while keeping the same page boundaries" do
    oldest, middle, newest = Array.new(3) { image_post }.sort_by(&:id)
    controller = NewsmastMastodon::Api::V1::Timelines::ImageLocalTimelineController
    reverse = true
    allow_any_instance_of(controller).to receive(:load_statuses).and_wrap_original do |original|
      original.call.tap do |page|
        expect(page).to receive(:shuffle).once.and_return(reverse ? page.reverse : page.dup)
      end
    end

    get path, params: { limit: 2 }, headers: headers
    expect(response.parsed_body.pluck("id")).to eq([ middle.id.to_s, newest.id.to_s ])
    expect(response.headers["Link"]).to include("max_id=#{middle.id}", "min_id=#{newest.id}")

    reverse = false
    get path, params: { limit: 2 }, headers: headers
    expect(response.parsed_body.pluck("id")).to eq([ newest.id.to_s, middle.id.to_s ])

    get path, params: { limit: 2, max_id: middle.id }, headers: headers
    expect(response.parsed_body.pluck("id")).to eq([ oldest.id.to_s ])
  end

  context "when disabled" do
    let(:enabled) { false }

    it "returns 404 and skips cache updates" do
      image_post
      expect(cached_ids).to be_empty
      get path, headers: headers
      expect(response).to have_http_status(:not_found)
    end
  end
end
