# frozen_string_literal: true

require "rails_helper"

RSpec.describe NewsmastMastodon::Camfed::AccountProvisioner do
  it "refuses to create an account when the Pending role is missing" do
    require_host!
    app = Fabricate(:application, scopes: "read write follow push", confidential: false)
    stub_const("ENV", ENV.to_hash.merge(
      "COGNITO_REGION" => "us-east-1",
      "COGNITO_USER_POOL_ID" => "test-pool",
      "COGNITO_APP_CLIENT_IDS" => "test-client",
      "CAMFED_OAUTH_APP_ID" => app.id.to_s,
      "CAMFED_PLACEHOLDER_EMAIL_DOMAIN" => "maildrop.example",
      "CAMFED_PENDING_ROLE" => "Missing role #{SecureRandom.hex(4)}"
    ))

    username = "cama_#{SecureRandom.hex(4)}"

    expect { described_class.new.find_or_create!(sub: SecureRandom.uuid, username: username) }
      .to raise_error(described_class::NotConfigured, /Pending role/)
    expect(Account.find_local(username)).to be_nil
  end

  it "creates once per Cognito sub and returns the existing account unchanged" do
    require_host!
    app = Fabricate(:application, name: "CAMA provisioning spec", scopes: "read write follow push", confidential: false)
    pending_role = Fabricate(:user_role, name: "CAMA Pending #{SecureRandom.hex(4)}", position: 1)
    stub_const("ENV", ENV.to_hash.merge(
      "COGNITO_REGION" => "us-east-1",
      "COGNITO_USER_POOL_ID" => "test-pool",
      "COGNITO_APP_CLIENT_IDS" => "test-client",
      "CAMFED_OAUTH_APP_ID" => app.id.to_s,
      "CAMFED_PLACEHOLDER_EMAIL_DOMAIN" => "maildrop.example",
      "ALLOWED_SIGNUP_EMAIL_DOMAIN" => "allowed.example",
      "CAMFED_PENDING_ROLE" => pending_role.name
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
    expect(user.reload.role_id).to eq(pending_role.id)
    expect(user.account.fields).to be_empty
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

    it "allocates aliases for any email domain" do
      allow(User).to receive(:exists?).with(email: "member@example.org").and_return(true)
      allow(User).to receive(:where).with("email LIKE ?", "member+n%@example.org").and_return(double(pluck: []))

      expect(provisioner.send(:available_verified_email, "Member@Example.org")).to eq("member+n1@example.org")
    end

    it "escapes LIKE wildcards in the mailbox" do
      allow(User).to receive(:exists?).with(email: "a_b%c@example.org").and_return(true)
      allow(User).to receive(:where).with("email LIKE ?", "a\\_b\\%c+n%@example.org").and_return(double(pluck: []))

      expect(provisioner.send(:available_verified_email, "a_b%c@example.org")).to eq("a_b%c+n1@example.org")
    end
  end
end
