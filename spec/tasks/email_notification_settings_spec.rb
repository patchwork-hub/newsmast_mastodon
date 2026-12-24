# frozen_string_literal: true

require "rails_helper"
require "rake"

RSpec.describe "newsmast_mastodon:backfill_email_notification_settings" do
  let(:task) { Rake::Task["newsmast_mastodon:backfill_email_notification_settings"] }
  let(:users) { @users ||= [] }
  let(:user_scope) { double("Eligible users") }

  before do
    Rails.application.load_tasks unless Rake::Task.task_defined?("newsmast_mastodon:backfill_email_notification_settings")
    task.reenable

    user_class = Class.new do
      def self.left_joins(*) = nil
    end
    stub_const("User", user_class)
    allow(User).to receive(:left_joins).with(:role).and_return(user_scope)
    allow(user_scope).to receive(:where).with(a_string_matching(/jsonb_object_keys/)).and_return(user_scope)
    allow(user_scope).to receive(:where)
      .with("user_roles.name IS NULL OR user_roles.name NOT IN (?)", %w[Admin Owner])
      .and_return(user_scope)
    allow(user_scope).to receive(:count) { users.size }
    allow(user_scope).to receive(:includes).with(:account, :role).and_return(user_scope)
    allow(user_scope).to receive(:find_each) do |&block|
      users.each(&block)
    end
    allow(ENV).to receive(:fetch).and_call_original
    allow(ENV).to receive(:fetch).with("DRY_RUN", "true").and_return("false")
  end

  def build_user(username:, email:, settings: {}, role_name: nil, update_error: nil)
    stored_settings = settings.dup
    account = Struct.new(:username).new(username)
    role = role_name && Struct.new(:name).new(role_name)
    user = double("User", email: email, account: account, role: role)
    allow(user).to receive(:settings) { stored_settings }
    allow(user).to receive(:with_lock) { |&block| block.call }
    allow(user).to receive(:update!) do |settings_attributes:|
      raise update_error if update_error

      stored_settings.merge!(settings_attributes)
    end
    [ user, stored_settings ]
  end

  def expected_settings(enabled)
    Object.new
          .extend(NewsmastMastodon::Concerns::EmailNotificationAttributesConcern)
          .email_notification_attributes(enabled: enabled)
  end

  it "does not write changes in dry-run mode and reports users that would be updated" do
    user, settings = build_user(username: "regular_user", email: "user@example.test")
    users << user
    allow(ENV).to receive(:fetch).with("DRY_RUN", "true").and_return("true")
    allow(ENV).to receive(:fetch).with("DEFAULT_EMAIL_NOTIFICATIONS_ENABLED", nil).and_return("true")

    expect(user).not_to receive(:update!)
    expect { task.invoke }.to output(
      /Would update user: username=regular_user email=user@example\.test.*dry_run=true.*eligible=1 updated=0 skipped=0 failed=0 would_update=1.*Users that would be updated \(username, email\):\n  username=regular_user email=user@example\.test\n?\z/m
    ).to_stdout
    expect(settings).to eq({})
  end

  it "writes enabled settings and reports the updated user's username and email" do
    user, settings = build_user(username: "regular_user", email: "user@example.test")
    users << user
    allow(ENV).to receive(:fetch).with("DEFAULT_EMAIL_NOTIFICATIONS_ENABLED", nil).and_return("true")

    expect(user_scope).to receive(:where).with(a_string_matching(/notification_emails%/)).and_return(user_scope)
    expect { task.invoke }.to output(
      /Updated user: username=regular_user email=user@example\.test.*eligible=1 updated=1 skipped=0 failed=0.*Updated users \(username, email\):\n  username=regular_user email=user@example\.test\n?\z/m
    ).to_stdout

    expect(settings).to eq(expected_settings(true))
  end

  it "treats 1 as enabled" do
    user, settings = build_user(username: "regular_user", email: "user@example.test")
    users << user
    allow(ENV).to receive(:fetch).with("DEFAULT_EMAIL_NOTIFICATIONS_ENABLED", nil).and_return("1")

    expect { task.invoke }.to output(/updated=1/).to_stdout
    expect(settings).to eq(expected_settings(true))
  end

  it "writes disabled settings when the environment value is false" do
    user, settings = build_user(username: "regular_user", email: "user@example.test")
    users << user
    allow(ENV).to receive(:fetch).with("DEFAULT_EMAIL_NOTIFICATIONS_ENABLED", nil).and_return("false")

    expect { task.invoke }.to output(/eligible=1 updated=1 skipped=0 failed=0/).to_stdout
    expect(settings).to eq(expected_settings(false))
  end

  [ nil, "" ].each do |env_value|
    it "treats #{env_value.inspect} as disabled" do
      user, settings = build_user(username: "regular_user", email: "user@example.test")
      users << user
      allow(ENV).to receive(:fetch).with("DEFAULT_EMAIL_NOTIFICATIONS_ENABLED", nil).and_return(env_value)

      expect { task.invoke }.to output(/updated=1/).to_stdout
      expect(settings).to eq(expected_settings(false))
    end
  end

  it "excludes Admin and Owner users" do
    admin, = build_user(username: "admin", email: "admin@example.test", role_name: "Admin")
    owner, = build_user(username: "owner", email: "owner@example.test", role_name: "Owner")
    users.concat([ admin, owner ])
    allow(ENV).to receive(:fetch).with("DEFAULT_EMAIL_NOTIFICATIONS_ENABLED", nil).and_return("true")

    expect(user_scope).to receive(:where)
      .with("user_roles.name IS NULL OR user_roles.name NOT IN (?)", %w[Admin Owner])
      .and_return(user_scope)

    expect(admin).not_to receive(:update!)
    expect(owner).not_to receive(:update!)
    expect { task.invoke }.to output(/skipped=2 failed=0/).to_stdout
  end

  it "preserves unrelated settings while adding notification settings" do
    user, settings = build_user(username: "configured_user", email: "user@example.test", settings: { "locale" => "en" })
    users << user
    allow(ENV).to receive(:fetch).with("DEFAULT_EMAIL_NOTIFICATIONS_ENABLED", nil).and_return("true")

    expect { task.invoke }.to output(/updated=1 skipped=0 failed=0/).to_stdout
    expect(settings).to eq({ "locale" => "en" }.merge(expected_settings(true)))
  end

  it "skips users whose settings already contain a notification_emails-prefixed key" do
    user, settings = build_user(
      username: "configured_user",
      email: "user@example.test",
      settings: { "notification_emails_custom" => true }
    )
    users << user
    allow(ENV).to receive(:fetch).with("DEFAULT_EMAIL_NOTIFICATIONS_ENABLED", nil).and_return("true")

    expect(user).not_to receive(:update!)
    expect { task.invoke }.to output(/updated=0 skipped=1 failed=0/).to_stdout
    expect(settings).to eq("notification_emails_custom" => true)
  end

  it "continues after an individual update fails" do
    failed_user, = build_user(
      username: "failing_user",
      email: "failure@example.test",
      update_error: RuntimeError.new("write failed")
    )
    successful_user, successful_settings = build_user(username: "working_user", email: "success@example.test")
    users.concat([ failed_user, successful_user ])
    allow(ENV).to receive(:fetch).with("DEFAULT_EMAIL_NOTIFICATIONS_ENABLED", nil).and_return("true")

    expect { task.invoke }.to output(
      /error=RuntimeError: write failed.*updated=1 skipped=0 failed=1/m
    ).to_stdout
    expect(successful_settings).to eq(expected_settings(true))
  end

  it "does not overwrite settings on a second run" do
    user, settings = build_user(username: "regular_user", email: "user@example.test")
    users << user
    allow(ENV).to receive(:fetch).with("DEFAULT_EMAIL_NOTIFICATIONS_ENABLED", nil).and_return("true")

    expect(user).to receive(:update!).once do |settings_attributes:|
      settings.merge!(settings_attributes)
    end
    expect { task.invoke }.to output(/updated=1/).to_stdout
    task.reenable

    expect { task.invoke }.to output(/updated=0 skipped=1 failed=0/).to_stdout
    expect(settings).to eq(expected_settings(true))
  end
end
