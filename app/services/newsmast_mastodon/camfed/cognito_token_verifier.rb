# frozen_string_literal: true

require "json"
require "jwt"
require "net/http"
require "openssl"
require "timeout"
require "uri"

module NewsmastMastodon
  module Camfed
    class CognitoTokenVerifier
      class Invalid < StandardError; end
      class Unavailable < StandardError; end

      JWKS_CACHE_TTL = 6.hours

      def verify!(token)
        raise Invalid, "missing token" if token.blank?
        raise Unavailable, "Cognito is not configured" unless Config.issuer && Config.allowed_client_ids.any?

        claims, = JWT.decode(
          token,
          nil,
          true,
          algorithms: [ "RS256" ],
          jwks: jwks_loader,
          iss: Config.issuer,
          verify_iss: true,
          aud: Config.allowed_client_ids,
          verify_aud: true
        )

        # jwt 2.x coerces a non-numeric nbf with to_i, so "never" passes its
        # Not Before check (GHSA-gp6v-qjfx-hrxc). jwt >= 3.3.1 fixes it, but
        # Mastodon 4.7.7 pins jwt ~> 2.0. Remove once the host allows 3.x.
        raise Invalid, "malformed nbf claim" if claims.key?("nbf") && !claims["nbf"].is_a?(Numeric)
        raise Invalid, "not an ID token" unless claims["token_use"] == "id"
        raise Invalid, "missing subject" if claims["sub"].blank?
        raise Invalid, "expired token" unless claims["exp"].to_i > Time.now.to_i

        claims
      rescue JWT::DecodeError => e
        raise Invalid, e.message
      end

      private

      def jwks_loader
        lambda do |options|
          Rails.cache.delete(cache_key) if options[:kid_not_found]
          Rails.cache.fetch(cache_key, expires_in: JWKS_CACHE_TTL) { fetch_jwks }
        end
      end

      def cache_key
        "camfed:cognito:jwks:#{Config.region}:#{Config.user_pool_id}"
      end

      def fetch_jwks
        uri = URI.parse(Config.jwks_uri)
        response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 3, read_timeout: 5) do |http|
          http.get(uri.request_uri)
        end
        raise Unavailable, "Cognito JWKS request failed with status #{response.code}" unless response.is_a?(Net::HTTPSuccess)

        jwks = JSON.parse(response.body)
        unless jwks.is_a?(Hash) && jwks["keys"].is_a?(Array) && jwks["keys"].any?
          raise Unavailable, "Cognito JWKS response is malformed"
        end

        jwks
      rescue JSON::ParserError, URI::InvalidURIError, IOError, SystemCallError, Timeout::Error, OpenSSL::SSL::SSLError => e
        raise Unavailable, "Cognito JWKS request failed (#{e.class})"
      end
    end
  end
end
