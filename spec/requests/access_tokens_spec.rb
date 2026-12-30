# frozen_string_literal: true

# Needs a Mastodon host: standalone, these examples are pending.
require "rails_helper"
require "httparty"

# Mastodon's require_user! takes the user from any token that exists, also a
# revoked one. Only doorkeeper_authorize! checks the token and its scopes.
RSpec.describe "Access tokens of the gem's API", type: :request do
  let(:owner_role) { UserRole.find_by(name: "Owner") || UserRole.create!(name: "Owner", position: 1000, permissions_as_keys: %w[administrator], highlighted: true) }
  let(:user) { Fabricate(:user, password: "123456789", locale: "en").tap { |user| user.update_columns(approved: true, role_id: owner_role.id) } }
  let(:relay) { Fabricate(:relay) }

  before do
    require_host!
    allow(HTTParty).to receive(:get)
    allow(HTTParty).to receive(:post)
    allow(HTTParty).to receive(:put)
    allow_any_instance_of(Relay).to receive(:enable!)
  end

  def headers(scopes = "read write follow push profile", **attributes)
    token = Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: scopes)
    token.update_columns(**attributes) if attributes.any?
    { "Authorization" => "Bearer #{token.token}" }
  end

  def changes
    { [ :post, "accounts/subscribe_leicester" ] => { subscribe: true },
      [ :post, "accounts/leicester_notification" ] => { allowed: true },
      [ :post, "accounts/article_notifications" ] => { allowed: true },
      [ :post, "delete_account" ] => { password: "123456789" },
      [ :post, "notification_tokens" ] => { notification_token: "device", platform_type: "android" },
      [ :post, "notification_tokens/revoke_token" ] => { notification_token: "device" },
      [ :post, "notification_tokens/update_mute" ] => { mute: true },
      [ :delete, "notification_tokens/reset_device_tokens/android" ] => {},
      [ :post, "user_locales" ] => { lang: "de" },
      [ :post, "patchwork/alttext_settings/alttext" ] => { enabled: true },
      [ :post, "patchwork/email_settings/notification" ] => { allowed: false },
      [ :post, "custom_passwords/change_password" ] => { current_password: "123456789", password: "newpassword1", password_confirmation: "newpassword1" },
      [ :post, "custom_passwords/change_email" ] => { current_password: "123456789", email: "new@example.com" },
      [ :post, "patchwork/relays" ] => { inbox_url: "https://relay.example.com/inbox" },
      [ :delete, "patchwork/relays/#{relay.id}" ] => {} }
  end

  def reads
    %w[accounts/leicester_notification accounts/article_notifications patchwork/alttext_settings patchwork/email_settings
       local_only_posts/getLocalOnlySetting channels/starter_packs_channels]
  end

  def expect_nothing_changed
    expect(user.reload).to have_attributes(locale: "en", unconfirmed_email: nil)
    expect(user.valid_password?("123456789")).to be(true)
    expect(user.account).not_to be_suspended
    expect(NewsmastMastodon::NotificationToken.where(account_id: user.account_id)).to be_empty
    expect(NewsmastMastodon::PatchworkSetting.where(account_id: user.account_id)).to be_empty
    expect(Relay.pluck(:id)).to eq([ relay.id ])
    [ :get, :post, :put ].each { |method| expect(HTTParty).not_to have_received(method) }
  end

  it "change nothing with a read-only token" do
    changes.each do |(method, path), params|
      public_send(method, "/api/v1/#{path}", headers: headers("read"), params: params)
      expect(response).to have_http_status(:forbidden), "#{method} #{path}: #{response.status}"
    end
    expect_nothing_changed
  end

  { "revoked" => { revoked_at: 1.minute.ago }, "expired" => { expires_in: 1, created_at: 1.day.ago } }.each do |state, attributes|
    it "are refused when they are #{state}" do
      changes.each do |(method, path), params|
        public_send(method, "/api/v1/#{path}", headers: headers(**attributes), params: params)
        expect(response).to have_http_status(:unauthorized), "#{method} #{path}: #{response.status}"
      end
      reads.each do |path|
        get "/api/v1/#{path}", headers: headers(**attributes)
        expect(response).to have_http_status(:unauthorized), "get #{path}: #{response.status}"
      end
      expect_nothing_changed
    end
  end

  it "still read with a read-only token" do
    reads.each do |path|
      get "/api/v1/#{path}", headers: headers("read")
      expect(response).to have_http_status(:ok), "get #{path}: #{response.status}"
    end
  end

  it "still register a device with the push scope alone" do
    post "/api/v1/notification_tokens", headers: headers("read push"), params: { notification_token: "device", platform_type: "android" }

    expect(response).to have_http_status(:ok)
    expect(NewsmastMastodon::NotificationToken.where(account_id: user.account_id).count).to eq(1)
  end
end
