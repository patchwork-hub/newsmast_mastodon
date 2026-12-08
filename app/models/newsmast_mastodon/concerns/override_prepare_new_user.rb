# frozen_string_literal: true

module NewsmastMastodon
  module Concerns
    module OverridePrepareNewUser
      def prepare_new_user!
        NewsmastMastodon::AutoFollowDefaultAccountsService.new.call(account)
        BootstrapTimelineWorker.perform_async(account_id)
        ActivityTracker.increment("activity:accounts:local")
        ActivityTracker.record("activity:logins", id)
        unless camfed_placeholder_email? || ENV["WELCOME_EMAIL_DISABLED"].to_s.casecmp("true").zero?
          UserMailer.welcome(self).deliver_later(wait: 1.hour)
        end
        TriggerWebhookWorker.perform_async("account.approved", "Account", account_id)
      end

      private

      def camfed_placeholder_email?
        domain = NewsmastMastodon::Camfed::Config.placeholder_email_domain
        domain.present? && email.to_s.downcase.end_with?("@#{domain}")
      end
    end
  end
end
