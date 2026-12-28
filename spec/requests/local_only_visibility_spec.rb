# frozen_string_literal: true

require "rails_helper"

# A "Local Only" post is for people signed in on this server. Nobody else may
# read it: not visitors who aren't signed in, and not other servers.
RSpec.describe "Who can read local-only posts", type: :request do
  before do
    require_host!
    Sidekiq::Testing.fake!
    # New users need no approval. The pages of an unapproved author are not
    # found either, which would hide a leak.
    Setting.registrations_mode = "open"
    Setting.local_live_feed_access = "public"
    Setting.remote_live_feed_access = "public"
    Setting.local_topic_feed_access = "public"
    Setting.remote_topic_feed_access = "public"
  end

  let(:alice) { Fabricate(:user, account: Fabricate(:account, username: "alice")).account }
  let(:reader) { Fabricate(:user, current_sign_in_at: Time.current) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: reader.id, scopes: "read write") }
  let(:signed_in) { { "Authorization" => "Bearer #{token.token}" } }
  let(:remote_account) { Fabricate(:account, domain: "remote.example", uri: "https://remote.example/users/bob", inbox_url: "https://remote.example/users/bob/inbox", protocol: :activitypub) }

  let!(:local_only) { post_by(alice, "Members meeting #gardening", local_only: true) }
  let!(:federated) { post_by(alice, "Open day #gardening", local_only: false) }

  let(:json) { { "Accept" => "application/activity+json" } }

  def post_by(account, text, **) = PostStatusService.new.call(account, text: text, **)
  def ids = response.parsed_body.map { |status| status["id"].to_i }

  # RSpec leaves out its own message when it is given one.
  def listed(path) = "#{path} lists #{ids}. Local only: #{local_only.id}, federated: #{federated.id}"

  describe "the post itself" do
    it "is not found by visitors and other servers, on any of its addresses" do
      addresses = [ "/@alice/ID", "/api/v1/statuses/ID", "/api/v1/statuses/ID/context", "/api/web/embeds/ID" ] +
                  [ "", "/activity", "/replies", "/likes", "/shares" ].map { |suffix| "/users/alice/statuses/ID#{suffix}" }

      # The federated post shows that each address works.
      { local_only => :not_found, federated => :ok }.each do |status, result|
        addresses.each do |address|
          get address.sub("ID", status.id.to_s), headers: { "Accept" => "application/json" }
          expect(response).to have_http_status(result), "#{address}: #{response.status} instead of #{result}"
        end
      end

      get "/@alice/#{local_only.id}/embed", headers: { "Accept" => "application/json" }
      expect(response).to have_http_status(:not_found)
    end

    it "is not embeddable" do
      host! Rails.configuration.x.local_domain
      get "/api/oembed", params: { url: short_account_status_url(alice, local_only) }
      expect(response).to have_http_status(:not_found)

      get "/api/oembed", params: { url: short_account_status_url(alice, federated) }
      expect(response).to have_http_status(:ok)
    end

    it "is shown to people signed in on this server" do
      get "/api/v1/statuses/#{local_only.id}", headers: signed_in
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include("id" => local_only.id.to_s, "local_only" => true)
    end

    it "is allowed for local accounts only, even when a remote account follows or is mentioned" do
      remote_account.follow!(alice)
      Fabricate(:mention, status: local_only, account: remote_account)

      expect(StatusPolicy.new(nil, local_only).show?).to be(false)
      expect(StatusPolicy.new(remote_account, local_only).show?).to be(false)
      expect(StatusPolicy.new(reader.account, local_only).show?).to be(true)
      expect(StatusPolicy.new(alice, local_only).show?).to be(true)
    end

    it "keeps the visibility rules of local-only posts between local accounts" do
      local_only.update!(visibility: :private)
      expect(StatusPolicy.new(reader.account, local_only).show?).to be(false)
    end

    it "leaves other posts readable by everyone" do
      get "/api/v1/statuses/#{federated.id}"
      expect(response).to have_http_status(:ok)
      get "/users/alice/statuses/#{federated.id}", headers: json
      expect(response).to have_http_status(:ok)
    end
  end

  describe "ActivityPub collections" do
    it "leave it out of the outbox" do
      get "/users/alice/outbox", params: { page: true }, headers: json
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Open day")
      expect(response.body).not_to include("Members meeting")
    end

    it "leave it out of the pinned posts" do
      [ local_only, federated ].each { |status| StatusPin.create!(account: alice, status: status) }
      get "/users/alice/collections/featured", headers: json
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Open day")
      expect(response.body).not_to include("Members meeting")
    end

    it "leave it out of the replies to a federated post" do
      post_by(alice, "Parking for members", thread: federated, local_only: true)
      post_by(alice, "Parking for all", thread: federated)
      get "/users/alice/statuses/#{federated.id}/replies", params: { page: true }, headers: json
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Parking for all")
      expect(response.body).not_to include("Parking for members")
    end
  end

  describe "RSS" do
    it "leaves it out of the feeds of the account and the hashtag" do
      [ "/@alice.rss", "/@alice/tagged/gardening.rss", "/tags/gardening.rss" ].each do |path|
        get path
        expect(response).to have_http_status(:ok), path
        expect(response.body).to include("Open day"), path
        expect(response.body).not_to include("Members meeting"), path
      end
    end
  end

  describe "API lists" do
    before do
      [ local_only, federated ].each.with_index(1) do |status, rank|
        Fabricate(:status_trend, status: status, account: alice, allowed: true, rank: rank, score: 10, language: "en")
      end
    end

    let(:paths) do
      [ "/api/v1/accounts/#{alice.id}/statuses", "/api/v1/timelines/public?local=true",
        "/api/v1/timelines/tag/gardening", "/api/v1/trends/statuses" ]
    end

    it "leave it out for visitors" do
      paths.each do |path|
        get path
        expect(response).to have_http_status(:ok), path
        expect(ids).to contain_exactly(federated.id), listed(path)
      end
    end

    it "include it for people signed in on this server" do
      paths.each do |path|
        get path, headers: signed_in
        expect(response).to have_http_status(:ok), path
        expect(ids).to contain_exactly(local_only.id, federated.id), listed(path)
      end
    end
  end

  describe "what this server sends out" do
    before { remote_account.follow!(alice) }

    let(:deliveries) { ActivityPub::DeliveryWorker }

    it "has no poll results, edits or posts of it" do
      poll = { options: %w[Yes No], expires_in: 1.day.to_i }
      private_poll = post_by(alice, "Members vote", poll: poll, local_only: true)
      open_poll = post_by(alice, "Open vote", poll: poll, local_only: false)
      deliveries.clear

      ActivityPub::DistributePollUpdateWorker.new.perform(private_poll.id)
      ActivityPub::DistributionWorker.new.perform(private_poll.id)
      ActivityPub::StatusUpdateDistributionWorker.new.perform(private_poll.id, { "updated_at" => Time.now.utc.iso8601 })
      expect(deliveries.jobs).to be_empty

      ActivityPub::DistributePollUpdateWorker.new.perform(open_poll.id)
      expect(deliveries.jobs).not_to be_empty
    end

    # Its address and time would go to the servers of all followers.
    it "has no notice that it was deleted, also when it was boosted" do
      ReblogService.new.call(reader.account, local_only)
      remote_account.follow!(reader.account)
      Fabricate(:relay, state: :accepted)
      deliveries.clear

      RemoveStatusService.new.call(local_only)
      expect(Status.exists?(local_only.id)).to be(false)
      expect(deliveries.jobs).to be_empty

      RemoveStatusService.new.call(federated)
      expect(deliveries.jobs).not_to be_empty
    end

    it "has no notice that a boost of it was undone" do
      boost = ReblogService.new.call(reader.account, local_only)
      remote_account.follow!(reader.account)
      deliveries.clear

      RemoveStatusService.new.call(boost)
      expect(deliveries.jobs).to be_empty
    end

    # A post could reach other servers before this gem kept it here.
    it "has the notice for servers that have a copy, and only for them" do
      reader_elsewhere = Fabricate(:account, domain: "copy.example", uri: "https://copy.example/users/eve", inbox_url: "https://copy.example/users/eve/inbox", protocol: :activitypub)
      Fabricate(:favourite, status: local_only, account: reader_elsewhere)
      deliveries.clear

      RemoveStatusService.new.call(local_only)
      expect(deliveries.jobs.map { |job| job["args"].last }).to eq([ reader_elsewhere.inbox_url ])
      expect(deliveries.jobs.first["args"].first).to include('"Delete"')
    end

    it "has no notice that it was pinned or unpinned" do
      author = { "Authorization" => "Bearer #{Fabricate(:accessible_access_token, resource_owner_id: alice.user.id, scopes: "write").token}" }
      distributions = ActivityPub::RawDistributionWorker
      distributions.clear

      { local_only => 0, federated => 2 }.each do |status, sent|
        %w[pin unpin].each do |action|
          post "/api/v1/statuses/#{status.id}/#{action}", headers: author
          expect(response).to have_http_status(:ok), "#{action}: #{response.status}"
        end
        expect(distributions.jobs.size).to eq(sent)
      end
    end

    it "has no notice about a quote in it when it is deleted" do
      quoted = post_by(reader.account, "Quote me")
      remote_account.follow!(reader.account)
      quotes = [ local_only, federated ].map { |status| Fabricate(:quote, status: status, quoted_status: quoted, state: :accepted) }

      deliveries.clear
      RemoveStatusService.new.call(quotes.first.status.reload)
      expect(deliveries.jobs).to be_empty

      RemoveStatusService.new.call(quotes.last.status.reload)
      expect(deliveries.jobs.map { |job| job["args"].first }.join).to include("QuoteAuthorization")
    end

    it "has no request to quote a remote post in it, which would carry its text" do
      quoted = Fabricate(:status, account: remote_account, uri: "https://remote.example/notes/1")
      quotes = [ local_only, federated ].map { |status| Fabricate(:quote, status: status, quoted_status: quoted, state: :pending) }
      deliveries.clear

      ActivityPub::QuoteRequestWorker.new.perform(quotes.first.id)
      expect(deliveries.jobs).to be_empty

      ActivityPub::QuoteRequestWorker.new.perform(quotes.last.id)
      expect(deliveries.jobs).not_to be_empty
    end
  end

  # Apps that don't know the choice leave it out.
  it "keeps an answer and a boost local-only when the app says nothing about it" do
    expect(post_by(alice, "See you there", thread: local_only)).to be_local_only
    expect(post_by(alice, "See you there", thread: federated)).not_to be_local_only

    expect(ReblogService.new.call(alice, local_only)).to be_local_only
    expect(ReblogService.new.call(alice, federated)).not_to be_local_only
  end

  it "is not the top post of a shared annual report" do
    report = instance_double(GeneratedAnnualReport, status_ids: [ local_only.id, federated.id ])
    expect(AnnualReportsPresenter.new([ report ]).statuses).to contain_exactly(federated)

    local_only.status_stat.update!(reblogs_count: 9)
    federated.status_stat.update!(reblogs_count: 1)
    top = AnnualReport::TopStatuses.new(alice, Time.current.year).generate
    expect(top.dig(:top_statuses, :by_reblogs)).to eq(federated.id.to_s)
  end
end
