# frozen_string_literal: true

require_relative "support/browser_helper"

RSpec.describe "Feeds" do
  let(:alice) { local_account("alice") }

  before { as_a_logged_in_user }

  it "shows new posts of followed accounts at home" do
    bob.account.follow!(alice)
    post_by(alice, "Already there")
    open_page "/home"
    expect(page).to have_post("Already there")

    # Arrives over the streaming server, without a reload.
    post_by(alice, "Just arrived")
    expect(page).to have_post("Just arrived")
  end

  it "shows a boost at home" do
    bob.account.follow!(alice)
    original = post_by(local_account("carol"), "Worth a boost")
    ReblogService.new.call(alice, original)
    open_page "/home"
    expect(page).to have_post("Worth a boost").and have_css(".status__prepend", text: "boosted")
  end

  it "shows public posts, without replies and unlisted ones" do
    first = post_by(alice, "For the public feed")
    post_by(local_account("carol"), "An answer", thread: first)
    post_by(alice, "Quiet words", visibility: "unlisted")
    open_page "/public/local"
    expect(page).to have_post("For the public feed")
    expect(page).to have_no_post("An answer").and have_no_post("Quiet words")
  end

  it "shows the posts of a list" do
    bob.account.follow!(alice)
    list = Fabricate(:list, account: bob.account, title: "Friends")
    list.accounts << alice
    post_by(alice, "For the list")
    open_page "/lists/#{list.id}"
    expect(page).to have_content("Friends").and have_post("For the list")
  end

  it "shows the posts with a hashtag" do
    post_by(alice, "About #gardening today")
    post_by(alice, "About nothing")
    open_page "/tags/gardening"
    expect(page).to have_post("About #gardening today").and have_no_post("About nothing")
  end

  it "shows the posts of a profile" do
    post_by(alice, "My own words")
    post_by(alice, "My answer", thread: post_by(local_account("carol"), "A question"))
    open_page "/@alice"
    expect(page).to have_post("My own words").and have_no_post("My answer")
  end

  it "keeps bookmarks" do
    status = post_by(alice, "Keep this one")
    open_page "/@alice/#{status.id}"
    within(".detailed-status__action-bar") { click_on "Bookmark" }
    expect(page).to have_css(".detailed-status__action-bar .bookmark-icon.active")
    open_page "/bookmarks"
    expect(page).to have_post("Keep this one")
  end

  it "shows popular posts" do
    status = post_by(alice, "Everybody likes this", language: "en")
    Fabricate(:status_trend, status: status, account: alice, allowed: true, rank: 1, score: 10, language: "en")
    open_page "/explore"
    expect(page).to have_post("Everybody likes this")
  end

  it "shows mentions, follows and favourites in the notifications" do
    status = post_by(bob.account, "Say something")
    post_by(alice, "Hello @bob")
    FollowService.new.call(alice, bob.account)
    FavouriteService.new.call(alice, status)
    open_page "/notifications"
    expect(page).to have_content("followed you").and have_content("favorited your post").and have_post("Hello @bob")
  end
end
