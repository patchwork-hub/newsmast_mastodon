# frozen_string_literal: true

module NewsmastMastodon
  module Api
    module V1
      module Camfed
        class ProvisionsController < BaseController
          include NewsmastMastodon::Concerns::CamfedHmacAuthentication

          def create
            return render_camfed_error("not_configured", "CAMA account provisioning is not configured", :not_found) unless NewsmastMastodon::Camfed::Config.provisioning_enabled?

            user, created = provisioner.find_or_create!(
              sub: params[:sub],
              username: params[:username],
              email: params[:email],
              email_verified: params[:email].present?,
              display_name: params[:display_name]
            )

            render json: {
              account_id: user.account.id.to_s,
              username: user.account.username,
              created: created,
              status: user.account.unavailable? ? "suspended" : "active"
            }
          rescue NewsmastMastodon::Camfed::AccountProvisioner::UsernameTaken,
                 NewsmastMastodon::Camfed::AccountProvisioner::UsernameInvalid,
                 NewsmastMastodon::Camfed::AccountProvisioner::NotConfigured => e
            render_provisioner_error(e)
          end
        end
      end
    end
  end
end
