# frozen_string_literal: true

# Accounts and content for exploring an upgraded Mastodon by hand or with an AI.
# Run by script/explore/start.sh, in the local development host only:
#
#   UPGRADE_ADMIN_PASSWORD=... bin/rails runner <gem>/script/explore/seed.rb
#
# It can run again: what is there already stays.

abort "Only for a local development host" unless Rails.env.development? && Rails.configuration.x.local_domain.start_with?("localhost")

password = ENV.fetch("UPGRADE_ADMIN_PASSWORD")
Setting.registrations_mode = "open"

person = lambda do |username, display_name, role: nil|
  account = Account.find_local(username) || Account.new(username: username, display_name: display_name, note: "A test account", discoverable: true, indexable: true)
  user = account.user || User.new(email: "#{username}@example.com", account: account, agreement: true, bypass_registration_checks: true)
  user.assign_attributes(password: password, confirmed_at: user.confirmed_at || Time.now.utc, locale: "en", current_sign_in_at: Time.now.utc)
  user.role = UserRole.find_by!(name: role) if role
  user.save!
  user.update!(approved: true)
  Web::Setting.where(user: user).first_or_initialize(user: user).update!(data: { introductionVersion: 2018_12_16_044202 })
  user.account
end

bob = person.call("bob", "Bob the Tester")
alice = person.call("alice", "Alice Gardener")
carol = person.call("carol", "Carol Cook")
person.call("mod", "Mod the Moderator", role: "Moderator")

# What the Patchwork dashboard sets.
{ "Local only posts" => nil, "Long posts" => "2000", "Content filters" => nil, "Spam filters" => nil }.each do |name, value|
  NewsmastMastodon::ServerSetting.where(name: name).first_or_initialize.update!(value: true, optional_value: value)
end
RedisConnection.with { |redis| redis.hset("content_filters", "casino", { keyword: "casino", filter_type: "both", is_active: true }.to_json) }
Tag.find_or_create_by_names("unwanted").first.update!(usable: false)

unless alice.statuses.exists?
  [ alice, carol ].each { |account| bob.follow!(account) }
  anybody = InteractionPolicy::POLICY_FLAGS[:public] << 16 # may quote
  post = ->(account, text, **options) { PostStatusService.new.call(account, text: text, quote_approval_policy: anybody, **options) }
  tomatoes = post.call(alice, "My tomatoes are ripe #gardening")
  post.call(carol, "Can I have some, @alice?", thread: tomatoes)
  post.call(alice, "Only for this server", local_only: true)
  post.call(carol, "Soup of the day: carrots #cooking")
  post.call(carol, "Win big at the casino tonight")
  post.call(alice, "A secret for @bob", visibility: "direct")
  post.call(alice, "Which one?", poll: { options: [ "Carrots", "Tomatoes" ], expires_in: 86_400 })
  hello = post.call(bob, "Hello, I am Bob")
  post.call(carol, "Welcome @bob!", thread: hello)
  FavouriteService.new.call(alice, hello)
  ReblogService.new.call(carol, tomatoes)
  FollowService.new.call(alice, bob)
  List.create!(account: bob, title: "Friends").accounts << alice
  NewsmastMastodon::PatchworkStatusReaction.create!(account: alice, status: hello, name: "👍")
  ReportService.new.call(bob, carol, status_ids: [ carol.statuses.last.id ], comment: "Is this an advert?")
end
puts "Test accounts: bob, alice, carol (users), mod (moderator), upgrade_admin (owner)"
