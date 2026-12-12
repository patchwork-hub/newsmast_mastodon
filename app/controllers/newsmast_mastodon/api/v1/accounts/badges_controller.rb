# frozen_string_literal: true

module NewsmastMastodon::Api::V1::Accounts
  class BadgesController < ::Api::BaseController
    include ::NewsmastMastodon::Concerns::ApiResponseHelper

    before_action -> { doorkeeper_authorize! :write, :"write:accounts" }
    before_action :require_user!

    def remove_badge
      removed = NewsmastMastodon::RemovePendingBadgeService.new.call(current_account)
      message_key = removed ? "api.account.messages.pending_badge_removed" : "api.account.messages.pending_badge_not_found"
      render_success({ fields: current_account.fields.map(&:to_h) }, message_key, :ok)
    rescue ActiveRecord::RecordInvalid => e
      render_validation_failed(e.record.errors)
    end
  end
end
