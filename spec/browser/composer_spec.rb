# frozen_string_literal: true

require_relative "support/browser_helper"

RSpec.describe "The composer" do
  before do |example|
    # Login opens the app and can cache /api/v2/instance before the example starts.
    server_setting("Long posts", true, optional_value: "1200") if example.metadata[:long_posts]
    as_a_logged_in_user
  end

  def authored_posts
    Status.where(account_id: bob.account.id)
  end

  def choose_local_only
    within(".compose-form") { click_on "Federated" }
    find(".privacy-dropdown__option", text: "Restrict this post only to my instance").click
  end

  it "posts, edits and deletes" do
    unrelated = Fabricate(:status, text: "An unrelated post")
    open_page root_path
    compose "The first text"
    publish
    expect(page).to have_post("The first text")

    posted = authored_posts.sole
    expect(posted.text).to eq("The first text")
    open_status posted
    open_menu_and_click "Edit"
    compose "The second text"
    within(".compose-form") { click_on "Update" }
    expect(page).to have_post("The second text").and have_no_post("The first text")
    expect(authored_posts.sole).to have_attributes(id: posted.id, text: "The second text")

    open_menu_and_click "Delete"
    within(".modal-root__container") { click_on "Delete" }
    expect(page).to have_no_post("The second text")
    expect(authored_posts).to be_empty
    expect(unrelated.reload.text).to eq("An unrelated post")
  end

  it "sends a post to other servers unless the author keeps it local" do
    server_setting("Local only posts", true)
    allow(ActivityPub::DistributionWorker).to receive(:perform_async).and_call_original
    open_page root_path
    compose "For everybody"
    publish
    expect(page).to have_post("For everybody")
    shared = authored_posts.find_by!(text: "For everybody")
    expect(shared).to_not be_local_only
    expect(ActivityPub::DistributionWorker).to have_received(:perform_async).with(shared.id)

    choose_local_only
    within(".compose-form") { expect(page).to have_button("Local Only") }
    compose "Only for us"
    publish
    # The publish request can outlast Capybara's local default. Match Mastodon's CI wait.
    expect(page).to have_css(".status__content__text", text: "Only for us", wait: 8)
    kept = authored_posts.find_by!(text: "Only for us")
    expect(kept).to be_local_only
    expect(ActivityPub::DistributionWorker).to_not have_received(:perform_async).with(kept.id)
  end

  it "marks a local only post on its page, and keeps it local after an edit" do
    server_setting("Local only posts", true)
    allow(ActivityPub::StatusUpdateDistributionWorker).to receive(:perform_async)
    status = post_by(bob.account, "Only for us", local_only: true)
    open_status status
    expect(page).to have_css(".detailed-status__meta .icon-link-off-icon")

    open_menu_and_click "Edit"
    within(".compose-form") { expect(page).to have_button("Local Only", disabled: true) }
    compose "Still only for us"
    within(".compose-form") { click_on "Update" }
    expect(page).to have_post("Still only for us")
    expect(status.reload).to be_local_only
    expect(ActivityPub::StatusUpdateDistributionWorker).to_not have_received(:perform_async)
  end

  it "keeps a reply to a local only post local, and then goes back to the author's choice" do
    server_setting("Local only posts", true)
    open_status post_by(bob.account, "Only for us", local_only: true)
    within(".detailed-status__wrapper, .detailed-status__action-bar", match: :first) { expect(page).to have_content("Only for us") }
    find(".detailed-status__action-bar").click_on "Reply"
    within(".compose-form") { expect(page).to have_button("Local Only") }
    compose "My answer"
    within(".compose-form") { click_on "Reply" }
    expect(page).to have_post("My answer")
    expect(authored_posts.find_by!(text: "My answer")).to be_local_only

    within(".compose-form") { expect(page).to have_button("Federated") }
  end

  it "keeps a local only post local when it is redrafted" do
    server_setting("Local only posts", true)
    open_status post_by(bob.account, "Only for us", local_only: true)
    open_menu_and_click "Delete & re-draft"
    within(".modal-root__container") { click_on "Delete & redraft" }
    within(".compose-form") { expect(page).to have_button("Local Only") }
    compose "Again only for us"
    publish
    expect(page).to have_post("Again only for us")
    expect(authored_posts.sole).to have_attributes(text: "Again only for us", local_only: true)
  end

  it "offers no choice when local only posts are off" do
    server_setting("Local only posts", false)
    open_page root_path
    within(".compose-form") do
      expect(page).to have_css(".compose-form__dropdowns").and have_css(".character-counter", text: "500")
      expect(page).to have_no_button("Federated")
    end
  end

  it "accepts posts up to the length that the server allows", :long_posts do
    open_page root_path
    within(".compose-form") { expect(page).to have_css(".character-counter", text: /\A1200\z/) }
    text = "long " * 200
    compose text.strip
    within(".compose-form") { expect(page).to have_css(".character-counter", text: /\A201\z/) }
    publish
    expect(page).to have_css(".status__content__text", text: "long long")
    expect(authored_posts.sole.text).to eq(text.strip)

    compose "x" * 1201
    within(".compose-form") do
      expect(page).to have_css(".character-counter--over", text: "-1")
      expect(page).to have_button("Post", disabled: true)
    end
  end

  it "refuses a post with a hashtag that the moderators turned off" do
    Fabricate(:tag, name: "unwanted", usable: false)
    # The browser logs every answer of 4xx.
    ignore_js_error(/status of 422/)
    open_page root_path
    compose "This has #unwanted in it"
    publish
    expect(page).to have_content("contained a disallowed hashtag: unwanted")
    expect(authored_posts).to be_empty
  end

  it "posts a picture", :attachment_processing do
    open_page root_path
    within(".compose-form") do
      attach_file("file-upload-input", file_fixture("attachment.jpg"), make_visible: true)
      expect(page).to have_css(".compose-form__upload")
    end
    compose "With a picture"
    publish
    # Mastodon's reminder about a missing description.
    click_on "Post anyway"
    expect(page).to have_post("With a picture").and have_css(".status .media-gallery__item img")
    expect(authored_posts.sole.media_attachments.count).to eq(1)
  end

  def open_status(status)
    open_page "/@#{status.account.acct}/#{status.id}"
    expect(page).to have_css(".detailed-status")
  end

  def open_menu_and_click(label)
    within(".detailed-status__action-bar") { click_on "More" }
    within(".dropdown-menu") { click_on label, exact: true }
  end
end
