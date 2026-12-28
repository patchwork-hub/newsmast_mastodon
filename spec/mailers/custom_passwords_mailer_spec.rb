# frozen_string_literal: true

require "rails_helper"

RSpec.describe CustomPasswordsMailer, type: :mailer do
  context "without a host" do
    let(:user) { instance_double("User", email: "user@example.org") }
    let(:mailer) { described_class.new }

    def codes(code)
      stub_const("NewsmastMastodon::OtpGuard", Class.new).tap do |guard|
        guard.define_method(:initialize) { |_user| }
        guard.define_method(:code) { |purpose| code if purpose == :reset }
      end
      allow(mailer).to receive(:params).and_return({ user: user, purpose: :reset })
    end

    it "sends OTP verification email with correct subject" do
      codes("1234")
      expect(mailer).to receive(:mail).with(hash_including(subject: "OTP verification code")).and_return(Mail::Message.new)

      mailer.reset_password_confirmation
    end

    it "addresses the recipient" do
      codes("1234")
      expect(mailer).to receive(:mail).with(hash_including(to: "user@example.org")).and_return(Mail::Message.new)

      mailer.reset_password_confirmation
    end

    it "sends nothing when the code has expired" do
      codes(nil)
      expect(mailer).not_to receive(:mail)

      mailer.reset_password_confirmation
    end
  end

  it "includes the OTP code in the body, and not the two-factor secret" do
    require_host!
    secret = User.generate_otp_secret
    user = Fabricate(:user, otp_required_for_login: true, otp_secret: secret)
    code = NewsmastMastodon::OtpGuard.new(user).new_code!(:reset)

    body = described_class.with(user: user, purpose: :reset).reset_password_confirmation.body.encoded

    expect(body).to include(code)
    expect(body).not_to include(secret)
  end
end
