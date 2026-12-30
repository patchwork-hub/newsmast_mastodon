# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Content filters on edited posts", type: :integration do
  let(:author) { Fabricate(:account) }
  let(:remote_author) { Fabricate(:account, domain: "example.com", uri: "https://example.com/users/ann") }
  let(:channels) { instance_double(NewsmastMastodon::ReblogChannelsService, call: true) }

  before do
    require_host!
    NewsmastMastodon::ServerSetting.where(name: "Content filters").first_or_initialize.update!(value: true)
    RedisConnection.with { |redis| redis.hset("content_filters", "casino", { keyword: "casino", filter_type: "both", is_active: true }.to_json) }
    allow(NewsmastMastodon::ReblogChannelsService).to receive(:new).and_return(channels)
    allow(ENV).to receive(:fetch).and_call_original
    allow(ENV).to receive(:fetch).with("MAIN_CHANNEL", nil).and_return("true")
  end

  def edit(status, text)
    Sidekiq::Testing.inline! { UpdateStatusService.new.call(status, status.account_id, text: text) }
    status.reload
  end

  def remote_edit(status, content, tag: [])
    note = { "@context": "https://www.w3.org/ns/activitystreams", id: status.uri, type: "Note", content: content, tag: tag,
             updated: Time.now.utc.iso8601 }.deep_stringify_keys
    activity = { "id" => "#{status.uri}#update", "type" => "Update", "actor" => remote_author.uri, "object" => note }
    Sidekiq::Testing.inline! { ActivityPub::ProcessStatusUpdateService.new.call(status, activity, note) }
    status.reload
  end

  it "hides a post when an edit adds a filtered word" do
    status = Fabricate(:status, account: author, text: "Good evening")
    expect(edit(status, "Visit the casino tonight")).to have_attributes(text: "Visit the casino tonight", is_banned: true, sensitive: true, spoiler_text: "Sensitive content!!!")
    expect(Status.without_banned).to_not include(status)
  end

  it "hides a post when an edit adds a filtered hashtag" do
    status = Fabricate(:status, account: author, text: "Good evening")
    expect(edit(status, "Good evening #casino")).to have_attributes(is_banned: true)
  end

  it "leaves other edits alone, and doesn't boost them to the channels again" do
    status = Fabricate(:status, account: author, text: "Good evening")
    expect(edit(status, "Good morning")).to have_attributes(text: "Good morning", is_banned: false, spoiler_text: "")
    expect(channels).to_not have_received(:call)

    NewsmastMastodon::BanStatusWorker.new.perform(status.id)
    expect(channels).to have_received(:call).once
  end

  it "hides a post from another server when its author adds a filtered word or hashtag" do
    word, hashtag, harmless = Array.new(3) do |number|
      Fabricate(:status, account: remote_author, uri: "https://example.com/notes/#{number}", text: "Good evening")
    end
    expect(remote_edit(word, "<p>Visit the casino tonight</p>")).to have_attributes(is_banned: true)
    expect(remote_edit(hashtag, "<p>Good evening</p>", tag: [ { type: "Hashtag", name: "#casino", href: "https://example.com/tags/casino" } ])).to have_attributes(is_banned: true)
    expect(remote_edit(harmless, "<p>Good morning</p>")).to have_attributes(text: "<p>Good morning</p>", is_banned: false)
    expect(channels).to_not have_received(:call)
  end
end
