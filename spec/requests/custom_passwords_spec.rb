# frozen_string_literal: true

# Needs a Mastodon host: standalone, these examples are pending.
require "rails_helper"

RSpec.describe "CustomPasswords", type: :request do
  let(:user) { u = Fabricate(:user); u.update_column(:approved, true); u }
  let(:client_app) { Fabricate(:application, scopes: token_scopes) }
  let(:token_scopes) { "read write follow push profile admin:read admin:write read:statuses write:statuses write:conversations" }
  let(:token)   { Fabricate(:accessible_access_token, resource_owner_id: user.id, application: client_app, scopes: token_scopes) }
  let(:headers) { { "Authorization" => "Bearer #{token.token}" } }
  let(:old_password) { "123456789" }
  let(:mail) { double("mail", deliver_later: true) }

  before do
    require_host!
    allow(CustomPasswordsMailer).to receive(:with).and_return(double("mailer", reset_password_confirmation: mail))
  end

  before { forget_attempts }

  # purpose: "reset", or "token" for a sign-up or an email change.
  def mailed_code(user, purpose)
    redis { |redis| redis.get("patchwork:otp:code:#{purpose}:#{user.id}") }
  end

  def set_code(user, purpose, code)
    redis { |redis| redis.set("patchwork:otp:code:#{purpose}:#{user.id}", code) }
  end

  # A user who asked for a reset and got the code by mail.
  def request_reset(user = self.user)
    user.update!(reset_password_token: "reset-#{SecureRandom.hex(8)}", reset_password_sent_at: Time.now.utc)
    set_code(user, "reset", "4321")
    user.reset_password_token
  end

  def verify(id, code = "4321", **params)
    post "/api/v1/custom_passwords/verify_otp", params: { id: id, otp_secret: code }.compact.merge(params)
  end

  def redis(&block) = Object.new.extend(Redisable).with_redis(&block)

  # Redis outlives the database of a test run, and with it the user IDs.
  def forget_attempts
    redis { |redis| redis.keys("patchwork:otp:*").each { |key| redis.del(key) } }
  end

  def expect_password(password)
    expect(user.reload.valid_password?(password)).to be(true)
  end

  describe "POST /api/v1/custom_passwords" do
    it "initiates a password reset and returns success" do
      post "/api/v1/custom_passwords", params: { email: user.email }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["reset_password_token"]).to eq(user.reload.reset_password_token).and be_present
      expect(mailed_code(user, "reset")).to match(/\A\d{4}\z/)
      expect(CustomPasswordsMailer).to have_received(:with).with(user: user, purpose: :reset)
      expect(mail).to have_received(:deliver_later).once
    end

    it "keeps two-factor sign-in working, before and after the reset" do
      secret = User.generate_otp_secret
      user.update!(otp_required_for_login: true, otp_secret: secret)

      post "/api/v1/custom_passwords", params: { email: user.email }
      id = response.parsed_body["reset_password_token"]
      expect(user.reload.otp_secret).to eq(secret)

      verify(id, mailed_code(user, "reset"), is_reset_password: true)
      patch "/api/v1/custom_passwords/#{id}", params: { password: "newpassword1", password_confirmation: "newpassword1" }
      expect(response).to have_http_status(:ok)
      expect_password("newpassword1")
      expect(user).to have_attributes(otp_secret: secret, otp_required_for_login: true)
      expect(user.validate_and_consume_otp!(ROTP::TOTP.new(secret).now)).to be_truthy
    end

    it "never accepts the two-factor secret as the code" do
      secret = User.generate_otp_secret
      user.update!(otp_required_for_login: true, otp_secret: secret)

      verify(token.token, secret)
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "leaves the code of a sign-up alone" do
      set_code(user, "token", "1111")
      post "/api/v1/custom_passwords", params: { email: user.email }

      expect(mailed_code(user, "token")).to eq("1111")
    end

    it "sends nothing for an unknown address" do
      post "/api/v1/custom_passwords", params: { email: "nobody@example.com" }

      expect(response).to have_http_status(:not_found)
      expect(mail).not_to have_received(:deliver_later)
    end
  end

  describe "POST /api/v1/custom_passwords/verify_otp" do
    it "returns success for a valid OTP" do
      post "/api/v1/custom_passwords/verify_otp", params: { id: request_reset, otp_secret: "4321", is_reset_password: true }

      expect(response).to have_http_status(:ok)
      issued = Doorkeeper::AccessToken.find_by(token: response.parsed_body.dig("message", "access_token"))
      expect(issued.resource_owner_id).to eq(user.id)
      expect(mailed_code(user, "reset")).to be_nil
    end

    it "returns an error for an invalid OTP" do
      post "/api/v1/custom_passwords/verify_otp", params: { id: request_reset, otp_secret: "0000", is_reset_password: true }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(mailed_code(user, "reset")).to eq("4321")
    end

    it "returns an error for an expired OTP" do
      post "/api/v1/custom_passwords", params: { email: user.email }
      id = response.parsed_body["reset_password_token"]
      code = mailed_code(user, "reset")
      redis do |redis|
        expect(redis.ttl("patchwork:otp:code:reset:#{user.id}")).to be_between(1, 30 * 60)
        redis.del("patchwork:otp:code:reset:#{user.id}") # as when it expires
      end

      [ { is_reset_password: true }, {}, { is_change_email: true } ].each do |params|
        verify(id, code, **params)
        expect(response).to have_http_status(:unprocessable_entity)
      end
    end

    it "doesn't accept the OTP of a reset with an access token" do
      request_reset

      verify(token.token)
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "gives a reset an access token of its own" do
      token.update!(application: Doorkeeper::Application.first)
      verify(request_reset, is_reset_password: true)

      issued = response.parsed_body.dig("message", "access_token")
      expect(issued).to be_present
      expect(issued).not_to eq(token.token)
    end

    it "refuses even the right OTP after ten attempts, also after a new one was sent" do
      id = request_reset
      10.times { verify(id, "0000", is_reset_password: true) }
      expect(response).to have_http_status(:unprocessable_entity)

      verify(id, is_reset_password: true)
      expect(response).to have_http_status(:too_many_requests)

      post "/api/v1/custom_passwords", params: { email: user.email }
      verify(response.parsed_body["reset_password_token"], mailed_code(user, "reset"), is_reset_password: true)
      expect(response).to have_http_status(:too_many_requests)

      get "/api/v1/custom_passwords/request_otp", params: { id: user.reload.reset_password_token }
      verify(user.reset_password_token, mailed_code(user, "reset"), is_reset_password: true)
      expect(response).to have_http_status(:too_many_requests)
      expect(mailed_code(user, "reset")).to be_present
    end

    it "gives new attempts after 24 hours" do
      verify(request_reset, "0000", is_reset_password: true)

      redis do |redis|
        keys = redis.keys("patchwork:otp:attempts:*")
        expect(keys.size).to eq(2) # of the user and of the address
        expect(keys.map { |key| redis.ttl(key) }).to all(be_between(1, 24 * 60 * 60))
      end
    end

    it "limits the attempts of one address for the resets of many users" do
      def guess(user, code, address)
        post "/api/v1/custom_passwords/verify_otp", params: { id: request_reset(user), otp_secret: code }, env: { "REMOTE_ADDR" => address }
      end
      5.times { Fabricate(:user).then { |other| 10.times { guess(other, "0000", "203.0.113.7") } } }

      # Refused without using up the attempts of the user.
      11.times { guess(user, "4321", "203.0.113.7") }
      expect(response).to have_http_status(:too_many_requests)

      guess(user, "4321", "203.0.113.8")
      expect(response).to have_http_status(:ok)
    end

    it "doesn't count right codes against the address" do
      verify(request_reset, is_reset_password: true)

      expect(redis { |redis| redis.keys("patchwork:otp:attempts:reset:ip:*").sum { |key| redis.get(key).to_i } }).to eq(0)
    end

    it "doesn't leave a count without an end when it expires in between" do
      NewsmastMastodon::OtpGuard.new(user).right_code_from!("203.0.113.9")

      expect(redis { |redis| redis.keys("patchwork:otp:attempts:*") }).to be_empty
    end

    it "accepts an OTP only once, and leaves one that was sent meanwhile" do
      guard = NewsmastMastodon::OtpGuard.new(user)
      set_code(user, "reset", "4321")

      expect(guard.use_code!(:reset, "4321")).to be(true)
      expect(guard.use_code!(:reset, "4321")).to be(false)
      set_code(user, "reset", "5555")
      expect(guard.use_code!(:reset, "4321")).to be(false)
      expect(mailed_code(user, "reset")).to eq("5555")
    end

    it "doesn't change the email address with the ID of a reset" do
      id = request_reset
      old_email = user.email
      user.update_columns(unconfirmed_email: "new@example.com")

      verify(id, is_change_email: true)
      expect(response).to have_http_status(:ok)
      expect(user.reload).to have_attributes(email: old_email, unconfirmed_email: "new@example.com")
    end

    it "still confirms a signed-in user after someone else used up the attempts for a reset" do
      id = request_reset
      11.times { verify(id, "0000", is_reset_password: true) }

      set_code(user, "token", "4321")
      verify(token.token)
      expect(response).to have_http_status(:ok)
    end

    it "limits the attempts with an access token too" do
      set_code(user, "token", "4321")
      10.times { verify(token.token, "0000") }

      verify(token.token)
      expect(response).to have_http_status(:too_many_requests)
    end

    it "gives no token when there is no OTP to check" do
      token = Fabricate(:accessible_access_token, resource_owner_id: user.id, application: client_app, scopes: "read")

      [ nil, "" ].each do |code|
        verify(token.token, code)
        expect(response).to have_http_status(:unprocessable_entity)
      end
    end

    it "rejects a revoked access token" do
      set_code(user, "token", "4321")
      token.revoke

      verify(token.token)
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "confirms a new user with the access token from the sign-up" do
      set_code(user, "token", "4321")
      user.update!(confirmed_at: nil, confirmation_sent_at: Time.now.utc)

      verify(token.token, is_reset_password: false)
      expect(response).to have_http_status(:ok)
      expect(user.reload.confirmed_at).to be_present
      expect(mailed_code(user, "token")).to be_nil
    end

    it "confirms a sign-up through the API with the code from the mail" do
      Setting.registrations_mode = "open"
      app_token = Fabricate(:accessible_access_token, resource_owner_id: nil, application: client_app, scopes: "read write")
      post "/api/v1/accounts", headers: { "Authorization" => "Bearer #{app_token.token}" },
        params: { username: "new_#{SecureRandom.hex(4)}", email: "new@example.com", password: "a long password", agreement: "true" }
      expect(response).to have_http_status(:ok)
      created = User.find_by!(email: "new@example.com")
      expect(created).to have_attributes(confirmed_at: nil, otp_secret: nil)
      expect(CustomPasswordsMailer).to have_received(:with).with(user: created, purpose: :token)

      verify(response.parsed_body["access_token"], mailed_code(created, "token"), is_reset_password: false)
      expect(response).to have_http_status(:ok)
      expect(created.reload.confirmed_at).to be_present
    end

    it "returns an error for an unknown token" do
      post "/api/v1/custom_passwords/verify_otp", params: { id: "bad_token", otp_secret: "4321" }

      expect(response).to have_http_status(:unprocessable_entity)
    end
  end

  describe "PATCH /api/v1/custom_passwords/:id" do
    def change(id, password: "newpassword1", confirmation: "newpassword1")
      patch "/api/v1/custom_passwords/#{id}", params: { password: password, password_confirmation: confirmation }
    end

    it "updates the password with a valid OTP" do
      id = request_reset
      post "/api/v1/custom_passwords/verify_otp", params: { id: id, otp_secret: "4321", is_reset_password: true }
      change(id)

      expect(response).to have_http_status(:ok)
      expect_password("newpassword1")
    end

    it "signs out every other device, and keeps the one that did the reset signed in" do
      other_app = Fabricate(:accessible_access_token, resource_owner_id: user.id, application: Fabricate(:application), scopes: "read")
      session = Fabricate(:session_activation, user: user)
      grant = Fabricate(:access_grant, application: client_app, resource_owner_id: user.id)
      push = Fabricate(:web_push_subscription, access_token: token, user: user)
      someone_else = Fabricate(:accessible_access_token, application: client_app)
      token

      id = request_reset
      verify(id, is_reset_password: true)
      issued = response.parsed_body.dig("message", "access_token")
      expect(token.reload).to be_accessible
      change(id)
      expect(response).to have_http_status(:ok)

      expect([ token.reload, other_app.reload, grant.reload ]).to all(be_revoked)
      expect(SessionActivation.exists?(session.id)).to be(false)
      expect(Web::PushSubscription.exists?(push.id)).to be(false)
      expect(someone_else.reload).to be_accessible

      get "/api/v1/accounts/verify_credentials", headers: { "Authorization" => "Bearer #{issued}" }
      expect(response).to have_http_status(:ok)
      get "/api/v1/accounts/verify_credentials", headers: headers
      expect(response).to have_http_status(:unauthorized)
    end

    it "disconnects the other apps from streaming" do
      token
      id = request_reset
      verify(id, is_reset_password: true)
      issued = Doorkeeper::AccessToken.find_by!(token: response.parsed_body.dig("message", "access_token"))
      killed = []
      allow_any_instance_of(Doorkeeper::AccessToken).to receive(:push_to_streaming_api) { |changed| killed << changed.id if changed.revoked? }
      change(id)

      expect(killed).to include(token.id)
      expect(killed).not_to include(issued.id)
    end

    it "sends push notifications to no device until it registers again" do
      NewsmastMastodon::NotificationToken.create!(account_id: user.account_id, notification_token: "old phone", platform_type: "ios")
      other = NewsmastMastodon::NotificationToken.create!(account_id: Fabricate(:account).id, notification_token: "someone else", platform_type: "ios")
      id = request_reset
      verify(id, is_reset_password: true)
      change(id)

      expect(NewsmastMastodon::NotificationToken.where(account_id: user.account_id)).to be_empty
      expect(NewsmastMastodon::NotificationToken.exists?(other.id)).to be(true)
    end

    it "drops an email change that was waiting for its confirmation" do
      user.update_columns(unconfirmed_email: "attacker@example.com", confirmation_token: "waiting")
      set_code(user, "token", "1111")
      id = request_reset
      verify(id, is_reset_password: true)
      change(id)

      expect(user.reload).to have_attributes(unconfirmed_email: nil, confirmation_token: nil)
      expect(mailed_code(user, "token")).to be_nil
    end

    it "keeps the password when another request used the reset first" do
      id = request_reset
      verify(id, is_reset_password: true)
      allow_any_instance_of(NewsmastMastodon::OtpGuard).to receive(:use_reset!).and_return(false)
      change(id)

      expect(response).to have_http_status(:unprocessable_entity)
      expect_password(old_password)
    end

    it "keeps the password until the OTP is verified" do
      change(request_reset)

      expect(response).to have_http_status(:unprocessable_entity)
      expect_password(old_password)
    end

    it "keeps the password when the confirmation differs, and accepts a second try" do
      id = request_reset
      verify(id, is_reset_password: true)
      change(id, confirmation: "something else")

      expect(response).to have_http_status(:unprocessable_entity)
      expect_password(old_password)

      change(id)
      expect_password("newpassword1")
    end

    it "accepts a reset only once" do
      id = request_reset
      verify(id, is_reset_password: true)
      change(id)
      change(id, password: "newpassword2", confirmation: "newpassword2")

      expect(response).to have_http_status(:unprocessable_entity)
      expect_password("newpassword1")
    end

    it "refuses an access token, also with every scope" do
      verify(request_reset, is_reset_password: true)
      change(token.token)

      expect(response).to have_http_status(:unprocessable_entity)
      expect_password(old_password)
    end

    it "keeps the password when the OTP of an earlier reset was accepted" do
      verify(request_reset, is_reset_password: true)
      post "/api/v1/custom_passwords", params: { email: user.email }
      change(response.parsed_body["reset_password_token"])

      expect(response).to have_http_status(:unprocessable_entity)
      expect_password(old_password)
    end

    it "keeps the password when the OTP was used for something else" do
      id = request_reset
      set_code(user, "token", "1111")
      verify(token.token, "1111")
      expect(response).to have_http_status(:ok)
      change(id)

      expect(response).to have_http_status(:unprocessable_entity)
      expect_password(old_password)
    end

    it "keeps the password when the verified reset ran out after 30 minutes" do
      id = request_reset
      verify(id, is_reset_password: true)
      redis do |redis|
        expect(redis.ttl("patchwork:otp:reset:#{user.id}")).to be_between(1, 30 * 60)
        redis.del("patchwork:otp:reset:#{user.id}")
      end
      change(id)

      expect(response).to have_http_status(:unprocessable_entity)
      expect_password(old_password)
    end

    it "rejects an unknown token" do
      change("bad_token")

      expect(response).to have_http_status(:unprocessable_entity)
    end
  end

  describe "GET /api/v1/custom_passwords/request_otp" do
    it "sends an OTP email" do
      id = request_reset
      set_code(user, "reset", "previous")

      get "/api/v1/custom_passwords/request_otp", params: { id: id }

      expect(response).to have_http_status(:ok)
      expect(mailed_code(user, "reset")).to match(/\A\d{4}\z/)
      expect(mail).to have_received(:deliver_later).once
    end

    it "gives the new OTP of a reset its own 30 minutes" do
      id = request_reset
      redis { |redis| redis.expire("patchwork:otp:code:reset:#{user.id}", 60) }
      get "/api/v1/custom_passwords/request_otp", params: { id: id }

      expect(redis { |redis| redis.ttl("patchwork:otp:code:reset:#{user.id}") }).to be_between(29 * 60, 30 * 60)
    end

    it "leaves a reset alone when a signed-in user asks for an OTP" do
      request_reset
      get "/api/v1/custom_passwords/request_otp", params: { id: token.token }

      expect(response).to have_http_status(:ok)
      expect(mailed_code(user, "reset")).to eq("4321")
      expect(mailed_code(user, "token")).to match(/\A\d{4}\z/)
      expect(CustomPasswordsMailer).to have_received(:with).with(user: user, purpose: :token)
      expect(redis { |redis| redis.ttl("patchwork:otp:code:token:#{user.id}") }).to be_between(1, 24 * 60 * 60)
    end

    it "sends nothing for an unknown token" do
      get "/api/v1/custom_passwords/request_otp", params: { id: "bad_token" }

      expect(response).to have_http_status(:not_found)
      expect(mail).not_to have_received(:deliver_later)
    end
  end

  describe "POST /api/v1/custom_passwords/change_password" do
    def change(headers: self.headers, **params)
      post "/api/v1/custom_passwords/change_password", headers: headers,
        params: { current_password: old_password, password: "newpassword1", password_confirmation: "newpassword1" }.merge(params)
    end

    it "allows an authenticated user to change their password" do
      change

      expect(response).to have_http_status(:ok)
      expect_password("newpassword1")
    end

    it "allows it with two-factor sign-in, and while a reset is open" do
      secret = User.generate_otp_secret
      user.update!(otp_required_for_login: true, otp_secret: secret)
      request_reset
      change

      expect(response).to have_http_status(:ok)
      expect_password("newpassword1")
      expect(user.otp_secret).to eq(secret)
    end

    it "keeps the password when the current one is wrong or a field is missing" do
      [ { current_password: "wrong" }, { password: "" }, { password_confirmation: "" } ].each do |params|
        change(**params)
        expect(response).to have_http_status(:unprocessable_entity)
      end
      expect_password(old_password)
    end

    it "rejects a request without a token" do
      user
      change(headers: {})

      expect(response).to have_http_status(:unauthorized)
      expect_password(old_password)
    end
  end

  describe "POST /api/v1/custom_passwords/change_email" do
    let(:new_email) { "changed#{SecureRandom.hex(4)}@example.com" }

    def change(headers: self.headers, **params)
      post "/api/v1/custom_passwords/change_email", headers: headers, params: { email: new_email, current_password: old_password }.merge(params)
    end

    it "allows an authenticated user to change their email" do
      old_email = user.email
      change

      expect(response).to have_http_status(:ok)
      # The new address counts only once its owner has entered the code.
      expect(user.reload).to have_attributes(email: old_email, unconfirmed_email: new_email)
      expect(CustomPasswordsMailer).to have_received(:with).with(user: user, purpose: :token)
      expect(token.reload).to be_revoked
      expect(mail).to have_received(:deliver_later).once

      post "/api/v1/custom_passwords/verify_otp",
        params: { id: response.parsed_body.dig("message", "access_token"), otp_secret: mailed_code(user, "token"), is_change_email: true }

      expect(response).to have_http_status(:ok)
      expect(user.reload).to have_attributes(email: new_email, unconfirmed_email: nil)
    end

    it "keeps the email when the request is invalid" do
      taken = Fabricate(:user).email
      old_email = user.email

      [ { current_password: "wrong" }, { current_password: "" }, { email: "" }, { email: "no-address" }, { email: taken } ].each do |params|
        change(**params)
        expect(response).to have_http_status(:unprocessable_entity), "#{params}: #{response.status}"
      end
      expect(user.reload).to have_attributes(email: old_email, unconfirmed_email: nil)
      expect(mail).not_to have_received(:deliver_later)
    end

    it "rejects a request without a token" do
      change(headers: {})

      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe "POST /api/v1/custom_passwords/bristol_cable_sign_in" do
    let(:params) { { username: "bc_#{SecureRandom.hex(4)}", email: "bc_#{SecureRandom.hex(4)}@example.com", password: "a long password" } }

    it "creates the account and returns its token" do
      post "/api/v1/custom_passwords/bristol_cable_sign_in", params: params

      expect(response).to have_http_status(:ok)
      created = User.find_by!(email: params[:email])
      expect(created.account.username).to eq(params[:username])
      expect(Doorkeeper::AccessToken.find_by(token: response.parsed_body["access_token"]).resource_owner_id).to eq(created.id)
    end

    it "rejects a username or email that is taken" do
      [ { username: user.account.username }, { email: user.email } ].each do |taken|
        expect { post "/api/v1/custom_passwords/bristol_cable_sign_in", params: params.merge(taken) }.not_to change(User, :count)
        expect(response).to have_http_status(:unprocessable_entity)
      end
    end
  end
end
