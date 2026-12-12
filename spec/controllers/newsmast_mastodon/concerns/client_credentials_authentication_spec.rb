# frozen_string_literal: true

require "rails_helper"

RSpec.describe NewsmastMastodon::Concerns::ClientCredentialsAuthentication do
  subject(:controller) do
    Class.new do
      include NewsmastMastodon::Concerns::ClientCredentialsAuthentication
      attr_accessor :params, :rendered

      def render_error(key, status)
        self.rendered = [ key, status ]
      end
    end.new
  end

  let(:user_class) { Class.new { attr_accessor :account, :functional; def functional? = functional } }
  let(:owner) { user_class.new.tap { |u| u.account = :owner_account; u.functional = true } }
  let(:application) { double("Application", secret: "s3cret", owner: owner) }
  let(:application_class) { double("Doorkeeper::Application") }

  before do
    stub_const("User", user_class)
    stub_const("Doorkeeper::Application", application_class)
    allow(application_class).to receive(:find_by).and_return(nil)
    allow(application_class).to receive(:find_by).with(uid: "app-id").and_return(application)
  end

  def authenticate(client_id: "app-id", client_secret: "s3cret")
    controller.params = { client_id: client_id, client_secret: client_secret }
    controller.send(:authenticate_client_owner!)
    controller.instance_variable_get(:@client_owner_account)
  end

  it "sets the owner's account for valid credentials of an owned app" do
    expect(authenticate).to eq(:owner_account)
    expect(controller.rendered).to be_nil
  end

  it "rejects missing credentials with 400" do
    authenticate(client_secret: "")

    expect(controller.rendered).to eq([ "api.client_credentials.errors.missing", :bad_request ])
  end

  it "rejects an unknown client or wrong secret with 401" do
    authenticate(client_id: "other")
    expect(controller.rendered).to eq([ "api.client_credentials.errors.invalid", :unauthorized ])

    authenticate(client_secret: "wrong")
    expect(controller.rendered).to eq([ "api.client_credentials.errors.invalid", :unauthorized ])
  end

  it "rejects an app without an owner with 403" do
    allow(application).to receive(:owner).and_return(nil)

    expect(authenticate).to be_nil
    expect(controller.rendered).to eq([ "api.client_credentials.errors.owner_not_permitted", :forbidden ])
  end

  it "rejects an app whose owner is not functional with 403" do
    owner.functional = false

    expect(authenticate).to be_nil
    expect(controller.rendered).to eq([ "api.client_credentials.errors.owner_not_permitted", :forbidden ])
  end
end
