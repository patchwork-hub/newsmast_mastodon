# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Mastodon 4.7.10 host protections", type: :request, host_app: true do
  it "keeps legacy deck redirects on the local host" do
    redirector = PermalinkRedirector.new("/deck//example.org/path.json")
    expect(redirector.redirect_uri).to eq("/example.org/path.json")
    expect(redirector.redirect_path).to eq("/example.org/path.json")
  end

  it "matches email blocks across Unicode and ASCII domain forms" do
    CanonicalEmailBlock.create!(email: "member@bücher.example")
    expect(CanonicalEmailBlock.block?("member@xn--bcher-kva.example")).to be(true)
  end

  it "returns 404 for the disabled profile directory" do
    Setting.profile_directory = false
    get "/directory", as: :json
    expect(request.path_parameters[:controller]).to eq("directory")
    expect(response).to have_http_status(:not_found)
  end

  %w[ldap pam].each do |provider|
    it "requires the second factor for a WebAuthn-only #{provider} account" do
      require "devise/strategies/two_factor_#{provider}_authenticatable"

      strategy_class = Warden::Strategies["two_factor_#{provider}_authenticatable".to_sym]
      expect(strategy_class).to be < Devise::Strategies::Authenticatable
      strategy = strategy_class.new(Rack::MockRequest.env_for("/users/sign_in"), :user)
      user = instance_double(User, two_factor_enabled?: true, otp_required_for_login?: false)
      backend = double("directory", "authenticate_with_#{provider}" => user)
      allow(strategy).to receive(:mapping).and_return(double(to: backend))

      strategy.authenticate!
      expect(strategy.result).to eq(:failure)
    end
  end
end
