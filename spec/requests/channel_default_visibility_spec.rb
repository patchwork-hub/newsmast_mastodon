# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Default visibility of a channel", type: :request do
  def headers_of(account)
    token = Fabricate(:accessible_access_token, resource_owner_id: account.user.id, application: Fabricate(:application, scopes: "read write"), scopes: "read write")
    { "Authorization" => "Bearer #{token.token}" }
  end

  def visibility_of_post(account, **params)
    post "/api/v1/statuses", params: { status: "Hello #{SecureRandom.hex(4)}", **params }, headers: headers_of(account)
    expect(response).to have_http_status(:ok), response.body
    response.parsed_body["visibility"]
  end

  def offered_to(account)
    get "/api/v1/accounts/verify_credentials", headers: headers_of(account)
    expect(response).to have_http_status(:ok), response.body
    response.parsed_body.dig("source", "privacy")
  end

  context "with channels" do
    include_context "with the channel tables"

    it "is used for the posts of a group channel, and offered to its apps" do
      { public_visibility: "public", unlisted: "unlisted", followers_only: "private", direct: "direct" }.each do |setting, visibility|
        _, account = create_channel(:group_channel, post_visibility: setting)
        account.user.update!(settings_attributes: { default_privacy: "unlisted" })

        expect(visibility_of_post(account)).to eq(visibility), setting.to_s
        expect(offered_to(account)).to eq(visibility), setting.to_s
      end
    end

    it "gives way to the visibility that is chosen for a post" do
      _, account = create_channel(:group_channel, post_visibility: :followers_only)
      expect(visibility_of_post(account, visibility: "public")).to eq("public")
    end

    # Mastodon has no boosts for the mentioned people only.
    it "is used for the boosts of a group channel, and for its followers when that is direct" do
      { public_visibility: "public", unlisted: "unlisted", followers_only: "private", direct: "private" }.each do |setting, visibility|
        _, account = create_channel(:group_channel, post_visibility: setting)
        post "/api/v1/statuses/#{Fabricate(:status).id}/reblog", headers: headers_of(account)

        expect(response).to have_http_status(:ok), "#{setting}: #{response.body}"
        expect(response.parsed_body["visibility"]).to eq(visibility), setting.to_s
      end
    end

    it "stays out of the channel account's own setting when it changes its profile" do
      _, account = create_channel(:group_channel, post_visibility: :direct)
      account.user.update!(settings_attributes: { default_privacy: "unlisted" })
      # Some apps send back the visibility that they got.
      [ { language: "de" }, { language: "fr", privacy: "direct" } ].each do |source|
        patch "/api/v1/accounts/update_credentials", params: { display_name: "Gardeners", source: source }, headers: headers_of(account)

        expect(response).to have_http_status(:ok), response.body
        expect(User.find(account.user.id).settings.as_json).to include(default_privacy: "unlisted", default_language: source[:language])
      end
    end

    it "leaves everybody else's own setting alone" do
      _, custom = create_channel(:custom_channel, post_visibility: :followers_only)
      _, inactive = create_channel(:group_channel, post_visibility: :followers_only, admin: { account_status: :suspended })
      _, deleted = create_channel(:group_channel, post_visibility: :followers_only, deleted_at: 1.day.ago)
      somebody = Fabricate(:user).tap { |user| user.update_columns(approved: true) }.account

      { custom: custom, inactive: inactive, deleted: deleted, somebody: somebody }.each do |name, account|
        expect(visibility_of_post(account)).to eq("public"), name.to_s
        account.user.update!(settings_attributes: { default_privacy: "unlisted" })
        expect(visibility_of_post(account)).to eq("unlisted"), name.to_s
      end
    end
  end

  # Only the dashboard creates the tables of the channels.
  it "doesn't matter on a server without channels" do
    require_host!
    account = Fabricate(:user).tap { |user| user.update_columns(approved: true) }.account
    expect(ActiveRecord::Base.connection.data_source_exists?("patchwork_communities_admins")).to be(false)

    expect(visibility_of_post(account)).to eq("public")
    account.update!(locked: true)
    expect(visibility_of_post(account)).to eq("private")
    expect(offered_to(account)).to eq("private")
  end
end
