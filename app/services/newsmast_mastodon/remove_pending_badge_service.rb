# frozen_string_literal: true

module NewsmastMastodon
  class RemovePendingBadgeService
    FIELD_NAME = "Status"
    FIELD_VALUE = "Pending"

    def self.badge_attributes
      { name: FIELD_NAME, value: FIELD_VALUE }
    end

    # Returns true when the badge was removed, false when it was not present.
    def call(account)
      remaining_fields = account.fields.reject { |field| pending_badge?(field) }
      return false if remaining_fields.size == account.fields.size

      # Pass only name/value so Account#fields_attributes= restores verified_at for kept fields.
      attributes = remaining_fields.map { |field| { name: field.name, value: field.value } }
      UpdateAccountService.new.call(account, { fields_attributes: attributes }, raise_error: true)
      ActivityPub::UpdateDistributionWorker.perform_in(ActivityPub::UpdateDistributionWorker::DEBOUNCE_DELAY, account.id)
      true
    end

    private

    def pending_badge?(field)
      field.name == FIELD_NAME && field.value == FIELD_VALUE
    end
  end
end
