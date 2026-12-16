# frozen_string_literal: true

require_relative "support/browser_helper"

RSpec.describe "Filters and search" do
  let(:alice) { local_account("alice") }

  before { as_a_logged_in_user }

  it "hides posts with a filtered keyword from the feeds" do
    bob.account.follow!(alice)
    filter_keyword("casino")
    post_by(alice, "An ordinary post")
    post_by(alice, "Visit my casino now")
    expect(Status.find_by(text: "Visit my casino now")).to have_attributes(is_banned: true, sensitive: true)

    %w[/home /public/local].each do |path|
      open_page path
      expect(page).to have_post("An ordinary post")
      expect(page).to have_no_content("Visit my casino now").and have_no_content("Sensitive content!!!")
    end
  end

  it "hides posts with a filtered hashtag, and no longer suggests the hashtag" do
    filter_keyword("#casino", type: "hashtag")
    post_by(alice, "An ordinary post")
    post_by(alice, "Come and play #casino")
    open_page "/public/local"
    expect(page).to have_post("An ordinary post").and have_no_content("Come and play")
    expect(Tag.find_by(name: "casino")).to have_attributes(listable: false, trendable: false)
  end

  it "finds accounts, but not banned ones" do
    local_account("gardener", display_name: "Gardener One")
    local_account("gardener_two", display_name: "Gardener Two", is_banned: true)
    open_page "/search?q=gardener&type=accounts"
    expect(page).to have_content("Gardener One").and have_no_content("Gardener Two")
  end
end
