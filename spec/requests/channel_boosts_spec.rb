# frozen_string_literal: true

require "rails_helper"

# From a post sent through the API to the boost by the channel's account. Only
# the way from the worker to this server's own API is replaced: the request goes
# straight to Mastodon instead of through the network.
RSpec.describe "Boosts to channels", type: :request do
  include_context "with the channel tables"

  let(:author) { Fabricate(:user).tap { |user| user.update_columns(approved: true) } }
  let(:client_app) { Fabricate(:application, scopes: "read write") }
  let(:domain) { Rails.configuration.x.local_domain }
  # WebMock's session is a Hash, which Mastodon can't use.
  let(:mastodon) { ->(env) { Rails.application.call(env.except("rack.session")) } }
  let(:tag) { Fabricate(:tag, name: "gardening") }

  around { |example| defined?(Sidekiq::Testing) ? Sidekiq::Testing.fake! { example.run } : example.run }

  before do
    Sidekiq::Worker.clear_all
    client_app
    env("BOOST_BOT_ENABLED" => "true")
    stub_request(:post, %r{\Ahttps://#{Regexp.escape(domain)}/api/v1/statuses/\d+/reblog\z}).to_rack(mastodon)
  end

  def env(values)
    stub_const("ENV", ENV.to_hash.merge("LOCAL_DOMAIN" => domain, "MAIN_CHANNEL" => nil, "FOR_YOU_TIMELINE_CHANNELS" => nil, "REBLOG_ENABLED" => nil, **values).compact)
  end

  def bearer(user)
    token = Fabricate(:accessible_access_token, resource_owner_id: user.id, application: client_app, scopes: "read write")
    { "Authorization" => "Bearer #{token.token}" }
  end

  def publish(text, user: author, **params)
    post "/api/v1/statuses", params: { status: text, visibility: "public", **params }, headers: bearer(user)
    expect(response).to have_http_status(:ok), response.body
    Status.find(response.parsed_body["id"]).tap { run_jobs }
  end

  def run_jobs
    NewsmastMastodon::BanStatusWorker.drain
    NewsmastMastodon::ReblogChannelsWorker.drain
  end

  def boosts(status) = Status.where(reblog_of_id: status.id)
  def boosted_by(status) = boosts(status).map(&:account)

  def follow_tag(account) = TagFollow.create!(account: account, tag: tag)

  def keyword(channel, word, type, hashtag: false)
    NewsmastMastodon::CommunityFilterKeyword.create!(patchwork_community_id: channel&.id, keyword: word, filter_type: type, is_filter_hashtag: hashtag)
  end

  describe "of a custom channel" do
    it "boosts a post with a hashtag that the channel follows, once and in public" do
      _, bot = create_channel
      follow_tag(bot)
      status = publish("Tomatoes #gardening")

      expect(boosted_by(status)).to eq([ bot ])
      expect(boosts(status).first).to be_public_visibility

      NewsmastMastodon::BanStatusWorker.new.perform(status.id)
      run_jobs
      expect(boosted_by(status)).to eq([ bot ])
    end

    it "boosts a post of an author whom the channel follows" do
      _, bot = create_channel
      bot.follow!(author.account)

      expect(boosted_by(publish("Tomatoes"))).to eq([ bot ])
    end

    it "boosts a post from another server with a hashtag that the channel follows" do
      _, bot = create_channel
      follow_tag(bot)
      sender = Fabricate(:account, domain: "example.com", uri: "https://example.com/users/ann")
      Fabricate(:account).follow!(sender) # or Mastodon ignores the post
      note = { id: "https://example.com/notes/1", type: "Note", content: "<p>Tomatoes</p>", attributedTo: sender.uri,
               to: "https://www.w3.org/ns/activitystreams#Public", tag: [ { type: "Hashtag", name: "#gardening", href: "https://example.com/tags/gardening" } ] }
      activity = { "@context": "https://www.w3.org/ns/activitystreams", id: "https://example.com/notes/1/activity", type: "Create", actor: sender.uri, object: note }
      ActivityPub::Activity::Create.new(activity.deep_stringify_keys, sender, delivery: true).perform
      run_jobs

      expect(boosted_by(Status.find_by!(uri: note[:id]))).to eq([ bot ])
    end

    it "needs both the hashtag and the author when the channel asks for both" do
      _, bot = create_channel(condition: :and_condition)
      follow_tag(bot)
      expect(boosted_by(publish("Tomatoes #gardening"))).to be_empty

      bot.follow!(author.account)
      expect(boosted_by(publish("Tomatoes"))).to be_empty
      expect(boosted_by(publish("More tomatoes #gardening"))).to eq([ bot ])
    end

    it "boosts only posts with one of the channel's words, and none with a word that it leaves out" do
      channel, bot = create_channel
      follow_tag(bot)
      keyword(channel, "tomatoes", "filter_in")
      keyword(channel, "roses", "filter_in", hashtag: true)
      keyword(channel, "casino", "filter_out")
      keyword(nil, "lottery", "filter_out")

      expect(boosted_by(publish("Ripe tomatoes #gardening"))).to eq([ bot ])
      expect(boosted_by(publish("In bloom #gardening #roses"))).to eq([ bot ])
      expect(boosted_by(publish("Ripe cucumbers #gardening"))).to be_empty
      expect(boosted_by(publish("Tomatoes in the casino #gardening"))).to be_empty
      expect(boosted_by(publish("Tomatoes in the lottery #gardening"))).to be_empty
    end

    it "boosts replies only when the channel accepts them" do
      parent = Fabricate(:status)
      _, posts_only = create_channel(post_types: { posts: true })
      _, replies_only = create_channel(post_types: { replies: true })
      _, nothing = create_channel(post_types: {})
      [ posts_only, replies_only, nothing ].each { |bot| follow_tag(bot) }

      expect(boosted_by(publish("Tomatoes #gardening"))).to eq([ posts_only ])
      expect(boosted_by(publish("Tomatoes #gardening", in_reply_to_id: parent.id))).to eq([ replies_only ])
    end

    it "boosts no post that isn't for everybody, or is hidden behind a warning" do
      _, bot = create_channel
      follow_tag(bot)
      bot.follow!(author.account)

      { visibility: "unlisted" }.then { |params| expect(boosted_by(publish("Tomatoes #gardening", **params))).to be_empty }
      %w[private direct].each { |visibility| expect(boosted_by(publish("Tomatoes #gardening", visibility: visibility))).to be_empty, visibility }
      expect(boosted_by(publish("Tomatoes #gardening", sensitive: "true"))).to be_empty
    end

    it "boosts nothing for a muted author, a bot it doesn't follow, or a channel that is off" do
      _, muting = create_channel
      muting.mute!(author.account)
      _, inactive = create_channel(admin: { account_status: :suspended })
      _, deleted = create_channel(deleted_at: 1.day.ago)
      _, silent = create_channel(no_boost_channel: true)
      _, bot = create_channel
      [ muting, inactive, deleted, silent, bot ].each { |account| follow_tag(account) }
      expect(boosted_by(publish("Tomatoes #gardening"))).to eq([ bot ])

      author.account.update!(bot: true)
      expect(boosted_by(publish("Ripe tomatoes #gardening"))).to be_empty
    end

    it "boosts no post that the server's content filter hides" do
      _, bot = create_channel
      follow_tag(bot)
      NewsmastMastodon::ServerSetting.where(name: "Content filters").first_or_initialize.update!(value: true)
      RedisConnection.with { |redis| redis.hset("content_filters", "casino", { keyword: "casino", filter_type: "both", is_active: true }.to_json) }

      expect(boosted_by(publish("Visit the casino #gardening"))).to be_empty
    ensure
      RedisConnection.with { |redis| redis.del("content_filters", "content_filters_banned_status_ids", "excluded_status_ids") } if host_environment?
    end

    it "boosts nothing while BOOST_BOT_ENABLED and MAIN_CHANNEL are off" do
      _, bot = create_channel
      follow_tag(bot)
      [ nil, "false" ].each do |value|
        env("BOOST_BOT_ENABLED" => value)
        expect(boosted_by(publish("Tomatoes #gardening"))).to be_empty, value.inspect
      end
    end
  end

  describe "of a group channel" do
    it "boosts a post of a follower that mentions the channel, and no other" do
      _, bot = create_channel(:group_channel)
      mention = "Hello @#{bot.username}"
      expect(boosted_by(publish(mention))).to be_empty

      author.account.follow!(bot)
      expect(boosted_by(publish("Hello everybody"))).to be_empty
      expect(boosted_by(publish(mention, in_reply_to_id: Fabricate(:status).id))).to be_empty
      expect(boosted_by(publish("#{mention} again"))).to eq([ bot ])
    end
  end

  describe "of a Newsmast channel" do
    it "asks the boost service instead of boosting on this server" do
      _, bot = create_channel(channel_type: "newsmast")
      follow_tag(bot)
      env("BOOST_BOT_ENABLED" => "true", "BOOST_COMMUNITY_BOT_URL" => "https://boost.example/run", "BOOST_COMMUNITY_BOT_API_KEY" => "synthetic-key")
      service = stub_request(:post, "https://boost.example/run").to_return(status: 200, body: { statusCode: 200 }.to_json, headers: { "Content-Type" => "application/json" })
      status = publish("Tomatoes #gardening")

      expect(boosted_by(status)).to be_empty
      url = "https://#{Rails.configuration.x.web_domain}/@#{author.account.username}/#{status.id}"
      expect(service.with(headers: { "x-api-key" => "synthetic-key" }, body: { body: { post_bot: bot.username, post_id: status.id, post_url: url } }.to_json)).to have_been_requested.once
    end
  end

  # The other server imports the post, and its channels boost it there, as in
  # "boosts a post from another server".
  describe "on another server, with REBLOG_ENABLED" do
    let(:reblog) do
      { "REBLOG_ENABLED" => "true", "REBLOG_INSTANCE_URL" => "https://channels.example", "REBLOG_EMAIL" => "bot@channels.example", "REBLOG_PASSWORD" => "synthetic",
        "REBLOG_CLIENT_ID" => "synthetic-id", "REBLOG_CLIENT_SECRET" => "synthetic-secret" }
    end
    let!(:sign_in) do
      stub_request(:post, "https://channels.example/oauth/token")
        .with(body: hash_including("grant_type" => "password", "username" => "bot@channels.example", "client_id" => "synthetic-id"))
        .to_return(status: 200, body: { access_token: "synthetic-token", created_at: Time.now.to_i }.to_json, headers: { "Content-Type" => "application/json" })
    end
    let!(:search) do
      stub_request(:get, %r{\Ahttps://channels\.example/api/v2/search})
        .to_return(status: 200, body: { statuses: [ { id: "1" } ] }.to_json, headers: { "Content-Type" => "application/json" })
    end

    def publish(...) = super.tap { NewsmastMastodon::ReblogPostWorker.drain }

    it "makes the other server fetch a public post with a hashtag" do
      env(reblog)
      status = publish("Tomatoes #gardening")

      expect(sign_in).to have_been_requested.once
      expect(search.with(query: { q: ActivityPub::TagManager.instance.url_for(status), type: "statuses", resolve: "true", limit: "1" },
                         headers: { "Authorization" => "Bearer synthetic-token" })).to have_been_requested.once
    end

    it "sends nothing about other posts, or while it is off or half configured" do
      env(reblog)
      publish("Tomatoes")
      %w[unlisted private direct].each { |visibility| publish("Tomatoes #gardening", visibility: visibility) }
      publish("Tomatoes #gardening", local_only: "true")
      [ { "REBLOG_ENABLED" => "false" }, { "REBLOG_ENABLED" => nil }, { "REBLOG_CLIENT_SECRET" => nil } ].each do |change|
        env(reblog.merge(change))
        publish("Tomatoes #gardening")
      end

      expect(sign_in).not_to have_been_requested
      expect(search).not_to have_been_requested
    end
  end
end
