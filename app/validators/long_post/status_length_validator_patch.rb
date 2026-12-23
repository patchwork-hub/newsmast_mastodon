# frozen_string_literal: true

# Namespace update: Posts::ServerSetting → NewsmastMastodon::ServerSetting
module LongPost
  module StatusLengthValidatorPatch
    include PatchworkHelper

    DEFAULT_MAX_CHARS = 500

    def self.prepended(base)
      base.class_eval do
        def validate(status)
          return unless status.local? && !status.reblog?
          max_chars = get_max_chars
          status.errors.add(:text, I18n.t("statuses.over_character_limit", max: max_chars)) if too_long?(status)
        end

        private

        def too_long?(status)
          max_chars = get_max_chars
          countable_length(combined_text(status)) > max_chars
        end

        def get_max_chars
          return default_max_chars unless patchwork_server_settings_exist?

          begin
            long_post = NewsmastMastodon::ServerSetting.get_long_post("Long posts")

            return default_max_chars if long_post.nil?
            return default_max_chars unless long_post.value

            optional_value = long_post.optional_value
            return default_max_chars if optional_value.nil? || optional_value.to_s.strip.empty?

            max_chars = optional_value.to_i
            return default_max_chars if max_chars <= 0

            max_chars
          rescue ActiveRecord::RecordNotFound
            default_max_chars
          rescue ActiveRecord::StatementInvalid
            default_max_chars
          rescue NoMethodError
            default_max_chars
          rescue StandardError
            default_max_chars
          end
        end

        # Mastodon's own limit, unless the server setting raises it.
        def default_max_chars
          self.class.const_defined?(:MAX_CHARS) ? self.class::MAX_CHARS : DEFAULT_MAX_CHARS
        end
      end
    end
  end
end
