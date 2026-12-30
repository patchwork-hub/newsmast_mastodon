# frozen_string_literal: true

module NewsmastMastodon
  # The individual who owns and signs in to a brand/organization account.
  # `authenticated_owner` is the owner's attestation, made while signed in to
  # the account, that they are the human behind it.
  class AccountOwner < ApplicationRecord
    self.table_name = "patchwork_account_owners"

    NAME_MAX_LENGTH = 100
    CACHE_KEY_PREFIX = "patchwork_account_owner"
    CACHE_EXPIRES_IN = 1.day

    belongs_to :account

    normalizes :first_name, :last_name, with: ->(value) { value.to_s.squish.presence }

    validates :account_id, uniqueness: true
    validates :first_name, :last_name, length: { maximum: NAME_MAX_LENGTH }
    validates :first_name, :last_name, presence: true, if: :authenticated_owner?

    before_save :track_authenticated_at
    after_commit :expire_cache

    def self.cache_key_for(account_id)
      "#{CACHE_KEY_PREFIX}:#{account_id}"
    end

    # Cached lookup used by account serializers, so timelines don't run one
    # query per local account. Absent owners are cached too.
    #
    # @return [Hash, nil] { first_name:, last_name:, authenticated: }
    def self.cached_summary_for(account_id)
      Rails.cache.fetch(cache_key_for(account_id), expires_in: CACHE_EXPIRES_IN) do
        find_by(account_id: account_id)&.summary || false
      end.presence
    end

    def name_present?
      first_name.present? || last_name.present?
    end

    def summary
      return nil unless name_present?

      { first_name: first_name, last_name: last_name, authenticated: authenticated_owner? }
    end

    private

    def track_authenticated_at
      return unless will_save_change_to_authenticated_owner? || new_record?

      self.authenticated_at = authenticated_owner? ? Time.now.utc : nil
    end

    def expire_cache
      Rails.cache.delete(self.class.cache_key_for(account_id))
    end
  end
end
