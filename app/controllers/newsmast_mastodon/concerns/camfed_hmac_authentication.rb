# frozen_string_literal: true

require "openssl"

module NewsmastMastodon
  module Concerns
    module CamfedHmacAuthentication
      extend ActiveSupport::Concern

      included do
        before_action :authenticate_camfed_request!
      end

      private

      def authenticate_camfed_request!
        unless NewsmastMastodon::Camfed::Config.lambda_enabled?
          render_camfed_error("not_configured", "Lambda authentication is not configured", :not_found)
          return
        end

        timestamp = request.headers["X-CAMA-Timestamp"].to_s
        signature = request.headers["X-CAMA-Signature"].to_s
        unless timestamp.match?(/\A\d{1,12}\z/) && signature.match?(/\A[0-9a-f]{64}\z/)
          render_camfed_error("bad_signature", "Invalid request signature", :unauthorized)
          return
        end

        timestamp_value = Integer(timestamp, 10)
        if (Time.now.to_i - timestamp_value).abs > 300
          render_camfed_error("bad_signature", "Request timestamp is outside the allowed window", :unauthorized)
          return
        end

        body = request.raw_post.to_s.b
        signed_value = timestamp.b + ".".b + body
        expected = OpenSSL::HMAC.hexdigest("SHA256", ENV.fetch("COMMUNITY_HMAC_SECRET"), signed_value)
        return if ActiveSupport::SecurityUtils.secure_compare(expected, signature)

        render_camfed_error("bad_signature", "Invalid request signature", :unauthorized)
      rescue ArgumentError
        render_camfed_error("bad_signature", "Invalid request timestamp", :unauthorized)
      end
    end
  end
end
