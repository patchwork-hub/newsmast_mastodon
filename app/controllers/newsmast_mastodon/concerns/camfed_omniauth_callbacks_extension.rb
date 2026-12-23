# frozen_string_literal: true

module NewsmastMastodon
  module Concerns
    module CamfedOmniauthCallbacksExtension
      def self.prepended(base)
        base.rescue_from(
          NewsmastMastodon::Camfed::AccountProvisioner::UsernameTaken,
          with: :camfed_username_taken
        )
        base.rescue_from(
          NewsmastMastodon::Camfed::AccountProvisioner::UsernameInvalid,
          with: :camfed_username_invalid
        )
        base.rescue_from(
          NewsmastMastodon::Camfed::AccountProvisioner::NotConfigured,
          with: :camfed_not_configured
        )
      end

      private

      def camfed_username_taken
        flash[:alert] = "That username is already in use. Choose another username in the CAMA app."
        redirect_to new_user_session_url
      end

      def camfed_username_invalid
        flash[:alert] = "That username is not valid. Choose another username in the CAMA app."
        redirect_to new_user_session_url
      end

      def camfed_not_configured
        flash[:alert] = "CAMA sign-in is temporarily unavailable. Please try again later."
        redirect_to new_user_session_url
      end
    end
  end
end
