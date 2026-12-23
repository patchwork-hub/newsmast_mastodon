# frozen_string_literal: true

require "securerandom"
require "set"
require "zlib"

module NewsmastMastodon
  module Camfed
    class AccountProvisioner
      class UsernameTaken < StandardError; end
      class UsernameInvalid < StandardError; end
      class NotFound < StandardError; end
      class NotConfigured < StandardError; end

      LOCK_NAMESPACE = 0x43414d41
      EMAIL_LOCK_NAMESPACE = LOCK_NAMESPACE + 1
      SUB_FORMAT = /\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/i
      PLACEHOLDER_DOMAIN_FORMAT = /\A(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}\z/i
      EMAIL_ADDRESS_FORMAT = /\A([^+@\s]+)(?:\+[^@\s]*)?@([^@\s]+)\z/

      def find_or_create!(sub:, username:, email: nil, email_verified: false, display_name: nil)
        raise UsernameInvalid, "invalid Cognito subject" unless SUB_FORMAT.match?(sub.to_s)

        identity = find_identity(sub)
        return [ identity.user, false ] if identity&.user

        raise NotConfigured, "CAMA provisioning is not configured" unless Config.provisioning_enabled?

        application = Config.oauth_application
        raise NotConfigured, "CAMA OAuth application was not found" unless application

        pending_role = Config.pending_role
        raise NotConfigured, "CAMA Pending role was not found" unless pending_role

        created = false
        user = ApplicationRecord.transaction do
          advisory_lock!(LOCK_NAMESPACE, sub)
          identity = find_identity(sub)
          next identity.user if identity&.user

          normalized_username = UsernamePolicy.new.normalize!(username)
          user = build_user(
            username: normalized_username,
            email: email,
            email_verified: email_verified,
            display_name: display_name,
            application: application,
            sub: sub,
            role: pending_role
          )
          user.save!
          user.update!(approved: true) unless user.approved?
          user.mark_email_as_confirmed!

          identity ||= Identity.new(provider: Config.identity_provider, uid: sub)
          identity.user = user
          identity.save!
          created = true
          user
        end

        [ user, created ]
      rescue ActiveRecord::RecordNotUnique
        identity = find_identity(sub)
        return [ identity.user, false ] if identity&.user

        raise UsernameTaken if Account.where(domain: nil).where("LOWER(username) = ?", username.to_s.downcase).exists?

        raise
      rescue ActiveRecord::RecordInvalid => e
        if e.record.errors.attribute_names.any? { |attribute| attribute.to_s.include?("username") } ||
           e.record.errors.full_messages.any? { |message| message.match?(/username/i) }
          raise UsernameTaken, e.message
        end

        raise
      end

      def delete!(sub, actor:)
        user = find_user!(sub)
        target = user.account
        raise Mastodon::NotPermittedError unless actor.user_role.can?(:delete_user_data)

        unless target.suspended_locally?
          NewsmastMastodon::AccountSuspensionService.new.suspend(
            actor: actor, target: target, options: { send_email_notification: false }
          )
        end
        user.revoke_access!
        AccountDeletionWorker.perform_async(user.account_id, { "reserve_username" => false })
        user
      end

      # Returns true when the Pending role (or a legacy "Status: Pending" field) was removed.
      def remove_pending_role!(user)
        pending_role = Config.pending_role
        removed_role = pending_role.present? && user.role_id == pending_role.id
        user.update!(role: nil) if removed_role
        removed_badge = RemovePendingBadgeService.new.call(user.account)
        removed_role || removed_badge
      end

      def find_user!(sub)
        identity = find_identity(sub)
        raise NotFound unless identity&.user

        identity.user
      end

      private

      def find_identity(sub)
        Identity.find_by(provider: Config.identity_provider, uid: sub)
      end

      def advisory_lock!(namespace, key)
        lock_id = Zlib.crc32(key.to_s)
        lock_id -= 2**32 if lock_id > 2**31 - 1
        ApplicationRecord.connection.select_value(
          "SELECT pg_advisory_xact_lock(#{namespace}, #{lock_id})"
        )
      end

      def build_user(username:, email:, email_verified:, display_name:, application:, sub:, role:)
        use_email = email_verified && email.present?
        address = use_email ? available_verified_email(email) : placeholder_email(sub)
        password = SecureRandom.hex(32)
        attrs = {
          email: address,
          password: password,
          password_confirmation: password,
          agreement: true,
          external: true,
          bypass_registration_checks: true,
          created_by_application: application,
          role: role,
          account_attributes: {
            username: username,
            display_name: display_name.to_s.truncate(Account::DISPLAY_NAME_LENGTH_LIMIT, omission: "")
          }
        }

        user = User.new(attrs)
        if !use_email
          user.settings_attributes = user.email_notification_attributes(enabled: false)
        end
        user
      end

      def available_verified_email(email)
        normalized = email.to_s.strip.downcase
        match = EMAIL_ADDRESS_FORMAT.match(normalized)
        return normalized unless match

        mailbox, domain = match.captures
        # Different Cognito subjects can provision against the same mailbox concurrently.
        advisory_lock!(EMAIL_LOCK_NAMESPACE, "#{mailbox}@#{domain}")
        return normalized unless User.exists?(email: normalized)

        pattern = "#{ActiveRecord::Base.sanitize_sql_like(mailbox)}+n%@#{ActiveRecord::Base.sanitize_sql_like(domain)}"
        used_aliases = User.where("email LIKE ?", pattern).pluck(:email).to_set
        1.step do |number|
          candidate = "#{mailbox}+n#{number}@#{domain}"
          return candidate unless used_aliases.include?(candidate)
        end
      end

      def placeholder_email(sub)
        domain = Config.placeholder_email_domain
        raise NotConfigured, "CAMFED_PLACEHOLDER_EMAIL_DOMAIN is required for members without verified email" if domain.blank?
        raise NotConfigured, "CAMFED_PLACEHOLDER_EMAIL_DOMAIN is invalid" unless PLACEHOLDER_DOMAIN_FORMAT.match?(domain)

        "#{sub.downcase}@#{domain}"
      end
    end
  end
end
