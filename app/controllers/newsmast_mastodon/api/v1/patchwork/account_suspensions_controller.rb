# frozen_string_literal: true

module NewsmastMastodon::Api::V1::Patchwork
  class AccountSuspensionsController < ::Api::BaseController
    include ::NewsmastMastodon::Concerns::ApiResponseHelper
    include ::NewsmastMastodon::Concerns::ClientCredentialsAuthentication

    skip_before_action :require_authenticated_user!, raise: false
    before_action :authenticate_client_owner!
    before_action :set_target_account

    def suspend
      return render_error("api.account_suspension.errors.already_suspended", :unprocessable_entity) if @target_account.suspended_locally?

      NewsmastMastodon::AccountSuspensionService.new.suspend(actor: @client_owner_account, target: @target_account, options: suspend_params)
      render_success(account_data, "api.account_suspension.messages.suspended", :ok)
    end

    def unsuspend
      return render_error("api.account_suspension.errors.not_suspended", :unprocessable_entity) unless @target_account.suspended?

      NewsmastMastodon::AccountSuspensionService.new.unsuspend(actor: @client_owner_account, target: @target_account)
      render_success(account_data, "api.account_suspension.messages.unsuspended", :ok)
    end

    private

    def set_target_account
      @target_account = Account.find(params[:id])
    end

    def suspend_params
      params.permit(:text, :warning_preset_id, :report_id, :send_email_notification)
    end

    def account_data
      @target_account.reload
      {
        id: @target_account.id.to_s,
        username: @target_account.username,
        acct: @target_account.acct,
        suspended: @target_account.suspended?
      }
    end
  end
end
