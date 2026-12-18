# frozen_string_literal: true

module NewsmastMastodon
  module Overrides
    # Mastodon's check, but it also finds unlisted hashtags. TagConcern leaves
    # those out of Tag.matching_name by default, so a hashtag that is both
    # unlisted and not usable could be posted.
    module DisallowedHashtagsValidatorExtension
      def validate(status)
        return unless status.local? && !status.reblog?

        disallowed_hashtags = Tag.matching_name(Extractor.extract_hashtags(status.text), false).reject(&:usable?)
        return if disallowed_hashtags.empty?

        status.errors.add(:text, I18n.t("statuses.disallowed_hashtags", tags: disallowed_hashtags.map(&:name).join(", "), count: disallowed_hashtags.size))
      end
    end
  end
end
