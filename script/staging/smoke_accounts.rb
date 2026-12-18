# frozen_string_literal: true

# Creates the synthetic accounts that script/staging/run_smoke_checks.rb uses,
# and removes them again. The operator runs it on the staging host:
#
#   SMOKE_ENVIRONMENT=staging RAILS_ENV=production \
#     bin/rails runner /path/to/smoke_accounts.rb create accounts.json staging.example.com
#   SMOKE_ENVIRONMENT=staging RAILS_ENV=production \
#     bin/rails runner /path/to/smoke_accounts.rb remove accounts.json staging.example.com
#
# The domain must be the host's own LOCAL_DOMAIN, so that a command meant for
# another server does nothing here. The file holds passwords and access tokens:
# only its owner can read it, and it must never be committed or uploaded.
# Run `remove` when the checks are done. It deletes the accounts with
# their posts, the application with its tokens, and the role.

require "json"

module SmokeAccounts
  PREFIX = "smoke_"
  NAME = "Newsmast smoke checks"
  SCOPES = "read write follow admin:read"

  module_function

  def create(path, domain)
    abort "#{path} already exists; remove those accounts first" if File.exist?(path)

    suffix = SecureRandom.hex(4)
    data = nil
    Chewy.strategy(:mastodon) do
      ApplicationRecord.transaction do
        # Only what the admin checks open: no setting can be changed with it.
        role = UserRole.create!(name: "#{NAME} #{suffix}", position: 1, permissions_as_keys: %w[view_dashboard manage_users])
        app = Doorkeeper::Application.create!(name: NAME, redirect_uri: Doorkeeper.configuration.native_redirect_uri, scopes: SCOPES)
        accounts = { "author" => nil, "viewer" => nil, "admin" => role }.to_h { |label, user_role| [ label, account(label, suffix, user_role, app) ] }
        data = { "schema_version" => 1, "domain" => domain, "suffix" => suffix, "role_id" => role.id, "application_id" => app.id,
                 "client_id" => app.uid, "client_secret" => app.secret, "accounts" => accounts }
        File.write(path, "#{JSON.pretty_generate(data)}\n", perm: 0o600, mode: File::WRONLY | File::CREAT | File::EXCL)
      end
    end
    puts "Created #{data['accounts'].values.map { |a| "@#{a['username']}" }.join(', ')}. Keep #{path} private."
  end

  def account(label, suffix, role, app)
    username = "#{PREFIX}#{label}_#{suffix}"
    password = SecureRandom.base58(32)
    record = Account.create!(username: username, display_name: "Smoke check #{label}", note: "Synthetic account. Safe to delete.", discoverable: true)
    user = User.new(email: "#{username}@example.com", password: password, account: record, agreement: true, role: role,
                    bypass_registration_checks: true, confirmed_at: Time.now.utc, current_sign_in_at: Time.now.utc)
    # Like Mastodon's own seeds: example.com accepts no mail, so it fails the MX check.
    user.save!(validate: false)
    user.update_columns(approved: true)
    token = Doorkeeper::AccessToken.create!(application: app, resource_owner_id: user.id, scopes: SCOPES)
    { "id" => record.id.to_s, "username" => username, "email" => user.email, "password" => password, "token" => token.token }
  end

  def remove(path, domain)
    data = JSON.parse(File.read(path))
    abort "#{path} belongs to #{data['domain']}, not #{domain}" unless data["domain"] == domain

    records = data.fetch("accounts").values.filter_map do |entry|
      record = Account.local.find_by(id: entry["id"])
      next if record.nil?
      abort "Account #{entry['id']} is @#{record.username}, not a smoke check account" unless record.username == entry["username"] && record.username.start_with?(PREFIX)

      record
    end
    Chewy.strategy(:mastodon) do
      records.each { |record| DeleteAccountService.new.call(record, reserve_username: false, reserve_email: false, skip_side_effects: true) }
    end
    Doorkeeper::Application.find_by(id: data["application_id"], name: NAME)&.destroy!
    UserRole.find_by(id: data["role_id"], name: "#{NAME} #{data['suffix']}")&.destroy!
    File.delete(path)
    puts "Removed #{records.size} smoke check accounts and deleted #{path}."
  end
end

command, path, domain = ARGV
abort "Usage: bin/rails runner smoke_accounts.rb create|remove ACCOUNTS.json DOMAIN" unless %w[create remove].include?(command) && path && domain
abort "Set SMOKE_ENVIRONMENT=staging. Never run this in production." unless ENV["SMOKE_ENVIRONMENT"] == "staging"
abort "This host is #{Rails.configuration.x.local_domain}, not #{domain}" unless Rails.configuration.x.local_domain == domain
SmokeAccounts.public_send(command, path, domain)
