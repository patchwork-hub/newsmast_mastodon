# frozen_string_literal: true

module NewsmastMastodon
  # Applies the brand/organization owner params (`first_name`, `last_name`,
  # `authenticated_owner`) sent to signup or update_credentials.
  #
  # Only params that are sent are changed. A record left with no name and no
  # attestation is removed. Raises ActiveRecord::RecordInvalid on invalid input.
  class AccountOwnershipService
    PARAM_KEYS = %i[first_name last_name authenticated_owner].freeze

    # @param params [Hash, ActionController::Parameters] permitted params
    # @return [Hash] owner attributes, empty when the feature is off or none were sent
    def self.owner_params(params)
      return {} unless BrandAccountOwnershipConfig.enabled?
      return {} if params.blank?

      attrs = params.to_h.symbolize_keys.slice(*PARAM_KEYS)
      attrs[:authenticated_owner] = ActiveModel::Type::Boolean.new.cast(attrs[:authenticated_owner]) == true if attrs.key?(:authenticated_owner)
      attrs
    end

    # @return [NewsmastMastodon::AccountOwner, nil]
    def call(account, params)
      attrs = self.class.owner_params(params)
      return account&.patchwork_account_owner if attrs.empty? || account.nil?

      owner = account.patchwork_account_owner || account.build_patchwork_account_owner
      owner.assign_attributes(attrs)

      if owner.name_present? || owner.authenticated_owner?
        owner.save!
        owner
      else
        owner.destroy! if owner.persisted?
        account.association(:patchwork_account_owner).reset
        nil
      end
    end
  end
end
