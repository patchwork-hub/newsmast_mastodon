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
      GMAIL_ADDRESS_FORMAT = /\A([a-z0-9]+(?:\.[a-z0-9]+)*)(?:\+[^@\s]+)?@gmail\.com\z/

      def find_or_create!(sub:, username:, email: nil, email_verified: false, display_name: nil)
        raise UsernameInvalid, "invalid Cognito subject" unless SUB_FORMAT.match?(sub.to_s)

        identity = find_identity(sub)
        return [ identity.user, false ] if identity&.user

        raise NotConfigured, "CAMA provisioning is not configured" unless Config.provisioning_enabled?

        application = Config.oauth_application
        raise NotConfigured, "CAMA OAuth application was not found" unless application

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
            sub: sub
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

      def set_role!(sub, role_name)
        user = find_user!(sub)
        account = user.account
        account.with_lock do
          case role_name.to_s
          when "pending"
            add_pending_badge!(account)
          when "member"
            assign_member_role!(user)
            RemovePendingBadgeService.new.call(account)
          else
            raise UsernameInvalid, "role must be pending or member"
          end
        end
        user
      end

      def suspend!(sub)
        user = find_user!(sub)
        active_tokens = Doorkeeper::AccessToken.by_resource_owner(user).where(revoked_at: nil).count

        unless user.account.unavailable?
          NewsmastMastodon::AccountSuspensionService.new.suspend(
            actor: Account.representative,
            target: user.account,
            options: { send_email_notification: false }
          )
        end
        user.revoke_access!

        [ user, active_tokens ]
      end

      def delete!(sub)
        user = find_user!(sub)
        suspend!(sub)
        AccountDeletionWorker.perform_async(user.account_id, { "reserve_username" => false })
        user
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

      def assign_member_role!(user)
        name = Config.member_role_name
        return if name.blank?

        role = UserRole.find_by("LOWER(name) = ?", name.downcase)
        raise NotConfigured, "Member role was not found" unless role

        user.update!(role: role) unless user.role_id == role.id
      end

      def add_pending_badge!(account)
        return if RemovePendingBadgeService.badge_present?(account)

        fields = account.fields.map { |field| { name: field.name, value: field.value } }
        fields << RemovePendingBadgeService.badge_attributes
        UpdateAccountService.new.call(account, { fields_attributes: fields }, raise_error: true)
        ActivityPub::UpdateDistributionWorker.perform_in(ActivityPub::UpdateDistributionWorker::DEBOUNCE_DELAY, account.id)
      end

      def advisory_lock!(namespace, key)
        lock_id = Zlib.crc32(key.to_s)
        lock_id -= 2**32 if lock_id > 2**31 - 1
        ApplicationRecord.connection.select_value(
          "SELECT pg_advisory_xact_lock(#{namespace}, #{lock_id})"
        )
      end

      def build_user(username:, email:, email_verified:, display_name:, application:, sub:)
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
          account_attributes: {
            username: username,
            display_name: display_name.to_s.truncate(Account::DISPLAY_NAME_LENGTH_LIMIT, omission: ""),
            fields_attributes: [ RemovePendingBadgeService.badge_attributes ]
          }
        }

        user = User.new(attrs)
        if !use_email
          user.settings_attributes = user.email_notification_attributes(enabled: false)
        end
        user
      end

      def available_verified_email(email)
        address = email.to_s.strip
        normalized = address.downcase
        mailbox = GMAIL_ADDRESS_FORMAT.match(normalized)&.[](1)
        return address unless mailbox

        # Different Cognito subjects can provision against the same Gmail address concurrently.
        advisory_lock!(EMAIL_LOCK_NAMESPACE, mailbox)
        return normalized unless User.exists?(email: normalized)

        used_aliases = User.where("email LIKE ?", "#{mailbox}+n%@gmail.com").pluck(:email).to_set
        1.step do |number|
          candidate = "#{mailbox}+n#{number}@gmail.com"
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
