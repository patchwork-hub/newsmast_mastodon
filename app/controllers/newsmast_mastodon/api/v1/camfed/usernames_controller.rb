# frozen_string_literal: true

module NewsmastMastodon
  module Api
    module V1
      module Camfed
        class UsernamesController < BaseController
          rate_limit to: 30, within: 1.minute, by: -> { request.remote_ip }, with: lambda {
            render json: { error: "rate_limited", error_description: "Too many username checks" }, status: :too_many_requests
          }

          before_action :require_session_configuration!

          def availability
            result = NewsmastMastodon::Camfed::UsernamePolicy.new.check(params[:username])
            body = { available: result.available }
            body[:reason] = result.reason unless result.available
            render json: body
          end
        end
      end
    end
  end
end
