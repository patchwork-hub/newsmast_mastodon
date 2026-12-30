# frozen_string_literal: true

module NewsmastMastodon::Concerns::AccountsUpdate
  extend ActiveSupport::Concern
  include NonChannelHelper

  def update
    @account = current_account
    update_account_and_owner
    current_user.update(user_params) if user_params
    ActivityPub::UpdateDistributionWorker.perform_async(@account.id)
    NewsmastMastodon::UpdateChannelNameServices.new.call(@account, type: "channel_feed") unless is_non_channel?
    render json: @account, serializer: REST::CredentialAccountSerializer
  rescue ActiveRecord::RecordInvalid => e
    render json: ValidationErrorFormatter.new(e).as_json, status: 422
  end

  private

  # Mastodon stores the current default visibility with every other setting. For
  # a group channel that is the dashboard's, and "direct" isn't valid there.
  def user_params
    super&.tap { |values| values[:settings_attributes].delete(:default_privacy) if NewsmastMastodon::Community.default_privacy(current_user) }
  end

  def update_account_and_owner
    owner_params = NewsmastMastodon::AccountOwnershipService.owner_params(account_owner_params)
    return UpdateAccountService.new.call(@account, account_params, raise_error: true) if owner_params.empty?

    ApplicationRecord.transaction do
      NewsmastMastodon::AccountOwnershipService.new.call(@account, owner_params)
      UpdateAccountService.new.call(@account, account_params, raise_error: true)
    end
  end

  def account_owner_params
    keys = NewsmastMastodon::AccountOwnershipService::PARAM_KEYS
    params.slice(*keys).permit(*keys)
  end
end
