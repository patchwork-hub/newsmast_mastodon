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
  end
end
