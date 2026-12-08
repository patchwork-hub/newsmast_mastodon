# frozen_string_literal: true

module NewsmastMastodon
  module Camfed
    class UsernamePolicy
      USERNAME_FORMAT = /\A[a-z0-9_]{1,30}\z/

      Result = Struct.new(:available, :reason, :username, keyword_init: true)

      def normalize(username)
        username.to_s.downcase
      end

      def check(username)
        normalized = normalize(username)
        return Result.new(available: false, reason: "invalid", username: normalized) unless USERNAME_FORMAT.match?(normalized)
        return Result.new(available: false, reason: "reserved", username: normalized) if UsernameBlock.matches?(normalized, allow_with_approval: false)
        return Result.new(available: false, reason: "taken", username: normalized) if Account.where(domain: nil).where("LOWER(username) = ?", normalized).exists?

        Result.new(available: true, username: normalized)
      end

      def normalize!(username)
        result = check(username)
        return result.username if result.available

        case result.reason
        when "taken"
          raise AccountProvisioner::UsernameTaken
        else
          raise AccountProvisioner::UsernameInvalid
        end
      end
    end
  end
end
