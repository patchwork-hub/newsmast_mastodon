# frozen_string_literal: true

module NewsmastMastodon
  class CustomNotificationService < BaseService
    include NonChannelHelper

    def call(recipient, notification)
      notification_tokens = NewsmastMastodon::NotificationToken.where(account_id: recipient.id)
      local_push_enabled = notification_tokens.present? && !notification_tokens.any? { |token| token.mute }
      cross_instance_push_enabled = ENV["CROSS_INSTANCE_PUSH_TARGET_URL"].present? && ENV["CROSS_INSTANCE_PUSH_SECRET"].present?
      return nil unless local_push_enabled || cross_instance_push_enabled

      body = ""
      destination_id = 0
      reblogged_id = 0
      visibility = ""
      notification_request = nil
      notification_type = notification.type&.to_sym
      from_account = Account.find(notification.from_account_id)
      from_account_name = from_account.display_name.to_s.strip.presence || from_account.username

      # To skip sending notification when the status is reblogged by the Group channels and local_only is true
      return nil if skip_local_only_notify?(notification)

      case notification_type
      when :status
        body = I18n.t("notification_mailer.status.subject", name: from_account_name)
        destination_id = Status.find(notification.activity_id).id
      when :update
        body = I18n.t("notification_mailer.update.subject", name: from_account_name)
        destination_id = Status.find(notification.activity_id).id
      when :reblog
        body = I18n.t("notification_mailer.reblog.subject", name: from_account_name)
        status = Status.find(notification.activity_id)
        destination_id = status.id
        reblogged_id = status.reblog_of_id
      when :favourite
        favourite = Favourite.find(notification.activity_id)
        status = Status.find(favourite.status_id)
        return nil if visibility_key_for(status) == "direct"

        body = I18n.t("notification_mailer.favourite.subject", name: from_account_name)
        destination_id = status.id
      when :mention
        mention = Mention.find(notification.activity_id)
        status = Status.find(mention.status_id)
        notification_request = NotificationRequest.find_by(account_id: notification.account_id)
        visibility_key = visibility_key_for(status)

        body = if notification_request.present? && visibility_key == "direct"
                 I18n.t("notification.mention.conversation_request", name: from_account_name)
        elsif notification_request.present? && visibility_key == "public"
                 I18n.t("notification_mailer.mention.subject", name: from_account_name)
        elsif notification_request.blank? && visibility_key == "direct"
                 direct_message_body(status, from_account_name)
        else
                 I18n.t("notification_mailer.mention.subject", name: from_account_name)
        end
        destination_id = status.id
        visibility = status.visibility
      when :poll
        poll = Poll.find(notification.activity_id)
        body = notification.from_account_id == poll.account_id ? I18n.t("notification.poll.ended_you") : I18n.t("notification.poll.ended_voted")
        destination_id = Status.find(poll.status_id).id
      when :follow
        body = I18n.t("notification_mailer.follow.subject", name: from_account_name)
        destination_id = notification.from_account_id
      when :follow_request
        body = I18n.t("notification_mailer.follow_request.subject", name: from_account_name)
        destination_id = notification.from_account_id
      when :quote
        body = I18n.t("notification_mailer.quote.subject", name: from_account_name)
        destination_id = Quote.find(notification.activity_id)&.status_id
      when :quoted_update
        body = I18n.t("notification_mailer.update.subject", name: from_account_name)
        destination_id = Quote.find(notification.activity_id)&.status_id
      when :'admin.sign_up'
        return nil if ENV["SKIP_SIGNUP_PUSH_NOTI"].present? && ENV["SKIP_SIGNUP_PUSH_NOTI"] == "true"
        body = I18n.t("notification_mailer.admin.sign_up.subject", name: from_account_name)
        destination_id = notification.from_account_id
      when :'admin.report'
        body = I18n.t("notification_mailer.admin.report.subject", name: from_account_name)
        destination_id = notification.activity_id
      else
        Rails.logger.warn "[CustomNotificationService] Unhandled notification type: #{notification.type}"
        return nil
      end

      return nil if body.blank?

      data = {
        noti_type: notification_type,
        destination_id: destination_id.to_s,
        reblogged_id: reblogged_id.to_s,
        visibility: visibility
      }
      data.merge!(conversation_request: "true") if notification_request.present?

      # iOS app icon badge. Sent in `data` so it also travels through the
      # cross-instance push; FirebaseNotificationService maps it to apns.payload.aps.badge.
      # Controlled by IOS_NOTIFICATION_BADGE_ENABLED (disabled when unset).
      if NewsmastMastodon::UnreadNotificationCountService.enabled?
        badge = NewsmastMastodon::UnreadNotificationCountService.call(recipient)
        data.merge!(badge: badge.to_s) unless badge.nil?
      end

      # ios & android
      ios_android_devices = notification_tokens.where.not(platform_type: "huawei").pluck(:notification_token)

      app_title = ENV["NOTIFICATION_SENDER_NAME"].to_s.strip.presence || "CAMFED"

      if cross_instance_push_enabled
        Rails.logger.info "<<<< Cross-instance push enabled >>>>"
        NewsmastMastodon::CrossInstancePushDeliveryWorker.perform_async(
          recipient.username,
          app_title,
          body,
          data.stringify_keys.transform_values(&:to_s)
        )
      end

      if local_push_enabled
        ios_android_devices.each do |device|
          NewsmastMastodon::FirebaseNotificationService.send_notification(device, app_title, body, data)
        end
      end
    end

    private

    DIRECT_MESSAGE_BODY_LIMIT = 200

    def visibility_key_for(status)
      return Status.visibilities.key(status.visibility)&.to_s if status.visibility.is_a?(Integer)

      status.visibility.to_s
    end

    def direct_message_body(status, from_account_name)
      text = message_text(status)

      return "#{from_account_name}: #{text}" if text.present?
      return I18n.t("notification.mention.direct_message_attachment", name: from_account_name) if status.media_attachments.any?

      I18n.t("notification.mention.direct_message", name: from_account_name)
    end

    # Mentions are stripped so the body reads as the message the sender typed.
    def message_text(status)
      raw = status.spoiler_text.presence || status.text.to_s
      plain = ActionController::Base.helpers.strip_tags(raw).to_s
      plain = CGI.unescapeHTML(plain).gsub(/@[\w.-]+(@[\w.-]+)?/, "").squish

      plain.truncate(DIRECT_MESSAGE_BODY_LIMIT)
    end

    def skip_local_only_notify?(notification)
      return false unless Status.column_names.include?("local_only")

      notification.type == :reblog && Status.find_by(id: notification.activity_id)&.local_only == true
    end
  end
end
