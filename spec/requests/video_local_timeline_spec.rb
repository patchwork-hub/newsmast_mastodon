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

    context "with posts caught by the content filters" do
      let(:timeline) { NewsmastMastodon::VideoLocalTimelineService.new }
      let(:allowed) { Fabricate(:status, text: "A film about gardens") }
      let(:filtered) { Fabricate(:status, text: "A film about badword") }
      let(:returned_ids) { response.parsed_body.pluck("id") }

      before do
        require_host!

        NewsmastMastodon::ServerSetting.create!(name: "Content filters", value: true)
        NewsmastMastodon::ServerSetting.create!(name: "Spam filters", value: false)
        RedisConnection.with do |redis|
          redis.hset("content_filters", "1", { keyword: "badword", filter_type: "content", is_active: true }.to_json)
        end

        # As in production: the post joins the feed first, then the worker marks it.
        [ allowed, filtered ].each do |status|
          timeline.add_status(status.id)
          NewsmastMastodon::BanStatusWorker.new.perform(status.id)
        end
      end

      after do
        RedisConnection.with do |redis|
          redis.del("content_filters", "content_filters_banned_status_ids", "spam_filters_banned_status_ids",
                    "excluded_status_ids", timeline.timeline_key)
        end
      end

      it "leaves them out" do
        get path, headers: headers

        expect(response).to have_http_status(:ok)
        expect(returned_ids).to contain_exactly(allowed.id.to_s)
      end

      it "returns them when the filters are off" do
        NewsmastMastodon::ServerSetting.find_by!(name: "Content filters").update!(value: false)

        get path, headers: headers

        expect(returned_ids).to contain_exactly(allowed.id.to_s, filtered.id.to_s)
      end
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
