# frozen_string_literal: true

# Needs a Mastodon host: standalone, these examples are pending.
require "rails_helper"
require "httparty"

RSpec::Matchers.define_negated_matcher :not_have_enqueued_mail, :have_enqueued_mail

RSpec.describe "CustomPasswords", type: :request do
  include ActiveSupport::Testing::TimeHelpers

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

  around do |example|
    adapter = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :test
    example.run
  ensure
    ActiveJob::Base.queue_adapter = adapter
  end

  # purpose: "reset", or "token" for a sign-up.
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

  # What counts for a day has run out, and what counts for longer hasn't.
  def next_day
    redis { |redis| redis.keys("patchwork:otp:attempts:*").each { |key| redis.del(key) if redis.ttl(key) <= 24 * 60 * 60 } }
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

    # The app would be signed in right after the reset, without the second factor.
    { "an authenticator app" => ->(user) { user.update!(otp_required_for_login: true, otp_secret: User.generate_otp_secret) },
      "a security key" => ->(user) { Fabricate(:webauthn_credential, user_id: user.id, external_id: SecureRandom.hex(8), public_key: SecureRandom.hex(8), nickname: "key", sign_count: 0) } }.each do |factor, enable|
      it "mails Mastodon's own link instead of a code to a user with #{factor}" do
        enable.call(user)
        secret = user.reload.otp_secret

        expect { post "/api/v1/custom_passwords", params: { email: user.email } }.to have_enqueued_mail(UserMailer, :reset_password_instructions).once
        # The same answer as for everyone, so it doesn't tell who has two-factor sign-in.
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to eq("reset_password_token" => user.reload.reset_password_token)
        expect(user.reset_password_token).to be_present
        expect(user.otp_secret).to eq(secret)
        expect(mailed_code(user, "reset")).to be_nil
        expect(mail).not_to have_received(:deliver_later)
      end
    end

    it "mails the link when the attempts are used up, so that nobody can be locked out" do
      id = request_reset
      10.times { verify(id, "0000") }

      expect { post "/api/v1/custom_passwords", params: { email: user.email } }.to have_enqueued_mail(UserMailer, :reset_password_instructions).once
      expect(response).to have_http_status(:ok)
      expect(mail).not_to have_received(:deliver_later)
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

    it "refuses even the right OTP after ten attempts, also for a new reset" do
      id = request_reset
      10.times { verify(id, "0000", is_reset_password: true) }
      expect(response).to have_http_status(:unprocessable_entity)

      verify(id, is_reset_password: true)
      expect(response).to have_http_status(:too_many_requests)

      verify(request_reset, is_reset_password: true)
      expect(response).to have_http_status(:too_many_requests)
    end

    it "gives new attempts after 24 hours" do
      verify(request_reset, "0000", is_reset_password: true)

      redis do |redis|
        # of the user, of the address, and of the user for 30 days
        expect(redis.keys("patchwork:otp:attempts:*").map { |key| redis.ttl(key) })
          .to contain_exactly(be_between(1, 24 * 60 * 60), be_between(1, 24 * 60 * 60), be > 24 * 60 * 60)
      end
    end

    it "gives only 20 attempts in 30 days for the resets of a user" do
      id = request_reset
      10.times { verify(id, "0000") }
      next_day
      10.times { verify(id, "0000") }
      expect(response).to have_http_status(:unprocessable_entity)
      next_day

      verify(id)
      expect(response).to have_http_status(:too_many_requests)
      key = redis { |redis| redis.keys("patchwork:otp:attempts:*").find { |name| redis.ttl(name) > 24 * 60 * 60 } }
      expect(redis { |redis| redis.ttl(key) }).to be_between(29 * 24 * 60 * 60, 30 * 24 * 60 * 60)
    end

    it "gives no access to a user who turned on two-factor sign-in after the code was sent" do
      id = request_reset
      user.update!(otp_required_for_login: true, otp_secret: User.generate_otp_secret)

      expect { verify(id, is_reset_password: true) }.not_to change(Doorkeeper::AccessToken, :count)
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).not_to include("access_token")
      patch "/api/v1/custom_passwords/#{id}", params: { password: "newpassword1", password_confirmation: "newpassword1" }
      expect_password(old_password)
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

    it "leaves the approval of an account to the moderators when its password is reset" do
      { confirmed: { confirmed_at: 1.day.ago, confirmation_sent_at: 2.days.ago }, unconfirmed: { confirmed_at: nil, confirmation_sent_at: 1.day.ago } }.each do |state, attributes|
        pending_user = Fabricate(:user)
        pending_user.update_columns(approved: false, **attributes)

        verify(request_reset(pending_user), is_reset_password: true)
        expect(response).to have_http_status(:ok), "#{state}: #{response.status}"
        expect(pending_user.reload).not_to be_approved, state.to_s
        expect(pending_user).to be_confirmed
      end
    end

    it "leaves a confirmed user as they are when the password is reset" do
      user.account.update!(discoverable: true)
      user.update_columns(confirmed_at: 1.year.ago, confirmation_sent_at: 1.year.ago)

      expect { verify(request_reset, is_reset_password: true) }.not_to have_enqueued_mail(UserMailer, :welcome)
      expect(user.account.reload.discoverable).to be(true)
    end

    it "confirms an approved user who resets the password before entering the code of the sign-up" do
      user.update_columns(confirmed_at: nil, confirmation_sent_at: 3.days.ago)

      expect { verify(request_reset, is_reset_password: true) }.to have_enqueued_mail(UserMailer, :welcome).once
      expect(user.reload).to be_confirmed
    end

    it "doesn't approve a confirmed account that is waiting for a moderator with an access token either" do
      set_code(user, "token", "4321")
      user.update_columns(approved: false, confirmed_at: 1.day.ago, confirmation_sent_at: 2.days.ago)
      verify(token.token)

      expect(user.reload).not_to be_approved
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

    # Signs up as the apps do, and returns the new user and the access token.
    def sign_up
      # Rack::Attack can retain a temporary cache after Rails.cache is restored.
      Rack::Attack.reset!
      app_token = Fabricate(:accessible_access_token, resource_owner_id: nil, application: client_app, scopes: "read write")
      post "/api/v1/accounts", headers: { "Authorization" => "Bearer #{app_token.token}" },
        params: { username: "new_#{SecureRandom.hex(4)}", email: "new@example.com", password: "a long password", agreement: "true" }
      expect(response).to have_http_status(:ok), response.body
      [ User.find_by!(email: "new@example.com"), response.parsed_body["access_token"] ]
    end

    def own_account(access_token)
      get "/api/v1/accounts/verify_credentials", headers: { "Authorization" => "Bearer #{access_token}" }
      response
    end

    it "confirms a sign-up through the API with the code from the mail" do
      Setting.registrations_mode = "open"
      created, access_token = sign_up
      expect(created).to have_attributes(confirmed_at: nil, otp_secret: nil)
      expect(CustomPasswordsMailer).to have_received(:with).with(user: created, purpose: :token)

      expect { verify(access_token, mailed_code(created, "token"), is_reset_password: false) }.to have_enqueued_mail(UserMailer, :welcome).once
      expect(response).to have_http_status(:ok)
      expect(created.reload).to be_confirmed.and be_approved
      expect(created).to have_attributes(confirmation_token: nil, confirmation_sent_at: nil)
      expect(created.account.discoverable).to be(false)
      expect(own_account(response.parsed_body.dig("message", "access_token"))).to have_http_status(:ok)
    end

    def mobile_policy(enabled: "true", ids: client_app.id.to_s, attestation: nil)
      stub_const("ENV", ENV.to_hash.merge(
        "MOBILE_SIGNUP_AUTO_APPROVAL_ENABLED" => enabled,
        "MOBILE_SIGNUP_TRUSTED_APPLICATION_IDS" => ids,
        "MOBILE_SIGNUP_REQUIRE_ATTESTATION" => attestation
      ).compact)
    end

    %i[unset disabled malformed_flag unlisted empty malformed trailing invalid_id attestation].each do |reason|
      it "keeps signup pending with #{reason} mobile policy" do
        Setting.registrations_mode = "approved"
        id = client_app.id
        mobile_policy(**{
          unset: { enabled: nil, ids: nil }, disabled: { enabled: "false" }, malformed_flag: { enabled: "yes" },
          unlisted: { ids: (id + 1).to_s }, empty: { ids: "" }, malformed: { ids: "#{id},bad" },
          trailing: { ids: "#{id}," }, invalid_id: { ids: "0,#{id}" }, attestation: { attestation: "true" }
        }.fetch(reason))
        created, access_token = sign_up
        code = mailed_code(created, "token")
        verify(access_token, code)
        expect(response).to have_http_status(:ok)
        expect(created.reload).to be_confirmed
        expect(created).not_to be_approved
        expect(own_account(access_token)).to have_http_status(:forbidden)

        mobile_policy
        verify(access_token, code)
        expect(response).to have_http_status(:unprocessable_entity)
        expect(created.reload).not_to be_approved
      end
    end

    it "never approves a trusted signup with a wrong or expired code" do
      Setting.registrations_mode = "approved"
      mobile_policy
      created, access_token = sign_up
      code = mailed_code(created, "token")
      verify(access_token, "invalid")
      expect(response).to have_http_status(:unprocessable_entity)
      redis { |store| store.del("patchwork:otp:code:token:#{created.id}") }
      verify(access_token, code)
      expect(response).to have_http_status(:unprocessable_entity)
      expect(created.reload).not_to be_approved
      expect(own_account(access_token)).to have_http_status(:forbidden)
    end

    it "leaves a disabled user pending even on a trusted application" do
      Setting.registrations_mode = "approved"
      mobile_policy
      created, access_token = sign_up
      created.update_column(:disabled, true)
      verify(access_token, mailed_code(created, "token"))
      expect(created.reload).not_to be_approved
      expect(own_account(access_token)).to have_http_status(:forbidden)
    end

    %i[ip username].each do |rule|
      it "respects the #{rule} moderation hold for trusted signup" do
        Setting.registrations_mode = "approved"
        mobile_policy
        created, access_token = sign_up
        if rule == :ip
          created.update_column(:sign_up_ip, "192.0.2.12")
          IpBlock.create!(ip: "192.0.2.12", severity: :sign_up_requires_approval)
        else
          UsernameBlock.create!(username: created.account.username, exact: true, allow_with_approval: true)
        end

        verify(access_token, mailed_code(created, "token"))
        expect(response).to have_http_status(:ok)
        expect(created.reload).to be_confirmed
        expect(created).not_to be_approved
        expect(own_account(access_token)).to have_http_status(:forbidden)
      end
    end

    it "requires an accessible token from the trusted registering application" do
      Setting.registrations_mode = "approved"
      mobile_policy
      created, access_token = sign_up
      Doorkeeper::AccessToken.find_by!(token: access_token).revoke
      verify(access_token, mailed_code(created, "token"))
      expect(response).to have_http_status(:unprocessable_entity)
      expect(created.reload).not_to be_confirmed
      expect(created).not_to be_approved
    end

    it "approves an API sign-up after OTP when web registrations require approval" do
      Setting.registrations_mode = "approved"
      mobile_policy(ids: "999999, #{client_app.id}")
      moderator = Fabricate(:moderator_user)
      moderator.update_columns(approved: true)
      moderator.update!(settings_attributes: { "notification_emails.pending_account" => true })
      created, access_token = sign_up
      expect(created).not_to be_approved
      expect(own_account(access_token)).to have_http_status(:forbidden)

      expect { verify(access_token, mailed_code(created, "token"), is_reset_password: false) }
        .to have_enqueued_mail(UserMailer, :welcome).once.and not_have_enqueued_mail(AdminMailer, :new_pending_account)
      expect(response).to have_http_status(:ok)
      expect(created.reload).to be_confirmed.and be_approved
      expect(own_account(response.parsed_body.dig("message", "access_token"))).to have_http_status(:ok)
    end

    it "keeps a sign-up pending when the token belongs to another application" do
      Setting.registrations_mode = "approved"
      created, = sign_up
      other = Fabricate(:accessible_access_token, resource_owner_id: created.id, application: Fabricate(:application), scopes: "read write")
      mobile_policy(ids: "#{client_app.id},#{other.application_id}")

      verify(other.token, mailed_code(created, "token"), is_reset_password: false)
      expect(response).to have_http_status(:ok)
      expect(created.reload).to be_confirmed
      expect(created).not_to be_approved
      expect(own_account(other.token)).to have_http_status(:forbidden)
    end

    it "keeps a web registration pending after email confirmation" do
      Setting.registrations_mode = "approved"
      stub_const("ENV", ENV.to_hash.except("DEFAULT_EMAIL_NOTIFICATIONS_ENABLED"))
      Fabricate(:moderator_user).update_columns(approved: true)
      user.update_columns(confirmed_at: nil, approved: false, created_by_application_id: nil)
      expect { user.confirm }.not_to have_enqueued_mail(AdminMailer, :new_pending_account)
      expect(user.reload).to be_confirmed
      expect(user).not_to be_approved
    end

    it "leaves a sign-up to the moderators when a rule for its email domain requires their approval" do
      Setting.registrations_mode = "approved"
      mobile_policy
      EmailDomainBlock.create!(domain: "example.com", allow_with_approval: true)
      created, access_token = sign_up

      verify(access_token, mailed_code(created, "token"), is_reset_password: false)
      expect(response).to have_http_status(:ok)
      expect(created.reload).to be_confirmed
      expect(created).not_to be_approved
      expect(own_account(access_token)).to have_http_status(:forbidden)
    end

    it "keeps a confirmed web signup pending even with a later trusted client" do
      Setting.registrations_mode = "approved"
      mobile_policy
      user.update_columns(confirmed_at: nil, approved: false, created_by_application_id: nil)
      user.confirm

      expect(user.reload).to be_confirmed
      expect(user).not_to be_approved
      expect(own_account(token.token)).to have_http_status(:forbidden)
      expect(user.reload).not_to be_approved
    end

    describe "signup decision logging" do
      before { Setting.registrations_mode = "approved" }

      { trusted: "approved", disabled: "pending", oversized_id: "pending", rollback: nil }.each do |policy, decision|
        it "logs only the committed outcome for #{policy}" do
          case policy
          when :disabled then mobile_policy(enabled: "false")
          when :oversized_id then mobile_policy(ids: "#{client_app.id},9223372036854775808")
          else mobile_policy
          end

          created, access_token = sign_up
          lines = []
          allow(Rails.logger).to receive(:info).and_wrap_original do |original, *args, &block|
            lines << args.first if args.first.to_s.start_with?("mobile_signup_auto_approval")
            original.call(*args, &block)
          end

          # Use a joinable transaction inside DatabaseCleaner's non-joinable wrapper.
          ActiveRecord::Base.transaction do
            verify(access_token, mailed_code(created, "token"))
            expect(response).to have_http_status(:ok)
            expect(lines).to be_empty
            raise ActiveRecord::Rollback if policy == :rollback
          end

          expect(lines).to eq(decision ? [ "mobile_signup_auto_approval decision=#{decision}" ] : [])
          expect(created.reload.confirmed?).to eq(policy != :rollback)
          expect(created.approved?).to eq(decision == "approved")
        end
      end
    end

    it "returns an error for an unknown token" do
      post "/api/v1/custom_passwords/verify_otp", params: { id: "bad_token", otp_secret: "4321" }

      expect(response).to have_http_status(:unprocessable_entity)
    end
  end

  it "PUT /api/v1/custom_passwords/:id updates the password after verification" do
    id = request_reset
    verify(id, is_reset_password: true)
    put "/api/v1/custom_passwords/#{id}", params: { password: "newpassword1", password_confirmation: "newpassword1" }

    expect(response).to have_http_status(:ok)
    expect_password("newpassword1")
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

    it "mails a link instead of a code to a user with two-factor sign-in, and gives the new ID" do
      id = request_reset
      user.update!(otp_required_for_login: true, otp_secret: User.generate_otp_secret)
      redis { |redis| redis.del("patchwork:otp:code:reset:#{user.id}") }

      expect { get "/api/v1/custom_passwords/request_otp", params: { id: id } }.to have_enqueued_mail(UserMailer, :reset_password_instructions).once
      expect(response.parsed_body).to eq("access_token" => user.reload.reset_password_token)
      expect(mailed_code(user, "reset")).to be_nil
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

    def confirm(code = mailed_email_code, **params)
      verify(response.parsed_body.dig("message", "access_token"), code, **params)
    end

    def mailed_email_code = NewsmastMastodon::OtpGuard.new(user.reload).code(:email)

    it "allows an authenticated user to change their email" do
      old_email = user.email
      # Mastodon's own notice, which goes to the old address.
      expect { change }.to have_enqueued_mail(UserMailer, :email_changed).with(user).once

      expect(response).to have_http_status(:ok)
      # The new address counts only once its owner has entered the code.
      expect(user.reload).to have_attributes(email: old_email, unconfirmed_email: new_email)
      expect(CustomPasswordsMailer).to have_received(:with).with(user: user, purpose: :email)
      expect(token.reload).to be_revoked
      expect(mail).to have_received(:deliver_later).once

      expect { confirm(is_change_email: true) }.not_to have_enqueued_mail(UserMailer, :email_changed)
      expect(response).to have_http_status(:ok)
      expect(user.reload).to have_attributes(email: new_email, unconfirmed_email: nil)
      expect(user).to be_confirmed
    end

    it "mails the code to the new address, and nothing once that address is another" do
      change
      allow(CustomPasswordsMailer).to receive(:with).and_call_original
      message = -> { CustomPasswordsMailer.with(user: user.reload, purpose: :email).reset_password_confirmation.message }

      expect(message.call.to).to eq([ new_email ])
      expect(message.call.body.encoded).to include(mailed_email_code)
      user.update_columns(unconfirmed_email: "third@example.com")
      expect(message.call).to be_a(ActionMailer::Base::NullMail)
    end

    # Mastodon deletes accounts that stay unconfirmed for a week.
    it "leaves the account confirmed and as it was while the change is open, and afterwards" do
      user.account.update!(discoverable: true)
      user.update_columns(confirmed_at: 1.year.ago, confirmation_sent_at: 1.year.ago)
      change
      expect(user.reload).to be_confirmed
      travel(8.days) { Scheduler::UserCleanupScheduler.new.perform }
      expect(User.exists?(user.id)).to be(true)

      expect { confirm(is_change_email: true) }.not_to have_enqueued_mail(UserMailer, :welcome)
      expect(user.reload).to have_attributes(email: new_email, confirmed_at: be_present)
      expect(user.account.reload.discoverable).to be(true)
    end

    it "accepts only the code that went to the address in question" do
      change
      first = mailed_email_code
      change(headers: { "Authorization" => "Bearer #{response.parsed_body.dig("message", "access_token")}" }, email: "somebody-else@example.com")
      expect(response).to have_http_status(:ok)
      redis { |redis| redis.del("patchwork:otp:code:email:#{user.id}:#{Digest::SHA256.hexdigest("somebody-else@example.com")}") }

      confirm(first, is_change_email: true)
      expect(response).to have_http_status(:unprocessable_entity)
      expect(user.reload.email).not_to eq("somebody-else@example.com")
    end

    it "doesn't take the code of a sign-up, whatever the caller says it is for" do
      set_code(user, "token", "1111")
      change
      id = response.parsed_body.dig("message", "access_token")

      [ {}, { is_change_email: true }, { is_change_email: false } ].each do |params|
        verify(id, "1111", **params)
        expect(response).to have_http_status(:unprocessable_entity)
      end
      expect(user.reload.unconfirmed_email).to eq(new_email)
    end

    it "makes the link of an earlier change on the website useless" do
      user.update_columns(unconfirmed_email: "mine@example.com", confirmation_token: "link", confirmation_sent_at: Time.now.utc)
      change

      expect(User.confirm_by_token("link")).not_to be_persisted
      expect(user.reload.email).not_to eq(new_email)
    end

    it "sends another code to the new address on request" do
      change
      id = response.parsed_body.dig("message", "access_token")
      get "/api/v1/custom_passwords/request_otp", params: { id: id }

      expect(CustomPasswordsMailer).to have_received(:with).with(user: user, purpose: :email).twice
      expect(redis { |redis| redis.ttl(redis.keys("patchwork:otp:code:email:#{user.id}:*").first) }).to be_between(1, 24 * 60 * 60)
    end

    it "doesn't approve an account that is waiting for a moderator" do
      change
      user.update_columns(approved: false)
      confirm(is_change_email: true)

      expect(user.reload).to have_attributes(email: new_email, approved: false)
    end

    it "refuses an address that somebody took in the meantime" do
      change
      old_email = user.email
      Fabricate(:user, email: new_email)
      confirm(is_change_email: true)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(user.reload.email).to eq(old_email)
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
    let(:domain) { "thebristolcable.social" }
    let(:answer) { double("response", code: 204, headers: { "Set-Cookie" => "session" }, parsed_response: nil) }

    before do
      allow(ENV).to receive(:fetch).and_call_original
      allow(ENV).to receive(:fetch).with("LOCAL_DOMAIN", nil).and_return(domain)
      allow(HTTParty).to receive(:post).and_return(answer)
    end

    def expect_no_account(status)
      counts = -> { [ User.count, Account.count, Doorkeeper::AccessToken.count ] }
      expect { yield }.not_to change(&counts)
      expect(response).to have_http_status(status)
      expect(response.body).not_to include("access_token")
    end

    it "creates the account and returns its token" do
      post "/api/v1/custom_passwords/bristol_cable_sign_in", params: params

      expect(response).to have_http_status(:ok)
      expect(HTTParty).to have_received(:post).with("https://membership.thebristolcable.org/api/1.0/auth/login",
        hash_including(body: { email: params[:email], password: params[:password] }.to_json)).once
      created = User.find_by!(email: params[:email])
      expect(created).to be_confirmed.and be_approved
      expect(created.account.username).to eq(params[:username])
      expect(Doorkeeper::AccessToken.find_by(token: response.parsed_body["access_token"]).resource_owner_id).to eq(created.id)
    end

    it "rejects a username or email that is taken" do
      [ { username: user.account.username }, { email: user.email } ].each do |taken|
        expect_no_account(:unprocessable_entity) { post "/api/v1/custom_passwords/bristol_cable_sign_in", params: params.merge(taken) }
      end
    end

    it "leaves no account behind when a value isn't valid" do
      [ { username: "not a name" }, { username: "" }, { password: "short" } ].each do |invalid|
        expect_no_account(:unprocessable_entity) { post "/api/v1/custom_passwords/bristol_cable_sign_in", params: params.merge(invalid) }
      end
    end

    it "creates nothing when the Bristol Cable doesn't know the member" do
      allow(HTTParty).to receive(:post).and_return(double("response", code: 401))
      expect_no_account(:unauthorized) { post "/api/v1/custom_passwords/bristol_cable_sign_in", params: params }
    end

    it "creates nothing when the Bristol Cable can't be asked" do
      allow(HTTParty).to receive(:post).and_raise(Errno::ECONNREFUSED)
      expect_no_account(:unauthorized) { post "/api/v1/custom_passwords/bristol_cable_sign_in", params: params }
    end

    context "on another server" do
      let(:domain) { "mastodon.example" }

      it "doesn't exist" do
        expect_no_account(:not_found) { post "/api/v1/custom_passwords/bristol_cable_sign_in", params: params }
        expect(HTTParty).not_to have_received(:post)
      end
    end
  end
end
