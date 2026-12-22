# frozen_string_literal: true

require "rails_helper"

# config/initializers/prepend_concerns.rb adds these two only when a Cognito
# issuer is configured, so they are tried here on classes of their own.
RSpec.describe "Signing in and out with Cognito" do
  describe NewsmastMastodon::Concerns::CamfedCognitoLogout do
    let(:controller) do
      Class.new do
        def after_sign_out_path_for(_scope) = "/mastodon"
        prepend NewsmastMastodon::Concerns::CamfedCognitoLogout
      end.new
    end

    it "signs out of Cognito too, only when that is turned on" do
      allow(NewsmastMastodon::Camfed::Config).to receive(:web_logout_enabled?).and_return(true, false)

      expect(controller.after_sign_out_path_for(:user)).to eq("/auth/cognito/logout")
      expect(controller.after_sign_out_path_for(:user)).to eq("/mastodon")
    end

    it "extends a method that Mastodon still has" do
      require_host!
      expect(Auth::SessionsController.method_defined?(:after_sign_out_path_for) || Auth::SessionsController.private_method_defined?(:after_sign_out_path_for)).to be(true)
    end
  end

  describe NewsmastMastodon::Concerns::CamfedOmniauthCallbacksExtension do
    let(:controller) do
      Class.new do
        include ActiveSupport::Rescuable
        prepend NewsmastMastodon::Concerns::CamfedOmniauthCallbacksExtension

        attr_reader :location

        def flash = @flash ||= {}
        def new_user_session_url = "/auth/sign_in"
        def redirect_to(url) = @location = url
      end.new
    end

    { UsernameTaken: /already in use/, UsernameInvalid: /not valid/, NotConfigured: /temporarily unavailable/ }.each do |error, message|
      it "sends a member back to the sign-in page after #{error}" do
        controller.rescue_with_handler(NewsmastMastodon::Camfed::AccountProvisioner.const_get(error).new)

        expect(controller.location).to eq("/auth/sign_in")
        expect(controller.flash[:alert]).to match(message)
      end
    end

    it "does not hide other errors" do
      expect(controller.rescue_with_handler(RuntimeError.new)).to be_nil
    end
  end
end
