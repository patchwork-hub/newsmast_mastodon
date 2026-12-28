# frozen_string_literal: true

require "rails_helper"

# Signing in on a channel server (LOCAL_DOMAIN is channel.org or
# staging.patchwork.online) with a real channel in the database.
RSpec.describe "Channel sign-in", type: :request do
  let(:password) { "a long password for tests" }
  let(:role_name) { "UserAdmin" }
  let(:user) { Fabricate(:user, password: password, role: Fabricate(:user_role, name: role_name)) }
  let(:client) { Fabricate(:application, scopes: "read write", redirect_uri: "urn:ietf:wg:oauth:2.0:oob") }
  let(:local_domain) { "channel.org" }
  let(:channel) { NewsmastMastodon::Community.create!(name: "Gardening", visibility: :public_access) }

  before do
    require_host!
    # New users need no approval, as in Mastodon's own tests.
    Setting.registrations_mode = "open"
    create_channel_tables
    allow(ENV).to receive(:fetch).and_call_original
    allow(ENV).to receive(:fetch).with("LOCAL_DOMAIN", nil).and_return(local_domain)
    allow(ENV).to receive(:fetch).with("MAIN_CHANNEL", nil).and_return("true")
  end

  after { reset_channel_columns if HostAppHelpers.mastodon_host_loaded? }

  # The dashboard creates these tables, not this gem. The rollback after each
  # example removes them again.
  def create_channel_tables
    connection = ActiveRecord::Base.connection
    connection.create_table(:patchwork_communities) do |t|
      t.string :name, null: false
      t.integer :visibility
      t.string :channel_type, default: "channel", null: false
      t.integer :post_visibility, default: 2, null: false
      t.datetime :deleted_at
      %i[logo_image avatar_image banner_image].each do |image|
        t.string :"#{image}_file_name"
        t.string :"#{image}_content_type"
        t.bigint :"#{image}_file_size"
        t.datetime :"#{image}_updated_at"
      end
      t.timestamps
    end
    connection.create_table(:patchwork_communities_admins) do |t|
      t.bigint :patchwork_community_id
      t.bigint :account_id
      t.string :role
      t.boolean :is_boost_bot, default: false, null: false
      t.integer :account_status, default: 0, null: false
      t.timestamps
    end
    reset_channel_columns
  end

  def reset_channel_columns
    [ NewsmastMastodon::Community, NewsmastMastodon::CommunityAdmin ].each(&:reset_column_information)
  end

  def make_channel_account(**attributes)
    NewsmastMastodon::CommunityAdmin.create!(community: channel, account: user.account, role: role_name, is_boost_bot: true, account_status: :active, **attributes)
  end

  def sign_in(**params)
    post "/oauth/token", params: {
      client_id: client.uid, client_secret: client.secret, redirect_uri: client.redirect_uri,
      grant_type: "password", username: user.email, password: password, scope: "read"
    }.merge(params)
  end

  def expect_token
    expect(response).to have_http_status(:ok), "#{response.status} #{response.body[0, 300]}"
    expect(Doorkeeper::AccessToken.by_token(response.parsed_body["access_token"]).resource_owner_id).to eq(user.id)
  end

  def expect_refusal(error, **values)
    expect(response).to have_http_status(:unauthorized), "#{response.status} #{response.body[0, 300]}"
    expect(response.parsed_body).to eq("error" => I18n.t("login_service.errors.#{error}", **values))
    expect(Doorkeeper::AccessToken.where(resource_owner_id: user.id)).to be_empty
  end

  describe "in an app" do
    %w[channel.org staging.patchwork.online].each do |domain|
      context "on #{domain}" do
        let(:local_domain) { domain }

        it "gives the account of an active channel a token" do
          make_channel_account
          sign_in
          expect_token
        end
      end
    end

    %w[OrganisationAdmin HubAdmin].each do |name|
      context "with the role #{name}" do
        let(:role_name) { name }

        it "gives the account of an active channel a token" do
          make_channel_account
          sign_in
          expect_token
        end
      end
    end

    it "refuses a wrong password" do
      make_channel_account
      sign_in(password: "not the password")
      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["error"]).to eq("invalid_grant")
    end

    it "refuses an account whose role differs from its role in the channel" do
      make_channel_account(role: "HubAdmin")
      sign_in
      expect_refusal("invalid_credentials")
    end

    context "with a role that may not sign in" do
      let(:role_name) { "Viewer" }

      it "refuses the account, also when the channel has the same role" do
        make_channel_account
        sign_in
        expect_refusal("invalid_credentials")
      end
    end

    it "refuses the account of a deleted channel" do
      make_channel_account
      channel.update!(deleted_at: Time.current)
      sign_in
      expect_refusal("channel_not_created")
    end

    it "refuses an account without a channel" do
      sign_in
      expect_refusal("channel_not_created")
    end

    context "on a server without channels" do
      let(:local_domain) { "example.org" }

      it "gives an account without a channel a token" do
        sign_in
        expect_token
      end
    end
  end

  describe "on the web" do
    it "gives the account of an active channel a token" do
      make_channel_account
      sign_in(is_web_login: true)
      expect_token
    end

    it "gives an account a token before it has a channel" do
      sign_in(is_web_login: true)
      expect_token
    end

    it "refuses the account of a deleted channel" do
      make_channel_account
      channel.update!(deleted_at: Time.current)
      sign_in(is_web_login: true)
      expect_refusal("deactivated_channel")
    end

    %i[suspended deleted].each do |status|
      it "refuses a #{status} account of a channel" do
        make_channel_account(account_status: status)
        sign_in(is_web_login: true)
        expect_refusal("deactivated_channel")
      end
    end

    it "gives an account a token when one of its channels is active" do
      make_channel_account(account_status: :deleted)
      make_channel_account
      sign_in(is_web_login: true)
      expect_token
    end
  end
end
