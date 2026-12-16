# frozen_string_literal: true

require "rails_helper"

RSpec.describe NewsmastMastodon::Concerns::TagConcern, type: :model do
  it "overrides tag matching via the self.prepended hook" do
    # The concern patches singleton class methods via self.prepended
    expect(described_class).to respond_to(:prepended)
  end

  describe "in Mastodon" do
    before { require_host! }

    # An unsaved tag made the edit of a remote post fail as a whole.
    it "skips a name that is not a hashtag and keeps the others" do
      yielded = []

      expect(Tag.find_or_create_by_names([ "#2024", "harbor" ]) { |tag| yielded << tag }.map(&:name)).to eq([ "harbor" ])
      expect(yielded.map(&:name)).to eq([ "harbor" ])
    end

    # Elasticsearch rejects a post with a longer one (Mastodon 4.7.9).
    it "skips a hashtag that is too long to be indexed" do
      expect(Tag.find_or_create_by_names([ "a" * 513, "b" * 512 ]).map { |tag| tag.name.length }).to eq([ 512 ])
    end

    it "processes a remote post with a hashtag that is too long, without that hashtag" do
      status = Fabricate(:status, account: Fabricate(:account, domain: "remote.example"))
      ProcessHashtagsService.new.call(status, [ "a" * 600, "harbor" ])

      expect(status.reload.tags.map(&:name)).to eq([ "harbor" ])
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
