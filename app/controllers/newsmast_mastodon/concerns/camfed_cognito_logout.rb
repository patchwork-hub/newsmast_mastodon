# frozen_string_literal: true

module NewsmastMastodon
  module Concerns
    module CamfedCognitoLogout
      def after_sign_out_path_for(resource_or_scope)
        return super unless NewsmastMastodon::Camfed::Config.web_logout_enabled?

        "/auth/cognito/logout"
      end
    end
  end
end
