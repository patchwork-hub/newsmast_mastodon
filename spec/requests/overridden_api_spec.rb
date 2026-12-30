# frozen_string_literal: true

require "rails_helper"

# What this gem changes in Mastodon's own API, where only the apps use it. The
# web app's side is in spec/browser. config/override_tests.yml says which test
# covers which override.
RSpec.describe "Mastodon's API with this gem's changes", type: :request do
  before { require_host! }

  let(:user) { Fabricate(:user, email: "bob@example.com", password: "a long password for tests", current_sign_in_at: Time.current) }
  let(:alice) { Fabricate(:user, account: Fabricate(:account, username: "alice")).account }
  let(:token) do
    scopes = "read write follow"
    Fabricate(:accessible_access_token, resource_owner_id: user.id, application: Fabricate(:application, scopes: scopes), scopes: scopes)
  end
  let(:headers) { { "Authorization" => "Bearer #{token.token}" } }
  let(:feeds) { FeedManager.instance }

  before do
    # New users need no approval, as in Mastodon's own tests.
    Setting.registrations_mode = "open"
    Sidekiq::Testing.fake!
  end

  def post_by(account, text, **) = PostStatusService.new.call(account, text: text, **)
  def ids = response.parsed_body.map { |status| status["id"].to_i }

  def api(method, path, **params)
    public_send(method, path, params: params, headers: headers)
    expect(response).to have_http_status(:ok), "#{method} #{path}: #{response.status} #{response.body[0, 300]}"
    response.parsed_body
  end

  describe "reactions" do
    let(:status) { post_by(alice, "About #gardening") }
    let(:reactions) { [ { "name" => "👍", "count" => 2, "me" => true } ] }

    before do
      [ user.account, Fabricate(:account) ].each { |account| NewsmastMastodon::PatchworkStatusReaction.create!(account: account, status: status, name: "👍") }
    end

    it "come with a single post and its thread" do
      answer = post_by(user.account, "Indeed", thread: status)
      expect(api(:get, "/api/v1/statuses/#{status.id}")["patchwork_post_reactions"]).to eq(reactions)
      expect(api(:get, "/api/v1/statuses/#{answer.id}/context")["ancestors"].sole["patchwork_post_reactions"]).to eq(reactions)
    end

    it "come with every list of posts" do
      user.account.follow!(alice)
      feeds.push_to_home(user.account, status)
      list = Fabricate(:list, account: user.account)
      list.accounts << alice
      feeds.push_to_list(list, status)
      Fabricate(:bookmark, account: user.account, status: status)
      Fabricate(:status_trend, status: status, account: alice, allowed: true, rank: 1, score: 10, language: "en")

      [ "timelines/home", "timelines/public", "timelines/list/#{list.id}", "timelines/tag/gardening",
        "accounts/#{alice.id}/statuses", "bookmarks", "trends/statuses" ].each do |path|
        found = api(:get, "/api/v1/#{path}")
        expect(found.map { |entry| entry["patchwork_post_reactions"] }).to eq([ reactions ]), "#{path}: #{found.inspect[0, 300]}"
      end
    end

    it "come with the posts that a search finds" do
      allow_any_instance_of(SearchService).to receive(:call).and_return(accounts: [], hashtags: [], statuses: [ status ])
      expect(api(:get, "/api/v2/search", q: "gardening")["statuses"].sole["patchwork_post_reactions"]).to eq(reactions)
    end
  end

  describe "the home feed" do
    it "leaves out private mentions, answers and followed hashtags when asked" do
      user.account.follow!(alice)
      user.account.tag_follows.create!(tag: Tag.find_or_create_by_names("gardening").first)
      plain = post_by(alice, "Plain")
      tagged = post_by(alice, "About #gardening")
      direct = post_by(alice, "Psst @#{user.account.username}", visibility: "direct")
      answer = post_by(alice, "And also", thread: plain)
      [ plain, tagged, direct, answer ].each { |status| feeds.push_to_home(user.account, status) }
      # Newest first.
      { {} => [ answer, direct, tagged, plain ], { exclude_direct_statuses: true } => [ answer, tagged, plain ],
        { exclude_replies: true } => [ direct, tagged, plain ], { exclude_followed_tags: true } => [ answer, direct, plain ] }.each do |params, wanted|
        api(:get, "/api/v1/timelines/home", **params)
        expect(ids).to match_array(wanted.map(&:id)), "#{params}: #{ids}"
      end
    end
  end

  describe "the public feed" do
    it "includes answers and boosts when asked" do
      first = post_by(alice, "First")
      answer = post_by(user.account, "Answer", thread: first)
      boost = ReblogService.new.call(user.account, first)
      api(:get, "/api/v1/timelines/public")
      expect(ids).to eq([ first.id ])
      api(:get, "/api/v1/timelines/public", with_replies: true, with_reblogs: true)
      expect(ids).to contain_exactly(first.id, answer.id, boost.id)
    end
  end

  describe "the posts of an account" do
    it "can be only boosts, or without original or private posts" do
      first = post_by(user.account, "Original")
      direct = post_by(user.account, "Psst @#{alice.username}", visibility: "direct")
      answer = post_by(user.account, "Answer", thread: first)
      boost = ReblogService.new.call(user.account, post_by(alice, "By somebody else"))
      { { only_reblogs: true } => [ boost ], { exclude_original_statuses: true } => [ answer ],
        { exclude_direct_statuses: true } => [ first, answer, boost ] }.each do |params, wanted|
        api(:get, "/api/v1/accounts/#{user.account_id}/statuses", **params)
        expect(ids).to match_array(wanted.map(&:id)), "#{params}: #{ids}, without #{direct.id}"
      end
    end
  end

  describe "notifications" do
    before do
      [ "public", "direct" ].each do |visibility|
        status = post_by(alice, "#{visibility} @#{user.account.username}", visibility: visibility)
        Fabricate(:notification, account: user.account, from_account: alice, type: :mention, activity: status.mentions.sole)
      end
    end

    def visibilities(statuses) = statuses.map { |status| status["visibility"] }

    it "can be without private mentions" do
      expect(visibilities(api(:get, "/api/v1/notifications").map { |entry| entry["status"] })).to contain_exactly("public", "direct")
      expect(visibilities(api(:get, "/api/v1/notifications", exclude_private_mentions: true).map { |entry| entry["status"] })).to eq([ "public" ])

      found = api(:get, "/api/v2/notifications", exclude_private_mentions: true)
      expect(found["notification_groups"].size).to eq(1)
    end

    it "can be only private mentions" do
      groups = api(:get, "/api/v2/notifications", only_direct_mentions: true)
      expect(visibilities(groups["statuses"])).to eq([ "direct" ])
    end
  end

  describe "search" do
    it "can be limited to the accounts of this server" do
      alice.update!(display_name: "Gardener here")
      remote = Fabricate(:account, username: "gardener", domain: "remote.example", display_name: "Gardener there")
      expect(api(:get, "/api/v2/search", q: "gardener", type: "accounts")["accounts"].pluck("id")).to contain_exactly(alice.id.to_s, remote.id.to_s)
      expect(api(:get, "/api/v2/search", q: "gardener", type: "accounts", local_only: true)["accounts"].pluck("id")).to eq([ alice.id.to_s ])
    end
  end

  describe "scheduled posts" do
    it "take a new text as well as a new time" do
      scheduled = post_by(user.account, "Later", scheduled_at: 1.hour.from_now)
      changed = api(:put, "/api/v1/scheduled_statuses/#{scheduled.id}", status: "Much later", scheduled_at: 2.hours.from_now.iso8601)
      expect(changed["params"]["text"]).to eq("Much later")
      expect(ScheduledStatus.sole.scheduled_at).to be_within(1.minute).of(2.hours.from_now)
    end
  end

  describe "app sign-in" do
    let(:client) { Fabricate(:application, scopes: "read write", redirect_uri: "urn:ietf:wg:oauth:2.0:oob") }
    let(:credentials) { { client_id: client.uid, client_secret: client.secret, redirect_uri: client.redirect_uri } }

    it "exchanges an authorization code for a token of the user" do
      grant = Fabricate(:access_grant, application: client, resource_owner_id: user.id, redirect_uri: client.redirect_uri, scopes: "read", expires_in: 600)
      post "/oauth/token", params: credentials.merge(grant_type: "authorization_code", code: grant.token)
      expect(response).to have_http_status(:ok), response.body
      expect(Doorkeeper::AccessToken.by_token(response.parsed_body["access_token"]).resource_owner_id).to eq(user.id)
    end

    it "gives the app its own token" do
      post "/oauth/token", params: credentials.merge(grant_type: "client_credentials", scope: "read")
      expect(response).to have_http_status(:ok), response.body
      expect(Doorkeeper::AccessToken.by_token(response.parsed_body["access_token"]).resource_owner_id).to be_nil
    end

    it "refuses a password alone when the user has two-factor authentication" do
      user.update!(otp_required_for_login: true, otp_secret: User.generate_otp_secret)
      post "/oauth/token", params: credentials.merge(grant_type: "password", username: user.email, password: "a long password for tests")
      expect(response).to have_http_status(:unauthorized)
      expect(response.parsed_body).to eq("error" => I18n.t("login_service.errors.two_factor_enabled"))
    end
  end

  describe "the profile" do
    it "changes, and reports the settings of its owner" do
      changed = api(:patch, "/api/v1/accounts/update_credentials", display_name: "Bob the Gardener", source: { privacy: "unlisted" })
      expect(changed).to include("display_name" => "Bob the Gardener")
      expect(changed["source"]).to include("email" => "bob@example.com", "privacy" => "unlisted")
      expect(user.account.reload.display_name).to eq("Bob the Gardener")
      expect(ActivityPub::UpdateDistributionWorker).to have_enqueued_sidekiq_job(user.account_id)
    end
  end

  describe "removing posts" do
    it "takes them out of the custom feeds of followers, one by one or together" do
      one, two = Array.new(2) { |number| post_by(alice, "Post #{number}") }
      user.account.follow!(alice)
      allow(feeds).to receive(:unpush_from_custom).and_call_original
      RemoveStatusService.new.call(one)
      expect(feeds).to have_received(:unpush_from_custom).with(user.account, one)
      BatchedRemoveStatusService.new.call([ two ])
      expect(feeds).to have_received(:unpush_from_custom).with(user.account, two)
    end
  end
end
