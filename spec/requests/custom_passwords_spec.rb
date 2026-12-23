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

  # A user who asked for a reset and got the code by mail.
  def request_reset(sent_at: Time.now.utc)
    user.update!(reset_password_token: "reset-#{SecureRandom.hex(8)}", reset_password_sent_at: sent_at, otp_secret: "4321")
    user.reset_password_token
  end

  def expect_password(password)
    expect(user.reload.valid_password?(password)).to be(true)
  end

  describe "POST /api/v1/custom_passwords" do
    it "initiates a password reset and returns success" do
      post "/api/v1/custom_passwords", params: { email: user.email }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["reset_password_token"]).to eq(user.reload.reset_password_token).and be_present
      expect(user.otp_secret).to match(/\A\d{4}\z/)
      expect(CustomPasswordsMailer).to have_received(:with).with(user: user)
      expect(mail).to have_received(:deliver_later).once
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
      expect(user.reload.otp_secret).to be_nil
    end

    it "returns an error for an invalid OTP" do
      post "/api/v1/custom_passwords/verify_otp", params: { id: request_reset, otp_secret: "0000", is_reset_password: true }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(user.reload.otp_secret).to eq("4321")
    end

    it "returns an error for an expired OTP" do
      post "/api/v1/custom_passwords/verify_otp", params: { id: request_reset(sent_at: 31.minutes.ago), otp_secret: "4321", is_reset_password: true }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(user.reload.otp_secret).to eq("4321")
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

    it "keeps the password until the OTP is verified" do
      change(request_reset)

      expect(response).to have_http_status(:unprocessable_entity)
      expect_password(old_password)
    end

    it "keeps the password when the confirmation differs" do
      id = request_reset
      user.update!(otp_secret: nil)
      change(id, confirmation: "something else")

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
      user.update!(otp_secret: "previous")

      get "/api/v1/custom_passwords/request_otp", params: { id: id }

      expect(response).to have_http_status(:ok)
      expect(user.reload.otp_secret).to match(/\A\d{4}\z/)
      expect(mail).to have_received(:deliver_later).once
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
      expect(user.reload).to have_attributes(email: old_email, unconfirmed_email: new_email, otp_secret: match(/\A\d{4}\z/))
      expect(token.reload).to be_revoked
      expect(mail).to have_received(:deliver_later).once

      post "/api/v1/custom_passwords/verify_otp",
        params: { id: response.parsed_body.dig("message", "access_token"), otp_secret: user.otp_secret, is_change_email: true }

      expect(response).to have_http_status(:ok)
      expect(user.reload).to have_attributes(email: new_email, unconfirmed_email: nil, otp_secret: nil)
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
