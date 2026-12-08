# frozen_string_literal: true

module NewsmastMastodon
  module Api
    module V1
      module Camfed
        class MembersController < BaseController
          include NewsmastMastodon::Concerns::CamfedHmacAuthentication
          include NewsmastMastodon::Concerns::ApiResponseHelper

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
          rescue NewsmastMastodon::Camfed::AccountProvisioner::NotFound => e
            render_provisioner_error(e)
          end

          def suspend
            user, tokens_revoked = provisioner.suspend!(params[:sub])
            render json: { account_id: user.account.id.to_s, status: "suspended", tokens_revoked: tokens_revoked }
          rescue NewsmastMastodon::Camfed::AccountProvisioner::NotFound => e
            render_provisioner_error(e)
          end

          def destroy
            user = provisioner.delete!(params[:sub])
            render json: { account_id: user.account.id.to_s, status: "deleting" }, status: :accepted
          rescue NewsmastMastodon::Camfed::AccountProvisioner::NotFound => e
            render_provisioner_error(e)
          end
        end
      end
    end
  end
end
