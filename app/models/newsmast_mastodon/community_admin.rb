# frozen_string_literal: true

module NewsmastMastodon
  class CommunityAdmin < ApplicationRecord
    self.table_name = "patchwork_communities_admins"

    belongs_to :community, foreign_key: "patchwork_community_id", optional: true, class_name: "NewsmastMastodon::Community"
    belongs_to :account, foreign_key: "account_id", optional: true

    enum :account_status, active: 0, suspended: 1, deleted: 2

    def self.grouped_account_ids
      # The dashboard owns both tables. Do not cache missing schema as an empty group.
      return [] unless table_exists? && Community.table_exists?

      Rails.cache.fetch("grouped_admin_account_ids", expires_in: 1.hour) do
        joins(:community)
          .where(is_boost_bot: true, account_status: :active, community: { channel_type: :channel_feed })
          .distinct.pluck(:account_id)
      end
    end
  end
end
