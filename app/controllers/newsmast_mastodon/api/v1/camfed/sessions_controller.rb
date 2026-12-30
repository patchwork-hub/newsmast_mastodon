# frozen_string_literal: true

module NewsmastMastodon
  module Api
    module V1
      module Camfed
        class SessionsController < BaseController
          rate_limit to: 10, within: 1.minute, by: -> { request.remote_ip }, with: lambda {
            render json: { error: "rate_limited", error_description: "Too many sign-in requests" }, status: :too_many_requests
          }

          before_action :require_session_configuration!

          def create
            claims = NewsmastMastodon::Camfed::CognitoTokenVerifier.new.verify!(bearer_token)
            user, created = provisioner.find_or_create!(
              sub: claims.fetch("sub"),
              username: claims["preferred_username"],
              email: claims["email"],
              email_verified: claims["email_verified"] == true || claims["email_verified"] == "true",
              display_name: claims["name"]
            )

            if user.account.unavailable?
              render_camfed_error("rejected", "This account is suspended or unavailable", :forbidden)
              return
            end

            application = NewsmastMastodon::Camfed::Config.oauth_application
            unless application
              render_camfed_error("not_configured", "CAMA OAuth application was not found", :not_found)
              return
            end

            token = Doorkeeper::AccessToken.create!(
              application: application,
              resource_owner_id: user.id,
              scopes: "read write follow push",
              expires_in: nil,
              use_refresh_token: false
            )
            user.login_activities.create!(
              success: true,
              authentication_method: :omniauth,
              provider: NewsmastMastodon::Camfed::Config.identity_provider,
              ip: request.remote_ip,
              user_agent: request.user_agent
            )

            render json: {
              access_token: token.token,
              token_type: "Bearer",
              scope: token.scopes.to_s,
              created_at: token.created_at.to_i,
              account: {
                id: user.account.id.to_s,
                username: user.account.username,
                acct: user.account.acct,
                role: ("pending" if user.role_id.present? && user.role_id == NewsmastMastodon::Camfed::Config.pending_role&.id)
              },
              account_created: created
            }
          rescue NewsmastMastodon::Camfed::CognitoTokenVerifier::Invalid
            render_camfed_error("invalid_token", "Cognito ID token is invalid or expired", :unauthorized)
          rescue NewsmastMastodon::Camfed::CognitoTokenVerifier::Unavailable => e
            Rails.logger.error("[Camfed] Cognito token verification unavailable: #{e.class}")
            render_camfed_error("temporarily_unavailable", "Cognito token verification is temporarily unavailable", :service_unavailable)
          rescue NewsmastMastodon::Camfed::AccountProvisioner::UsernameTaken,
                 NewsmastMastodon::Camfed::AccountProvisioner::UsernameInvalid,
                 NewsmastMastodon::Camfed::AccountProvisioner::NotConfigured => e
            render_provisioner_error(e)
          end

          private

          def bearer_token
            match = request.authorization.to_s.match(/\ABearer\s+(\S.*)\z/i)
            match && match[1].strip
          end
        end
      end
    end
  end
end
