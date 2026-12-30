# frozen_string_literal: true

module NewsmastMastodon
  module Camfed
    module OmniauthableExtension
      def find_for_omniauth(auth, signed_in_resource = nil)
        return super unless [ "openid_connect", Config.identity_provider ].include?(auth.provider.to_s)

        raw_info = auth.dig(:extra, :raw_info) || auth.dig("extra", "raw_info") || {}
        sub = raw_info["sub"].presence || auth.uid
        raise AccountProvisioner::UsernameInvalid, "invalid Cognito subject" unless AccountProvisioner::SUB_FORMAT.match?(sub.to_s)

        identity = Identity.find_by(provider: Config.identity_provider, uid: sub)

        if signed_in_resource
          if identity&.user && identity.user_id != signed_in_resource.id
            raise AccountProvisioner::UsernameTaken, "This Cognito identity is already linked to another account"
          end

          identity ||= Identity.new(provider: Config.identity_provider, uid: sub)
          identity.user = signed_in_resource
          identity.save!
          return signed_in_resource
        end

        user, = AccountProvisioner.new.find_or_create!(
          sub: sub,
          username: raw_info["preferred_username"] || auth.info&.nickname,
          email: raw_info["email"] || auth.info&.email,
          email_verified: raw_info["email_verified"] == true || raw_info["email_verified"] == "true",
          display_name: raw_info["name"] || auth.info&.name
        )
        user
      end
    end
  end
end
