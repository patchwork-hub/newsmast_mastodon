# frozen_string_literal: true

require "rails_helper"

# Search through the database, which Mastodon uses without Elasticsearch and
# falls back to when it fails. The indexed path is covered by the search job
# in .github/workflows/upgrade-verification.yml.
RSpec.describe "Account and hashtag search", type: :integration do
  before { require_host! }

  # Mastodon's default registrations_mode, 'none', creates users unapproved,
  # and search leaves those out.
  def searchable(name, **attributes)
    Fabricate(:account, username: name, **{ display_name: "Harbor #{name}" }.merge(attributes))
      .tap { |account| account.user.update_column(:approved, true) }
  end

  # bin/check-method-drift doesn't cover constants, so a condition upstream
  # adds to these queries has to be copied by hand.
  %w[BASIC_SEARCH_SQL ADVANCED_SEARCH_WITH_FOLLOWING ADVANCED_SEARCH_WITHOUT_FOLLOWING].each do |name|
    it "differs from Mastodon's #{name} only by the banned filter" do
      ours = NewsmastMastodon::Concerns::AccountSearchConcern.const_get(name)

      expect(ours).to include(" AND accounts.is_banned = FALSE")
      expect(ours.sub(" AND accounts.is_banned = FALSE", "")).to eq(Account::Search.const_get(name))
    end
  end

  [ false, true ].each do |local_only|
    context "with local_only: #{local_only}" do
      it "leaves out banned accounts and accounts that asked to be deleted" do
        allowed = searchable("allowed")
        viewer = searchable("viewer", display_name: "Someone else")
        searchable("banned", is_banned: true)
        searchable("leaving", requested_deletion_at: Time.now.utc)

        [ nil, viewer ].each do |account|
          expect(AccountSearchService.new.call("harbor", account, limit: 10, local_only: local_only)).to eq([ allowed ])
        end
      end
    end
  end

  it "does not import banned accounts when the search indexes are deployed" do
    allowed = searchable("allowed")
    banned = searchable("banned", is_banned: true)
    imported = Importer::AccountsIndexImporter.new(batch_size: 1, executor: nil).send(:scope)

    expect(imported).to include(allowed)
    expect(imported).not_to include(banned)
  end

  # An earlier override filtered hashtags on a field the index doesn't have,
  # so only exact matches were ever found.
  it "leaves hashtag search to Mastodon" do
    expect(TagSearchService.instance_method(:from_elasticsearch).owner).to eq(TagSearchService)
  end
end
