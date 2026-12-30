# frozen_string_literal: true

# Needs a Mastodon host: standalone, these examples are pending.
require "rails_helper"

RSpec.describe "DraftedStatuses", type: :request do
  let(:user) { u = Fabricate(:user); u.update_column(:approved, true); u }
  let(:client_app) { Fabricate(:application, scopes: token_scopes) }
  let(:token_scopes) { "read write follow push profile admin:read admin:write read:statuses write:statuses write:conversations" }
  let(:token)   { Fabricate(:accessible_access_token, resource_owner_id: user.id, application: client_app, scopes: token_scopes) }
  let(:headers) { { "Authorization" => "Bearer #{token.token}" } }

  let(:drafts) { user.account.patchwork_drafted_statuses }
  let(:posts) { user.account.statuses }
  let(:media) { Fabricate(:media_attachment, account: user.account, file: Rails.root.join("spec/fixtures/files/attachment.jpg").open) }

  before { Sidekiq::Testing.fake! if mastodon_host_loaded? }

  # A draft saved the way the app saves it, with the attachment.
  def save_draft(text: "Original draft", media_ids: [ media.id ])
    post "/api/v1/drafted_statuses", headers: headers, params: { status: text, media_ids: media_ids }
    expect(response).to have_http_status(:ok)
    drafts.find(response.parsed_body["id"])
  end

  # Nothing of a rejected request may remain: the draft is readable as it was,
  # nothing was posted and nothing was queued for delivery.
  def expect_untouched(draft)
    expect(posts.count).to eq(0)
    expect(DistributionWorker.jobs).to be_empty
    expect(ActivityPub::DistributionWorker.jobs).to be_empty
    expect(drafts.ids).to eq([ draft.id ])
    expect(media.reload).to have_attributes(patchwork_drafted_status_id: draft.id, status_id: nil)

    get "/api/v1/drafted_statuses/#{draft.id}", headers: headers
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.dig("params", "text")).to eq("Original draft")
    expect(response.parsed_body["media_attachments"].pluck("id")).to eq([ media.id.to_s ])
  end

  def create_draft(text: "Hello draft #{SecureRandom.hex(4)}")
    NewsmastMastodon::DraftedStatus.create!(
      account: user.account,
      params:  { status: text }
    )
  end

  it "POST /api/v1/drafted_statuses creates a draft and returns the serialized draft" do
    require_host!
    post "/api/v1/drafted_statuses",
      headers: headers,
      params: { status: "My draft post" }

    expect(response).to have_http_status(:ok)
  end

  it "GET /api/v1/drafted_statuses lists drafts grouped by date" do
    require_host!
    draft = save_draft
    NewsmastMastodon::DraftedStatus.create!(account: Fabricate(:user).account, params: { text: "Not yours" })

    get "/api/v1/drafted_statuses", headers: headers

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.map { |day| [ day["date"], day["datas"].pluck("id") ] }).to eq([ [ draft.created_at.to_date.iso8601, [ draft.id.to_s ] ] ])
  end

  it "GET /api/v1/drafted_statuses/:id shows a single draft" do
    require_host!
    draft = create_draft

    get "/api/v1/drafted_statuses/#{draft.id}", headers: headers

    expect(response).to have_http_status(:ok)
  end

  it "PATCH /api/v1/drafted_statuses/:id updates draft params" do
    require_host!
    draft = save_draft

    patch "/api/v1/drafted_statuses/#{draft.id}", headers: headers, params: { status: "Updated draft", media_ids: [ media.id ] }

    expect(response).to have_http_status(:ok)
    expect(drafts.count).to eq(1)
    expect(drafts.first.params["text"]).to eq("Updated draft")
    expect(media.reload.patchwork_drafted_status_id).to eq(drafts.first.id)
    expect(posts.count).to eq(0)
  end

  it "PATCH /api/v1/drafted_statuses/:id edits a draft of an account that is at the limit" do
    require_host!
    draft = save_draft
    stub_const("NewsmastMastodon::DraftedStatus::TOTAL_LIMIT", 1)

    patch "/api/v1/drafted_statuses/#{draft.id}", headers: headers, params: { status: "Updated draft" }

    expect(response).to have_http_status(:ok)
    expect(drafts.map { |d| d.params["text"] }).to eq([ "Updated draft" ])
  end

  {
    "text that is too long" => -> { { status: "a" * 100_000 } },
    "an attachment that doesn't exist" => -> { { status: "Updated draft", media_ids: [ "1" ] } }
  }.each do |reason, params|
    it "PATCH /api/v1/drafted_statuses/:id keeps the draft when the edit has #{reason}" do
      require_host!
      draft = save_draft

      patch "/api/v1/drafted_statuses/#{draft.id}", headers: headers, params: instance_exec(&params)

      expect(response).to have_http_status(:unprocessable_entity)
      expect_untouched(draft)
    end
  end

  it "DELETE /api/v1/drafted_statuses/:id destroys the draft" do
    require_host!
    draft = create_draft

    delete "/api/v1/drafted_statuses/#{draft.id}", headers: headers

    expect(response).to have_http_status(:ok)
    expect(NewsmastMastodon::DraftedStatus.exists?(draft.id)).to be false
  end

  it "POST /api/v1/drafted_statuses/:id/publish publishes the draft to a status" do
    require_host!
    draft = save_draft

    post "/api/v1/drafted_statuses/#{draft.id}/publish", headers: headers, params: { status: "Final text", media_ids: [ media.id ] }

    expect(response).to have_http_status(:ok)
    expect(posts.count).to eq(1)
    expect(response.parsed_body["id"]).to eq(posts.first.id.to_s)
    expect(posts.first.text).to eq("Final text")
    expect(posts.first.media_attachments).to eq([ media ])
    expect(drafts.count).to eq(0)
    expect(DistributionWorker.jobs.pluck("args")).to eq([ [ posts.first.id ] ])
  end

  it "POST /api/v1/drafted_statuses/:id/publish queues delivery only once the post is committed" do
    require_host!
    draft = save_draft
    outside = ApplicationRecord.connection.open_transactions
    depths = []
    allow(DistributionWorker).to receive(:perform_async) { depths << ApplicationRecord.connection.open_transactions }

    post "/api/v1/drafted_statuses/#{draft.id}/publish", headers: headers, params: { status: "Final text" }

    expect(response).to have_http_status(:ok)
    expect(depths).to eq([ outside ])
  end

  it "POST /api/v1/drafted_statuses/:id/publish schedules the draft when a time is given" do
    require_host!
    draft = save_draft

    post "/api/v1/drafted_statuses/#{draft.id}/publish", headers: headers, params: { status: "Later", media_ids: [ media.id ], scheduled_at: 1.day.from_now.iso8601 }

    expect(response).to have_http_status(:ok)
    expect(user.account.scheduled_statuses.map { |scheduled| scheduled.params["text"] }).to eq([ "Later" ])
    expect(drafts.count).to eq(0)
    expect(posts.count).to eq(0)
  end

  {
    "no content" => -> { {} },
    "text that is too long" => -> { { status: "a" * 100_000 } },
    "an attachment that doesn't exist" => -> { { status: "Final text", media_ids: [ "1" ] } },
    "a scheduled time that is too soon" => -> { { status: "Final text", scheduled_at: 1.minute.from_now.iso8601 } }
  }.each do |reason, params|
    it "POST /api/v1/drafted_statuses/:id/publish keeps the draft when it is rejected for #{reason}" do
      require_host!
      draft = save_draft

      post "/api/v1/drafted_statuses/#{draft.id}/publish", headers: headers, params: instance_exec(&params)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(user.account.scheduled_statuses.count).to eq(0)
      expect_untouched(draft)
    end
  end

  it "POST /api/v1/drafted_statuses/:id/publish keeps the draft and names the accounts it would unexpectedly mention" do
    require_host!
    draft = save_draft
    mentioned = Fabricate(:user).tap { |other| other.update_column(:approved, true) }.account

    post "/api/v1/drafted_statuses/#{draft.id}/publish",
      headers: headers,
      params: { status: "Hello @#{mentioned.username}", allowed_mentions: [ user.account.id ] }

    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body["unexpected_accounts"].pluck("id")).to eq([ mentioned.id.to_s ])
    expect_untouched(draft)
  end

  # The author confirms the mention by sending this account's ID back.
  it "POST /api/v1/drafted_statuses/:id/publish keeps an account that it looked up for a rejected post" do
    require_host!
    draft = save_draft
    allow_any_instance_of(ResolveAccountService).to receive(:call) do
      Fabricate(:account, username: "new", domain: "remote.example", protocol: :activitypub, inbox_url: "https://remote.example/inbox")
    end
    params = { status: "Hello @new@remote.example", media_ids: [ media.id ], allowed_mentions: [ user.account.id ] }

    post "/api/v1/drafted_statuses/#{draft.id}/publish", headers: headers, params: params

    expect(response).to have_http_status(:unprocessable_entity)
    found = Account.find_by!(username: "new", domain: "remote.example")
    expect(response.parsed_body["unexpected_accounts"].pluck("id")).to eq([ found.id.to_s ])
    expect_untouched(draft)

    post "/api/v1/drafted_statuses/#{draft.id}/publish", headers: headers, params: params.merge(allowed_mentions: [ found.id ])

    expect(response).to have_http_status(:ok)
    expect(posts.count).to eq(1)
    expect(drafts.count).to eq(0)
  end

  it "POST /api/v1/drafted_statuses/:id/publish posts once when two requests publish the same draft" do
    require_host!
    draft = save_draft
    # The second request found the draft just before the first one removed it.
    allow_any_instance_of(PostStatusService).to receive(:validate_media!).and_wrap_original do |original|
      original.call.tap { NewsmastMastodon::DraftedStatus.where(id: draft.id).delete_all }
    end

    post "/api/v1/drafted_statuses/#{draft.id}/publish", headers: headers, params: { status: "Final text" }

    expect(response).to have_http_status(:not_found)
    expect(posts.count).to eq(0)
  end

  # Mastodon hides from a spammer that a post was dropped. A draft that stays
  # behind would tell. The automatic report must survive.
  it "POST /api/v1/drafted_statuses/:id/publish removes the draft of a post dropped as spam" do
    require_host!
    draft = save_draft
    allow_any_instance_of(Antispam).to receive(:considered_spam?).and_return(true)

    post "/api/v1/drafted_statuses/#{draft.id}/publish", headers: headers, params: { status: "Spam" }

    expect(response).to have_http_status(:ok)
    expect(Report.where(target_account: user.account).count).to eq(1)
    expect(posts.count).to eq(0)
    expect(drafts.count).to eq(0)
  end

  it "POST /api/v1/drafted_statuses/:id/publish doesn't touch another account's draft" do
    require_host!
    other = NewsmastMastodon::DraftedStatus.create!(account: Fabricate(:user).account, params: { text: "Not yours" })

    post "/api/v1/drafted_statuses/#{other.id}/publish", headers: headers, params: { status: "Mine now" }

    expect(response).to have_http_status(:not_found)
    expect(NewsmastMastodon::DraftedStatus.exists?(other.id)).to be(true)
    expect(posts.count).to eq(0)
  end

  it "POST /api/v1/drafted_statuses exceeding TOTAL_LIMIT (300) returns an error" do
    require_host!
    stub_const("NewsmastMastodon::DraftedStatus::TOTAL_LIMIT", 0)

    post "/api/v1/drafted_statuses",
      headers: headers,
      params: { status: "Over limit" }

    expect(response).to have_http_status(:unprocessable_entity)
  end

  it "POST /api/v1/drafted_statuses exceeding DAILY_LIMIT (25) returns an error" do
    require_host!
    stub_const("NewsmastMastodon::DraftedStatus::DAILY_LIMIT", 0)

    post "/api/v1/drafted_statuses",
      headers: headers,
      params: { status: "Over daily limit" }

    expect(response).to have_http_status(:unprocessable_entity)
  end
end
