# frozen_string_literal: true

module NewsmastMastodon
  module Overrides
    # Adds the reactions to the posts of a thread. Mastodon 4.6 moved this out of
    # Api::V1::StatusesController#context.
    module ContextsControllerExtension
      include TimelinePatchworkPostReactions

      def show
        super
        decorate_context_response!
      end

      private

      def decorate_context_response!
        payload = JSON.parse(response.body)
        statuses = payload.values_at("ancestors", "descendants").flatten.compact
        return if statuses.empty?

        reactions_map = build_patchwork_post_reactions(Status.where(id: statuses.pluck("id")).select(:id).to_a)
        statuses.each { |status| status["patchwork_post_reactions"] = reactions_map[status["id"].to_i] || [] }

        self.response_body = JSON.generate(payload)
      rescue JSON::ParserError
        nil
      end
    end
  end
end
