# frozen_string_literal: true

# Run from the Mastodon host app root (DRY_RUN defaults to true):
#   DRY_RUN=true  bundle exec rake newsmast_mastodon:backfill_email_notification_settings
#   DRY_RUN=false bundle exec rake newsmast_mastodon:backfill_email_notification_settings
namespace :newsmast_mastodon do
  desc "Backfill email notification settings when no notification_emails keys exist (DRY_RUN=true by default)"
  task backfill_email_notification_settings: :environment do
    dry_run = ENV.fetch("DRY_RUN", "true") != "false"
    enabled = ActiveModel::Type::Boolean.new.cast(ENV.fetch("DEFAULT_EMAIL_NOTIFICATIONS_ENABLED", nil)) == true
    attributes_builder = Object.new.extend(NewsmastMastodon::Concerns::EmailNotificationAttributesConcern)
    settings_attributes = attributes_builder.email_notification_attributes(enabled: enabled)

    without_notification_settings_sql = <<~SQL.squish
      NOT EXISTS (
        SELECT 1
        FROM jsonb_object_keys(
          COALESCE(NULLIF(BTRIM(users.settings), ''), '{}')::jsonb
        ) AS settings_keys(key)
        WHERE settings_keys.key LIKE 'notification_emails%'
      )
    SQL
    eligible_users = User.left_joins(:role)
                         .where(without_notification_settings_sql)
                         .where("user_roles.name IS NULL OR user_roles.name NOT IN (?)", %w[Admin Owner])
    eligible_count = eligible_users.count
    updated_count = 0
    would_update_count = 0
    skipped_count = 0
    failed_count = 0
    reported_users = []

    puts "Email notification settings backfill (#{dry_run ? 'DRY RUN' : 'LIVE'}): " \
         "#{eligible_count} eligible users found"

    eligible_users.includes(:account, :role).find_each do |user|
      username = nil
      email = user.email

      begin
        username = user.account&.username
        updated = false

        user.with_lock do
          stored_settings = user.settings.as_json
          notification_settings_exist = stored_settings.keys.any? do |key|
            key.to_s.start_with?("notification_emails")
          end

          if %w[Admin Owner].include?(user.role&.name) || notification_settings_exist
            skipped_count += 1
          elsif dry_run
            would_update_count += 1
            updated = true
          else
            user.update!(settings_attributes: settings_attributes)
            updated_count += 1
            updated = true
          end
        end

        if updated
          action = dry_run ? "Would update" : "Updated"
          reported_users << { username: username || "unknown", email: email }
          puts "#{action} user: username=#{username || 'unknown'} email=#{email}"
        end
      rescue StandardError => error
        failed_count += 1
        puts "Failed user: username=#{username || 'unknown'} email=#{email} " \
             "error=#{error.class}: #{error.message}"
      end
    end

    puts "Email notification settings backfill complete: dry_run=#{dry_run} " \
         "eligible=#{eligible_count} updated=#{updated_count} skipped=#{skipped_count} " \
         "failed=#{failed_count} would_update=#{would_update_count}"
    report_heading = dry_run ? "Users that would be updated" : "Updated users"
    puts "#{report_heading} (username, email):"
    if reported_users.empty?
      puts "  none"
    else
      reported_users.each do |reported_user|
        puts "  username=#{reported_user[:username]} email=#{reported_user[:email]}"
      end
    end
  end
end
