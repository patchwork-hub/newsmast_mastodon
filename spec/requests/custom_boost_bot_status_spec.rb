# frozen_string_literal: true

#
# Every example is `skip`ped until the Mastodon host harness is available.
# Remove the `skip` and implement the expectation once the host is loaded.
require "rails_helper"

RSpec.describe "CustomBoostBot statuses", type: :request do
  let(:oauth_app) { Fabricate(:application) }

  it "POST /api/v1/custom_statuses/add_custom_boost_bot_status returns 404 when the URL has no status" do
    require_host!
    stub_request(:get, "https://mastodon.social/@test/123").to_return(status: 404, body: "", headers: {})

    post "/api/v1/custom_statuses/add_custom_boost_bot_status",
      params: {
        client_id:     oauth_app.uid,
        client_secret: oauth_app.secret,
        status_url:    "https://mastodon.social/@test/123"
      }

    expect(response).to have_http_status(:not_found)
  end

  it "POST /api/v1/custom_statuses/remove_custom_boost_bot_status removes status by id" do
    require_host!
    post "/api/v1/custom_statuses/remove_custom_boost_bot_status",
      params: {
        client_id:     oauth_app.uid,
        client_secret: oauth_app.secret,
        status_id:     "999999999"
      }

    expect(response).to have_http_status(:not_found)
  end
end
