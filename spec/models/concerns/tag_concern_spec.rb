# frozen_string_literal: true

require "rails_helper"

RSpec.describe NewsmastMastodon::Concerns::TagConcern, type: :model do
  it "overrides tag matching via the self.prepended hook" do
    # The concern patches singleton class methods via self.prepended
    expect(described_class).to respond_to(:prepended)
  end

  describe "in Mastodon" do
    before { require_host! }

    # Mastodon's services skip a hashtag that raises RecordInvalid. An unsaved
    # tag made the edit of a remote post fail as a whole.
    it "raises on a name that is not a hashtag instead of returning an unsaved tag" do
      expect { Tag.find_or_create_by_names([ "#2024" ]) }.to raise_error(ActiveRecord::RecordInvalid)
    end

    # A post with such a hashtag is still posted, without the hashtag. A search
    # server refuses to index a very long one, and everything queued with it.
    it "leaves out a new hashtag that is too long, and keeps the others" do
      longest = "h" * Tag::HASHTAG_LENGTH_LIMIT

      expect(Tag.find_or_create_by_names([ "#{longest}h", longest, "harbor" ]).map(&:name)).to eq([ longest, "harbor" ])
      expect(Tag.new(name: "#{longest}h")).not_to be_valid
    end

    it "still finds a hashtag from before the limit" do
      tag = Tag.new(name: "h" * (Tag::HASHTAG_LENGTH_LIMIT + 1)).tap { |old| old.save!(validate: false) }

      expect(Tag.find_or_create_by_names([ tag.name ])).to eq([ tag ])
    end

    it "creates a hashtag once and finds it again when it is banned" do
      tag = Tag.find_or_create_by_names([ "Harbor" ]).first
      tag.update!(listable: false)

      expect(Tag.find_or_create_by_names([ "harbor" ])).to eq([ tag ])
      expect(Tag.matching_name("harbor")).to be_empty
    end

    it "finds the hashtag that another process created at the same time" do
      tag = Fabricate(:tag, name: "harbor")
      calls = 0
      allow(Tag).to receive(:matching_name).and_wrap_original { |original, *args| (calls += 1) == 1 ? Tag.none : original.call(*args) }
      allow(Tag).to receive(:create!).and_raise(ActiveRecord::RecordNotUnique)

      expect(Tag.find_or_create_by_names([ "harbor" ])).to eq([ tag ])
    end
  end
end
