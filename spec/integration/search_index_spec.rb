# frozen_string_literal: true

require "rails_helper"

# What the gem's copies of Mastodon's two post indexes are for.
RSpec.describe "Posts in the search indexes", type: :integration do
  before { require_host! }

  %w[StatusesIndex PublicStatusesIndex].each do |index|
    it "leaves posts with a filtered word out of #{index}" do
      allowed = Fabricate(:status, account: Fabricate(:account, indexable: true))
      banned = Fabricate(:status, account: allowed.account)
      banned.update_column(:is_banned, true)

      expect(Object.const_get(index).adapter.default_scope.where(id: [ allowed.id, banned.id ])).to eq([ allowed ])
    end

    # Search servers refuse a record with a very long word in it, so the
    # hashtag would take its post with it.
    it "indexes a post without its too long hashtag in #{index}" do
      status = Fabricate(:status)
      status.tags << [ Fabricate(:tag, name: "harbor"), too_long_tag ]

      expect(Object.const_get(index).compose(status)["tags"]).to eq([ "harbor" ])
    end
  end

  it "leaves too long and unlisted hashtags out of TagsIndex" do
    allowed = Fabricate(:tag, name: "h" * Tag::HASHTAG_LENGTH_LIMIT)
    unlisted = Fabricate(:tag, name: "harbor", listable: false)

    expect(TagsIndex.adapter.default_scope.where(id: [ allowed, unlisted, too_long_tag ].map(&:id))).to eq([ allowed ])
  end

  # Mastodon accepted these before it had a limit.
  def too_long_tag = Tag.new(name: "h" * (Tag::HASHTAG_LENGTH_LIMIT + 1)).tap { |tag| tag.save!(validate: false) }
end
