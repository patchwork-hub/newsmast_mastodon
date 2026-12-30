# frozen_string_literal: true

# Fills the previous version's database with synthetic accounts, roles, posts
# and Newsmast records, before it is upgraded to the candidate. Run by
# .github/workflows/upgrade-verification.yml inside the previous host:
#
#   RAILS_ENV=test bin/rails runner /path/to/seed_upgrade_data.rb seed.json
#
# Writes which rows and columns script/upgrade/database_snapshot.rb must find
# again after the upgrade. Every name, address and token is made up, and no
# password hash is listed, because the values end up in uploaded evidence. It only
# runs in the test environment and only on a database without posts.

require "json"

abort "seed_upgrade_data.rb only runs with RAILS_ENV=test" unless Rails.env.test?
output = ARGV.fetch(0) { abort "Usage: bin/rails runner seed_upgrade_data.rb OUTPUT.json" }
abort "The database already has posts; seed a new one" if Status.exists?

seeded = []
# Columns an upgrade has no reason to change. Keys and the local accounts' uri
# are left out: Mastodon 4.7 moves the former and clears the latter.
keep = lambda do |record, *columns|
  unknown = columns.map(&:to_s) - record.class.column_names
  # The snapshot can only compare columns that exist, so a wrong name here
  # would quietly check less.
  abort "#{record.class.table_name} has no column #{unknown.join(', ')}" if unknown.any?

  seeded << { "table" => record.class.table_name, "id" => record.id, "columns" => columns.map(&:to_s) }
  record
end

Chewy.strategy(:bypass) do
  role = keep.call(
    UserRole.create!(name: "Upgrade moderator", position: 5, permissions_as_keys: %w[manage_reports]),
    :name, :position, :permissions
  )

  people = { "upgrade_alice" => role, "upgrade_bob" => nil }.map do |username, user_role|
    account = Account.new(username: username, display_name: username.titleize, note: "Synthetic #{username}", discoverable: true)
    user = User.new(email: "#{username}@example.com", password: SecureRandom.base58(24), account: account, agreement: true,
                    role: user_role, bypass_registration_checks: true, confirmed_at: Time.now.utc)
    user.save!
    user.update_columns(approved: true, alttext_enabled: true)
    keep.call(account, :username, :domain, :display_name, :note, :is_banned, :suspended_at)
    keep.call(user, :email, :account_id, :role_id, :approved, :alttext_enabled)
    account
  end
  alice, bob = people

  remote = Account.create!(
    username: "upgrade_remote", domain: "remote.example", protocol: :activitypub,
    uri: "https://remote.example/users/upgrade_remote", url: "https://remote.example/@upgrade_remote",
    inbox_url: "https://remote.example/users/upgrade_remote/inbox"
  )
  remote.update_columns(is_banned: true)
  keep.call(remote, :username, :domain, :uri, :is_banned)

  post_columns = %i[account_id text visibility language in_reply_to_id in_reply_to_account_id reblog_of_id local_only is_banned]
  public_post = Status.create!(account: alice, text: "Synthetic public post #upgrade", visibility: :public, language: "en")
  local_post = Status.create!(account: alice, text: "Synthetic local-only post", visibility: :public, language: "en", local_only: true)
  direct_post = Status.create!(account: bob, text: "Synthetic direct post", visibility: :direct)
  reply = Status.create!(account: bob, text: "Synthetic reply", thread: public_post, visibility: :unlisted)
  boost = Status.create!(account: bob, reblog: public_post, visibility: :public)
  banned = Status.create!(account: remote, text: "Synthetic banned post", uri: "https://remote.example/posts/1", visibility: :public)
  banned.update_columns(is_banned: true)
  [ public_post, local_post, direct_post, reply, boost, banned ].each { |status| keep.call(status.reload, *post_columns) }

  public_post.tags << Tag.create!(name: "upgrade")
  keep.call(Follow.create!(account: bob, target_account: alice), :account_id, :target_account_id)
  keep.call(Favourite.create!(account: bob, status: public_post), :account_id, :status_id)
  keep.call(Bookmark.create!(account: alice, status: reply), :account_id, :status_id)

  draft = keep.call(
    NewsmastMastodon::DraftedStatus.create!(account: alice, params: { "text" => "Synthetic draft", "visibility" => "private" }),
    :account_id, :params
  )
  # Inserted directly: no file is involved, and the model requires one.
  media_id = MediaAttachment.insert!({ account_id: alice.id, patchwork_drafted_status_id: draft.id, description: "Synthetic attachment" },
                                     returning: :id).rows.dig(0, 0)
  keep.call(MediaAttachment.find(media_id), :account_id, :patchwork_drafted_status_id, :description)

  keep.call(NewsmastMastodon::PatchworkSetting.create!(account: alice, app_name: :newsmast, settings: { "theme" => "dark" }),
            :account_id, :app_name, :settings)
  keep.call(NewsmastMastodon::NotificationToken.create!(account: bob, notification_token: "synthetic-token", platform_type: "ios", mute: true),
            :account_id, :notification_token, :platform_type, :mute)
  keep.call(NewsmastMastodon::PatchworkStatusReaction.create!(account: bob, status: public_post, name: "👍"),
            :account_id, :status_id, :name)
  # Bob has no owner, like every account that is older than the table.
  if ActiveRecord::Base.connection.table_exists?("patchwork_account_owners")
    keep.call(NewsmastMastodon::AccountOwner.create!(account: alice, first_name: "Synthetic", last_name: "Owner", authenticated_owner: true),
              :account_id, :first_name, :last_name, :authenticated_owner)
  end
  parent = keep.call(NewsmastMastodon::ServerSetting.create!(name: "Upgrade parent", value: true, position: 1), :name, :value, :position)
  keep.call(NewsmastMastodon::ServerSetting.create!(name: "Upgrade child", optional_value: "500", position: 2, parent_id: parent.id),
            :name, :optional_value, :parent_id)
end

# On versions where these are still materialized views, fill them, so that the
# upgrade has rows to carry over.
connection = ActiveRecord::Base.connection
%w[account_summaries global_follow_recommendations instances].each do |view|
  next unless connection.select_value("SELECT relkind = 'm' FROM pg_class WHERE oid = to_regclass(#{connection.quote(view)})")

  connection.execute("REFRESH MATERIALIZED VIEW #{connection.quote_table_name(view)}")
end

File.write(output, "#{JSON.pretty_generate(seeded)}\n")
puts "Seeded #{seeded.size} records in #{seeded.map { |row| row['table'] }.uniq.size} tables."
