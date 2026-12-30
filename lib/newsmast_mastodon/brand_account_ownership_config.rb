# frozen_string_literal: true

module NewsmastMastodon
  # Reads the brand/organization account ownership setting from ENV.
  #
  #   BRAND_ACCOUNT_OWNERSHIP_ENABLED=true
  #
  # When enabled, signup and update_credentials accept the owner's
  # `first_name`, `last_name` and `authenticated_owner`, and account JSON
  # includes an `owner` object for local accounts that have one.
  module BrandAccountOwnershipConfig
    # @return [Boolean]
    def self.enabled?
      ActiveModel::Type::Boolean.new.cast(ENV.fetch("BRAND_ACCOUNT_OWNERSHIP_ENABLED", "false")) == true
    end
  end
end
