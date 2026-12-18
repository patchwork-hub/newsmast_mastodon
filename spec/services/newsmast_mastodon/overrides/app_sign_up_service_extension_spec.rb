# frozen_string_literal: true

require "rails_helper"

RSpec.describe NewsmastMastodon::Overrides::AppSignUpServiceExtension do
  subject(:service) do
    Class.new do
      prepend NewsmastMastodon::Overrides::AppSignUpServiceExtension

      def user_params = @params.slice(:email, :password)
      def account_params = @params.slice(:username)
      def invite_request_params = { text: @params[:reason] }
    end.new
  end

  describe "#create_user!" do
    let(:user) { double(skip_confirmation!: true) }
    let(:user_class) { class_double("User", create!: user) }

    before do
      stub_const("User", user_class)
      allow(service).to receive(:is_non_channel?).and_return(true)
      service.instance_variable_set(:@params, { email: "a@example.org", password: "Password123!", username: "alice" })
      service.instance_variable_set(:@app, double)
      service.instance_variable_set(:@remote_ip, "127.0.0.1")
    end

    it "records the sign-in so the new user's home feed is populated" do
      service.send(:create_user!, nil)

      expect(user_class).to have_received(:create!) do |attrs|
        expect(attrs[:current_sign_in_at]).to be_within(5.seconds).of(Time.now.utc)
        expect(attrs[:last_sign_in_at]).to eq(attrs[:current_sign_in_at])
      end
    end

    context "with brand account owner params" do
      let(:account) { double("Account") }
      let(:user) { double(skip_confirmation!: true, account: account) }
      let(:ownership_service) { instance_double(NewsmastMastodon::AccountOwnershipService, call: nil) }

      before do
        allow(NewsmastMastodon::AccountOwnershipService).to receive(:new).and_return(ownership_service)
        allow(ENV).to receive(:fetch).and_call_original
        service.instance_variable_set(:@params, { email: "a@example.org", password: "Password123!", username: "adidas",
                                                  first_name: "Jane", last_name: "Doe", authenticated_owner: "true" })
      end

      it "records the owner of the new account when enabled" do
        allow(ENV).to receive(:fetch).with("BRAND_ACCOUNT_OWNERSHIP_ENABLED", "false").and_return("true")

        service.send(:create_user!, nil)

        expect(ownership_service).to have_received(:call)
          .with(account, { first_name: "Jane", last_name: "Doe", authenticated_owner: true })
      end

      it "ignores owner params when disabled" do
        allow(ENV).to receive(:fetch).with("BRAND_ACCOUNT_OWNERSHIP_ENABLED", "false").and_return("false")

        service.send(:create_user!, nil)

        expect(ownership_service).not_to have_received(:call)
      end
    end
  end
end
