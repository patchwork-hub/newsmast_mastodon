# frozen_string_literal: true

require "rails_helper"

RSpec.describe NewsmastMastodon::Concerns::TagConcern, type: :model do
  it "overrides tag matching via the self.prepended hook" do
    # The concern patches singleton class methods via self.prepended
    expect(described_class).to respond_to(:prepended)
  end

  it "keeps and yields valid tags around an invalid name" do
    model = Class.new do
      def self.create!(name:, **)
        raise ActiveRecord::RecordInvalid if name == "2024"

        name
      end
    end
    stub_const("Tag", model)
    stub_const("Tag::HASHTAG_LENGTH_LIMIT", 512)
    stub_const("Tag::HASHTAG_INVALID_CHARS_RE", /#/)
    model.prepend(described_class)
    allow(model).to receive(:matching_name).and_return([])

    yielded = []
    tags = model.find_or_create_by_names(%w[harbor 2024 sea harbor]) { |tag| yielded << tag }
    expect(tags).to eq(%w[harbor sea])
    expect(yielded).to eq(tags)
  end

  describe "in Mastodon" do
    before { require_host! }

    it "skips invalid hashtags without losing the other tags" do
      expect(Tag.find_or_create_by_names([ "harbor", "#2024", "sea" ]).map(&:name)).to eq(%w[harbor sea])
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

      tag.update!(listable: false)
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
