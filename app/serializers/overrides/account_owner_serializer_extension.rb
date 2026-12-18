# frozen_string_literal: true

# Adds the human owner of a brand/organization account to account JSON:
#
#   "owner": { "first_name": "Jane", "last_name": "Doe", "authenticated": true }
#
# The key is only present when BRAND_ACCOUNT_OWNERSHIP_ENABLED is on and the
# account is local, available and has an owner name.
module Overrides::AccountOwnerSerializerExtension
  extend ActiveSupport::Concern

  included do
    attribute :owner, if: :show_owner?
  end

  def owner
    account_owner_summary
  end

  def show_owner?
    account_owner_summary.present?
  end

  private

  def account_owner_summary
    return @account_owner_summary if defined?(@account_owner_summary)

    @account_owner_summary =
      if NewsmastMastodon::BrandAccountOwnershipConfig.enabled? && object.local? && !object.unavailable?
        NewsmastMastodon::AccountOwner.cached_summary_for(object.id)
      end
  end
end
