# frozen_string_literal: true

module NewsmastMastodon
  module Api
    module V1
      module Camfed
        class MembersController < BaseController
          include NewsmastMastodon::Concerns::CamfedHmacAuthentication

          def role
            user = provisioner.set_role!(params[:sub], params.require(:role))
            render json: { account_id: user.account.id.to_s, role: camfed_role(user) || "member" }
          rescue ActionController::ParameterMissing
            render_camfed_error("invalid_request", "Role is required", :unprocessable_entity)
          rescue ActiveRecord::RecordInvalid => e
            render_camfed_error("invalid_request", e.record.errors.full_messages.to_sentence, :unprocessable_entity)
          rescue NewsmastMastodon::Camfed::AccountProvisioner::UsernameInvalid,
                 NewsmastMastodon::Camfed::AccountProvisioner::NotFound,
                 NewsmastMastodon::Camfed::AccountProvisioner::NotConfigured => e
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
