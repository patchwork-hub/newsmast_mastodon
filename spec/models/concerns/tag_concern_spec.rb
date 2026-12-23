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
