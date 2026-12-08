# frozen_string_literal: true

module NewsmastMastodon
  module Camfed
    class PlaceholderEmailInterceptor
      def self.delivering_email(message)
        domain = Config.placeholder_email_domain
        return if domain.blank?

        recipients = Array(message.to) + Array(message.cc) + Array(message.bcc)
        if recipients.any? { |recipient| placeholder_recipient?(recipient, domain) }
          message.perform_deliveries = false
        end
      end

      def self.placeholder_recipient?(recipient, domain)
        Mail::Address.new(recipient).domain.to_s.casecmp?(domain)
      rescue Mail::Field::ParseError
        false
      end
    end
  end
end
