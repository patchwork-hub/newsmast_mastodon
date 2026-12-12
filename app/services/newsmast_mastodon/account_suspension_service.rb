# frozen_string_literal: true

module NewsmastMastodon
  # Mirrors Mastodon's admin dashboard: suspend uses the "Perform action → Suspend"
  # flow (Admin::AccountAction) and unsuspend follows Admin::AccountsController#unsuspend.
  class AccountSuspensionService
    SUSPEND_OPTIONS = %i[text warning_preset_id report_id send_email_notification].freeze

    def suspend(actor:, target:, options: {})
      action = Admin::AccountAction.new(options.to_h.symbolize_keys.slice(*SUSPEND_OPTIONS).merge(type: "suspend"))
      action.target_account = target
      action.current_account = actor
      action.save!
    end

    def unsuspend(actor:, target:)
      raise Mastodon::NotPermittedError unless AccountPolicy.new(actor, target).unsuspend?

      target.unsuspend!
      Admin::UnsuspensionWorker.perform_async(target.id)
      actor.action_logs.create(action: :unsuspend, target: target)
    end
  end
end
