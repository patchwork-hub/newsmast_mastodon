# frozen_string_literal: true

module NewsmastMastodon
  module Api
    module V1
      module Camfed
        class MembersController < BaseController
          include NewsmastMastodon::Concerns::CamfedHmacAuthentication
          include NewsmastMastodon::Concerns::ApiResponseHelper
          include NewsmastMastodon::Concerns::ClientCredentialsAuthentication

          skip_before_action :authenticate_camfed_request!, only: %i[suspend destroy]
          before_action :authenticate_client_owner!, only: %i[suspend destroy]

          rescue_from NewsmastMastodon::Camfed::AccountProvisioner::NotFound, with: :render_provisioner_error

          def role
            if params.key?(:role) && params[:role] != "member"
              return render_camfed_error("invalid_request", "This endpoint only removes the Pending badge", :unprocessable_entity)
            end

            account = provisioner.find_user!(params[:sub]).account
            removed = NewsmastMastodon::RemovePendingBadgeService.new.call(account)
            message_key = removed ? "api.account.messages.pending_badge_removed" : "api.account.messages.pending_badge_not_found"
            render_success({ fields: account.fields.map(&:to_h) }, message_key, :ok)
          rescue ActiveRecord::RecordInvalid => e
            render_validation_failed(e.record.errors)
          end

          # Mirrors POST /api/v1/patchwork/accounts/:id/suspend, addressed by Cognito sub.
          def suspend
            user = provisioner.find_user!(params[:sub])
            target_account = user.account
            return render_error("api.account_suspension.errors.already_suspended", :unprocessable_entity) if target_account.suspended_locally?

            NewsmastMastodon::AccountSuspensionService.new.suspend(actor: @client_owner_account, target: target_account, options: suspend_params)
            user.revoke_access!
            render_success(account_data(target_account), "api.account_suspension.messages.suspended", :ok)
          end

          def destroy
            user = provisioner.delete!(params[:sub], actor: @client_owner_account)
            render json: { account_id: user.account.id.to_s, status: "deleting" }, status: :accepted
          end

          private

          def suspend_params
            params.permit(:text, :warning_preset_id, :report_id, :send_email_notification)
          end

          def account_data(account)
            account.reload
            {
              id: account.id.to_s,
              username: account.username,
              acct: account.acct,
              suspended: account.suspended?
            }
          end
        end
      end
    end
  end
end
