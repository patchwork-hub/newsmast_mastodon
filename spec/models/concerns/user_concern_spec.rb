# frozen_string_literal: true

#
# Every example is `skip`ped until the Mastodon host harness is available.
# Remove the `skip` and implement the expectation once the host is loaded.
require "rails_helper"

RSpec.describe NewsmastMastodon::Concerns::UserConcern, type: :model do
  it "is a module" do
    expect(described_class).to be_a(Module)
  end

  it "defines get_server_setting_exclude_domains instance method" do
    expect(described_class.instance_methods(false)).to include(:get_server_setting_exclude_domains)
  end

  it "#get_server_setting_exclude_domains returns Threads domains when setting enabled" do
    obj = Object.new
    obj.extend(described_class)
    server_setting_class = Class.new do
      def self.where(*); end
    end
    stub_const("NewsmastMastodon::ServerSetting", server_setting_class)

    threads_setting = double("NewsmastMastodon::ServerSetting", value?: true)
    bluesky_setting = double("NewsmastMastodon::ServerSetting", value?: false)

    allow(NewsmastMastodon::ServerSetting).to receive(:where).with(name: "Threads").and_return(double(first: threads_setting))
    allow(NewsmastMastodon::ServerSetting).to receive(:where).with(name: "Bluesky").and_return(double(first: bluesky_setting))

    result = obj.get_server_setting_exclude_domains
    expect(result).to include("threads.social", "threads.net")
    expect(result).not_to include("bridgy.fed")
  end

  it "#get_server_setting_exclude_domains returns Bluesky domains when setting enabled" do
    obj = Object.new
    obj.extend(described_class)
    server_setting_class = Class.new do
      def self.where(*); end
    end
    stub_const("NewsmastMastodon::ServerSetting", server_setting_class)

    threads_setting = double("NewsmastMastodon::ServerSetting", value?: false)
    bluesky_setting = double("NewsmastMastodon::ServerSetting", value?: true)

    allow(NewsmastMastodon::ServerSetting).to receive(:where).with(name: "Threads").and_return(double(first: threads_setting))
    allow(NewsmastMastodon::ServerSetting).to receive(:where).with(name: "Bluesky").and_return(double(first: bluesky_setting))

    result = obj.get_server_setting_exclude_domains
    expect(result).to include("bridgy.fed", "bluesky.social")
    expect(result).not_to include("threads.social")
  end

  it "has DOMAIN_FILTERS constant with Threads and Bluesky keys" do
    expect(NewsmastMastodon::Concerns::UserConcern::DOMAIN_FILTERS).to have_key(:Threads)
    expect(NewsmastMastodon::Concerns::UserConcern::DOMAIN_FILTERS).to have_key(:Bluesky)
  end

  [
    [ nil, false ],
    [ "", false ],
    [ "false", false ],
    [ "true", true ],
    [ "1", true ],
    [ 1, true ]
  ].each do |env_value, expected|
    it "sets default email notifications to #{expected} for env value #{env_value.inspect}" do
      obj = Object.new
      obj.extend(described_class)
      obj.extend(NewsmastMastodon::Concerns::EmailNotificationAttributesConcern)
      assigned_settings = nil
      save_options = nil
      obj.define_singleton_method(:settings) { {} }
      obj.define_singleton_method(:settings_attributes=) { |attributes| assigned_settings = attributes }
      obj.define_singleton_method(:save) { |**options| save_options = options }
      allow(ENV).to receive(:fetch).with("DEFAULT_EMAIL_NOTIFICATIONS_ENABLED", nil).and_return(env_value)

      obj.send(:create_user_settings)

      expect(assigned_settings["always_send_emails"]).to be expected
      expect(assigned_settings.values_at(
        "notification_emails.pending_account", "notification_emails.appeal", "notification_emails.report"
      )).to eq([ expected, expected, expected ])
      expect(assigned_settings["notification_emails.software_updates"]).to eq(expected ? "critical" : "none")
      expect(save_options).to eq(validate: false)
    end
  end

  it "keeps explicit email preferences when the default is disabled" do
    obj = Object.new
    obj.extend(described_class)
    obj.define_singleton_method(:settings) { { "notification_emails.report" => true } }
    obj.define_singleton_method(:settings_attributes=) { |_attributes| }
    obj.define_singleton_method(:save) { |**_options| }
    allow(ENV).to receive(:fetch).with("DEFAULT_EMAIL_NOTIFICATIONS_ENABLED", nil).and_return("false")

    expect(obj).not_to receive(:settings_attributes=)
    expect(obj).not_to receive(:save)

    obj.send(:create_user_settings)
  end

  it "accepts signup email when domain is allowed" do
    obj = Object.new
    obj.extend(described_class)
    obj.define_singleton_method(:email) { "user@allowed.org" }
    obj.define_singleton_method(:external?) { false }

    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("ALLOWED_SIGNUP_EMAIL_DOMAIN").and_return("allowed.org, another.org")

    errors = instance_double("Errors")
    obj.define_singleton_method(:errors) { errors }
    expect(errors).not_to receive(:add)

    obj.send(:validate_email_domain)
  end

  it "rejects signup email when domain is not allowed" do
    obj = Object.new
    obj.extend(described_class)
    obj.define_singleton_method(:email) { "user@blocked.org" }
    obj.define_singleton_method(:external?) { false }

    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("ALLOWED_SIGNUP_EMAIL_DOMAIN").and_return("allowed.org, another.org")

    errors = instance_double("Errors")
    obj.define_singleton_method(:errors) { errors }
    expect(errors).to receive(:add).with(:email, "must be from an allowed domain: allowed.org, another.org")

    obj.send(:validate_email_domain)
  end

  it "exempts only externally provisioned users belonging to the configured CAMA application" do
    obj = Object.new
    obj.extend(described_class)
    obj.define_singleton_method(:external?) { true }
    obj.define_singleton_method(:created_by_application_id) { 42 }
    allow(NewsmastMastodon::Camfed::Config).to receive(:oauth_application_id).and_return("42")

    expect(obj.send(:camfed_signup?)).to be true

    allow(NewsmastMastodon::Camfed::Config).to receive(:oauth_application_id).and_return("43")
    expect(obj.send(:camfed_signup?)).to be false

    allow(obj).to receive(:external?).and_return(false)
    allow(NewsmastMastodon::Camfed::Config).to receive(:oauth_application_id).and_return("42")
    expect(obj.send(:camfed_signup?)).to be false
  end

  it "does not raise when server-setting lookups fail due to a database connection error" do
    obj = Object.new
    obj.extend(PatchworkHelper)
    obj.extend(described_class)

    allow(obj).to receive(:patchwork_server_settings_exist?).and_raise(PG::ConnectionBad, "connection refused")

    expect { obj.send(:apply_server_setting_to_account) }.not_to raise_error
  end
end
