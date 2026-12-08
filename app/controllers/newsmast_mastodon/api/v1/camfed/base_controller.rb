# frozen_string_literal: true

module NewsmastMastodon
  module Api
    module V1
      module Camfed
        class BaseController < ::Api::BaseController
          skip_before_action :require_authenticated_user!, raise: false

          private

          def render_camfed_error(error, description, status)
            render json: { error: error, error_description: description }, status: status
          end

          def require_session_configuration!
            return if NewsmastMastodon::Camfed::Config.session_enabled?

            render_camfed_error("not_configured", "Cognito SSO is not configured", :not_found)
          end

          def provisioner
            @provisioner ||= NewsmastMastodon::Camfed::AccountProvisioner.new
          end

          def camfed_role(user)
            return "pending" if NewsmastMastodon::RemovePendingBadgeService.badge_present?(user.account)

            member_role = NewsmastMastodon::Camfed::Config.member_role_name
            role_name = user.role&.name
            role_name.downcase if role_name && member_role.casecmp?(role_name)
          end

          def render_provisioner_error(error)
            case error
            when NewsmastMastodon::Camfed::AccountProvisioner::UsernameTaken
              render_camfed_error("username_taken", "The requested username is already in use", :conflict)
            when NewsmastMastodon::Camfed::AccountProvisioner::UsernameInvalid
              render_camfed_error("username_invalid", "The requested username is invalid or reserved", :unprocessable_entity)
            when NewsmastMastodon::Camfed::AccountProvisioner::NotFound
              render_camfed_error("not_found", "No account is linked to this Cognito subject", :not_found)
            when NewsmastMastodon::Camfed::AccountProvisioner::NotConfigured
              render_camfed_error("not_configured", "CAMA account provisioning is not configured", :not_found)
            else
              raise error
            end
          end
        end
      end
    end
  end
end
