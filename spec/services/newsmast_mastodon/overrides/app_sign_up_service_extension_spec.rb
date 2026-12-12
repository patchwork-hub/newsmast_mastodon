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
  end
end
