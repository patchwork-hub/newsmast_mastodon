# frozen_string_literal: true

require "rails_helper"

RSpec.describe NewsmastMastodon::Camfed::AccountProvisioner do
  it "creates once per Cognito sub and returns the existing account unchanged" do
    require_host!
    app = Fabricate(:application, name: "CAMA provisioning spec", scopes: "read write follow push", confidential: false)
    stub_const("ENV", ENV.to_hash.merge(
      "COGNITO_REGION" => "us-east-1",
      "COGNITO_USER_POOL_ID" => "test-pool",
      "COGNITO_APP_CLIENT_IDS" => "test-client",
      "CAMFED_OAUTH_APP_ID" => app.id.to_s,
      "CAMFED_PLACEHOLDER_EMAIL_DOMAIN" => "maildrop.example",
      "ALLOWED_SIGNUP_EMAIL_DOMAIN" => "allowed.example"
    ))
    sub = SecureRandom.uuid
    username = "cama_#{SecureRandom.hex(4)}"

    user, created = described_class.new.find_or_create!(
      sub: sub,
      username: username,
      email: "member@example.org",
      email_verified: true,
      display_name: "CAMA member"
    )
    existing_user, created_again = described_class.new.find_or_create!(
      sub: sub,
      username: "invalid username",
      email: "different@example.org",
      email_verified: true
    )

    expect(created).to be(true)
    expect(created_again).to be(false)
    expect(existing_user).to eq(user)
    expect(user.account.username).to eq(username)
    expect(user.reload.role_id).to be_nil
    expect(user.account.fields).to contain_exactly(have_attributes(name: "Status", value: "Pending"))
    expect(user).to be_approved
    expect(user).to be_confirmed
    expect(Identity.find_by!(provider: "openid_connect", uid: sub).user).to eq(user)
  end

  describe "verified email allocation" do
    subject(:provisioner) { described_class.new }

    before do
      stub_const("User", Class.new do
        def self.exists?(*); end
        def self.where(*); end
      end)
      allow(provisioner).to receive(:advisory_lock!)
    end

    it "preserves an unused plus address from Cognito" do
      allow(User).to receive(:exists?).with(email: "userabc+test@gmail.com").and_return(false)

      expect(provisioner.send(:available_verified_email, "userabc+test@gmail.com")).to eq("userabc+test@gmail.com")
    end

    it "allocates an unused Gmail alias without adding a second plus sign" do
      allow(User).to receive(:exists?).with(email: "userabc+test@gmail.com").and_return(true)
      aliases = double(pluck: [ "userabc+n1@gmail.com", "userabc+n2@gmail.com" ])
      allow(User).to receive(:where).with("email LIKE ?", "userabc+n%@gmail.com").and_return(aliases)

      expect(provisioner.send(:available_verified_email, " UserABC+Test@Gmail.com ")).to eq("userabc+n3@gmail.com")
    end

    it "does not generate an alias for a domain without known plus-address support" do
      expect(provisioner.send(:available_verified_email, "userabc@example.org")).to eq("userabc@example.org")
    end
  end

  describe "#set_role!" do
    subject(:provisioner) { described_class.new }

    let(:sub) { SecureRandom.uuid }
    let(:field_class) { Struct.new(:name, :value) }
    let(:website) { field_class.new("Website", "https://example.com") }
    let(:pending_badge) { field_class.new("Status", "Pending") }
    let(:fields) { [ website ] }
    let(:account) { double("Account", id: 42, fields: fields) }
    let(:user) { double("User", account: account) }
    let(:update_service) { double("UpdateAccountService", call: true) }
    let(:distribution_worker) { Class.new { def self.perform_in(*); end } }

    before do
      allow(provisioner).to receive(:find_user!).with(sub).and_return(user)
      allow(account).to receive(:with_lock).and_yield
      stub_const("UpdateAccountService", Class.new) unless defined?(UpdateAccountService)
      stub_const("ActivityPub::UpdateDistributionWorker", distribution_worker)
      stub_const("ActivityPub::UpdateDistributionWorker::DEBOUNCE_DELAY", 5)
      allow(UpdateAccountService).to receive(:new).and_return(update_service)
      allow(distribution_worker).to receive(:perform_in)
    end

    it "adds the pending badge without assigning a role or replacing other fields" do
      provisioner.set_role!(sub, "pending")

      expect(update_service).to have_received(:call).with(
        account,
        { fields_attributes: [ { name: "Website", value: "https://example.com" }, { name: "Status", value: "Pending" } ] },
        raise_error: true
      )
      expect(distribution_worker).to have_received(:perform_in).with(5, 42)
    end

    context "when a pending badge is already present" do
      let(:fields) { [ website, pending_badge ] }

      it "does not add another badge" do
        provisioner.set_role!(sub, "pending")

        expect(update_service).not_to have_received(:call)
        expect(distribution_worker).not_to have_received(:perform_in)
      end

      it "removes the badge on approval without changing the role by default" do
        allow(NewsmastMastodon::Camfed::Config).to receive(:member_role_name).and_return("")

        provisioner.set_role!(sub, "member")

        expect(update_service).to have_received(:call).with(
          account,
          { fields_attributes: [ { name: "Website", value: "https://example.com" } ] },
          raise_error: true
        )
      end
    end
  end
end
