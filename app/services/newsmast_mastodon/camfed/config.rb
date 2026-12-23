# frozen_string_literal: true

module NewsmastMastodon
  module Camfed
    module Config
      module_function

      def region
        ENV["COGNITO_REGION"].to_s.strip
      end

      def user_pool_id
        ENV["COGNITO_USER_POOL_ID"].to_s.strip
      end

      def issuer
        return if region.blank? || user_pool_id.blank?

        "https://cognito-idp.#{region}.amazonaws.com/#{user_pool_id}"
      end

      def jwks_uri
        "#{issuer}/.well-known/jwks.json" if issuer.present?
      end

      def allowed_client_ids
        %w[COGNITO_APP_CLIENT_IDS COGNITO_APP_CLIENT_IDS_TESTING]
          .flat_map { |name| ENV.fetch(name, "").split(",") }
          .map(&:strip)
          .reject(&:blank?)
          .uniq
      end

      def placeholder_email_domain
        ENV["CAMFED_PLACEHOLDER_EMAIL_DOMAIN"].to_s.strip.downcase.delete_prefix("@")
      end

      def pending_role_name
        ENV["CAMFED_PENDING_ROLE"].to_s.strip.presence || "Pending"
      end

      def pending_role
        UserRole.find_by(name: pending_role_name)
      end

      def oauth_application_id
        ENV["CAMFED_OAUTH_APP_ID"].to_s.strip
      end

      def oauth_application
        return if oauth_application_id.blank?

        Doorkeeper::Application.find_by(id: oauth_application_id)
      end

      def session_enabled?
        issuer.present? &&
          allowed_client_ids.any? &&
          oauth_application_id.present? &&
          placeholder_email_domain.present?
      end

      def provisioning_enabled?
        session_enabled?
      end

      def lambda_enabled?
        ENV["COMMUNITY_HMAC_SECRET"].present?
      end

      def web_logout_enabled?
        ENV["COGNITO_DOMAIN"].present? &&
          ENV["COGNITO_LOGOUT_URI"].present? &&
          ENV["OIDC_CLIENT_ID"].present? &&
          ENV["OIDC_ENABLED"] == "true"
      end

      def identity_provider
        ENV["COGNITO_IDENTITY_PROVIDER"].presence || "openid_connect"
      end
    end
  end
end
