# frozen_string_literal: true

require "rails_helper"

RSpec.describe "VideoLocalTimeline", type: :request do
  let(:user) { u = Fabricate(:user); u.update_column(:approved, true); u }
  let(:client_app) { Fabricate(:application, scopes: token_scopes) }
  let(:token_scopes) { "read read:statuses" }
  let(:token)   { Fabricate(:accessible_access_token, resource_owner_id: user.id, application: client_app, scopes: token_scopes) }
  let(:headers) { { "Authorization" => "Bearer #{token.token}" } }
  let(:path) { "/api/v1/timelines/video_local_timeline" }

  context "when enabled" do
    before { allow(NewsmastMastodon::VideoTimelineConfig).to receive(:enabled?).and_return(true) }

    it "returns statuses for an authenticated user" do
      require_host!
      fake_redis = instance_double("Redis", zrange: [])
      allow_any_instance_of(NewsmastMastodon::VideoLocalFeed).to receive(:redis).and_return(fake_redis)

      get path, headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to be_an(Array)
    end

    it "returns 401 when unauthenticated" do
      require_host!
      get path

      expect(response).to have_http_status(:unauthorized)
    end
  end

  context "when disabled" do
    before { allow(NewsmastMastodon::VideoTimelineConfig).to receive(:enabled?).and_return(false) }

    it "returns 404" do
      require_host!
      get path, headers: headers

      expect(response).to have_http_status(:not_found)
    end
  end
end
