# frozen_string_literal: true

# Uses the upgraded database as the candidate would: shows the accounts and
# posts that seed_upgrade_data.rb made in the previous release, and registers
# new accounts through the API. Run by .github/workflows/upgrade-verification.yml
# after the last snapshot, because it adds rows:
#
#   RAILS_ENV=test bin/rails runner /path/to/use_upgraded_data.rb OUTPUT.json
#
# Writes one result per check. script/ci/check_database_upgrade.rb decides, and
# fails when a check of DatabaseUpgrade::USES is missing. Test environment only.

require "json"
require_relative "../ci/revisions"

abort "use_upgraded_data.rb only runs with RAILS_ENV=test" unless Rails.env.test?
output = ARGV.fetch(0) { abort "Usage: bin/rails runner use_upgraded_data.rb OUTPUT.json" }

ENV["BRAND_ACCOUNT_OWNERSHIP_ENABLED"] = "true"
Setting.registrations_mode = "open"

results = []
check = lambda do |id, &block|
  Chewy.strategy(:bypass, &block)
  results << { "id" => id, "status" => "passed" }
rescue StandardError => e
  results << { "id" => id, "status" => "failed", "detail" => "#{e.class}: #{e.message}".lines.first.strip }
end
expect = ->(what, actual, wanted) { raise "#{what} is #{actual.inspect}, not #{wanted.inspect}" unless actual == wanted }

json = ->(record, serializer) { JSON.parse(ActiveModelSerializers::SerializableResource.new(record, serializer: serializer, scope: nil, scope_name: :current_user).to_json) }
account_json = ->(account) { json.call(Account.find(account.id), REST::AccountSerializer) }
owner_model = NewsmastMastodon::AccountOwner
alice, bob = %w[upgrade_alice upgrade_bob].map { |username| Account.find_local!(username) }

register = lambda do |username, **owner|
  app = Doorkeeper::Application.create!(name: "Upgrade check", redirect_uri: "urn:ietf:wg:oauth:2.0:oob", scopes: "read write")
  token = Doorkeeper::AccessToken.create!(application: app, scopes: "read write")
  session = ActionDispatch::Integration::Session.new(Rails.application)
  session.host!(Rails.configuration.x.local_domain)
  session.post("/api/v1/accounts", headers: { "Authorization" => "Bearer #{token.token}" },
                                   params: { username: username, email: "#{username}@example.com", password: SecureRandom.base58(24), agreement: "true", locale: "en", **owner })
  raise "the API answered #{session.response.status}: #{session.response.body.truncate(300)}" unless session.response.status == 200

  Account.find_local!(username)
end

check.call("existing_data") do
  expect.call("Alice's role", alice.user.role.name, "Upgrade moderator")
  shown = Status.where(account: [ alice, bob ]).order(:id).map { |status| json.call(status, REST::StatusSerializer)["account"]["username"] }
  expect.call("The authors of the posts", shown.tally, { "upgrade_alice" => 2, "upgrade_bob" => 3 })
  expect.call("Alice's draft", alice.patchwork_drafted_statuses.sole.params["text"], "Synthetic draft")
end

check.call("accounts_without_owner") do
  expect.call("Bob's owner record", owner_model.find_by(account_id: bob.id), nil)
  shown = account_json.call(bob)
  expect.call("Bob's username", shown["username"], "upgrade_bob")
  expect.call("Whether Bob's JSON has an owner", shown.key?("owner"), false)
end

check.call("owner_for_existing_account") do
  NewsmastMastodon::AccountOwnershipService.new.call(bob, first_name: "Synthetic", last_name: "Bob", authenticated_owner: "true")
  expect.call("Bob's owner", account_json.call(bob)["owner"], { "first_name" => "Synthetic", "last_name" => "Bob", "authenticated" => true })
end

check.call("registration_with_owner") do
  account = register.call("upgrade_brand", first_name: "Synthetic", last_name: "Brand", authenticated_owner: "true", brand_name: "Upgrade Brand")
  expect.call("The brand's name", account.display_name, "Upgrade Brand")
  expect.call("The brand's owner", account_json.call(account)["owner"], { "first_name" => "Synthetic", "last_name" => "Brand", "authenticated" => true })
end

check.call("registration_without_owner") do
  account = register.call("upgrade_new")
  expect.call("The new account's owner record", owner_model.find_by(account_id: account.id), nil)
  expect.call("Whether the new account's JSON has an owner", account_json.call(account).key?("owner"), false)
end

File.write(output, "#{JSON.pretty_generate('gem_commit' => Revisions.commit(NewsmastMastodon::Engine.root.to_s), 'checks' => results)}\n")
results.each { |result| puts [ result["id"], result["status"], result["detail"] ].compact.join(": ") }
