# frozen_string_literal: true

require "uri"

module NewsmastMastodon
  module Auth
    class CognitoLogoutsController < ::NewsmastMastodon::ApplicationController
      def show
        config = NewsmastMastodon::Camfed::Config
        return head :not_found unless config.web_logout_enabled? && ENV["OIDC_CLIENT_ID"].present?

        domain = ENV["COGNITO_DOMAIN"].to_s.strip
        domain = "https://#{domain}" unless domain.match?(%r{\Ahttps?://}i)
        endpoint = URI.parse(domain)
        return head :not_found unless endpoint.is_a?(URI::HTTPS) && endpoint.host.present?
        return head :not_found if endpoint.userinfo.present? || endpoint.query.present? || endpoint.fragment.present?

        logout_uri = URI.parse(ENV["COGNITO_LOGOUT_URI"])
        return head :not_found unless logout_uri.is_a?(URI::HTTPS) && logout_uri.host.present?

        endpoint.path = "/logout"
        endpoint.query = URI.encode_www_form(
          client_id: ENV["OIDC_CLIENT_ID"],
          logout_uri: logout_uri.to_s
        )
        redirect_to endpoint.to_s, allow_other_host: true
      rescue URI::InvalidURIError
        head :not_found
      end
    end
  end
end
