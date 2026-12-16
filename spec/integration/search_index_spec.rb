# frozen_string_literal: true

require "rails_helper"

# Elasticsearch rejects a whole post when one of its hashtags is too long, and
# stops the import it is part of. Since 4.7.9, Mastodon leaves those hashtags
# out (the engine installs its own copies of the two status indexes). The test
# can't run on an older Mastodon, which has no Tag.indexable.
RSpec.describe "Hashtags in the search indexes", type: :integration do
  before { require_host! }

  let(:long) { Tag.new(name: "a" * 600, display_name: "a" * 600).tap { |tag| tag.save!(validate: false) } }
  let(:normal) { Fabricate(:tag, name: "harbor", display_name: "Harbor") }

  %w[StatusesIndex PublicStatusesIndex].each do |index|
    it "indexes a post in #{index} without a hashtag that is too long" do
      status = Fabricate(:status, tags: [ long, normal ])

      expect(Object.const_get(index).root.compose(status, fields: [ :tags ])).to eq("tags" => [ "Harbor" ])
    end
  end

  it "leaves a hashtag that is too long out of the hashtag index" do
    indexed = TagsIndex.adapter.default_scope.where(id: [ long.id, normal.id ])

    expect(indexed).to eq([ normal ])
  end
end
