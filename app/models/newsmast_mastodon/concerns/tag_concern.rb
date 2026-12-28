# frozen_string_literal: true

# Prepended into Tag class to override matching_name / find_or_create_by_names with listable-ban handling.
module NewsmastMastodon
  module Concerns
    module TagConcern
      extend ActiveSupport::Concern

      # Search servers refuse a record with a very long hashtag, and Mastodon's
      # scheduler then indexes nothing that waits with it. Mastodon has this
      # limit since 4.7.9 (mastodon/mastodon#42329 and #42332), so drop this,
      # with the changed TagsIndex in config/initializers/prepend_concerns.rb,
      # when upgrading.
      LENGTH_LIMIT = 512

      def self.prepended(base)
        unless base.const_defined?(:HASHTAG_LENGTH_LIMIT)
          base.const_set(:HASHTAG_LENGTH_LIMIT, LENGTH_LIMIT)
          base.scope :indexable, -> { where(Arel.sql("LENGTH(tags.name)").lteq(LENGTH_LIMIT)) }
          base.validates :name, length: { maximum: LENGTH_LIMIT }
        end

        base.singleton_class.class_eval do
          def normalize_tag_name(name)
            if respond_to?(:normalize_value_for, true)
              normalize_value_for(:name, name)
            elsif defined?(HashtagNormalizer)
              HashtagNormalizer.new.normalize(name)
            else
              name
            end
          end

          def matching_name(name_or_names, consider_ban_case = true)
            names = Array(name_or_names).map { |name| arel_table.lower(normalize_tag_name(name)) }

            scope =
              if names.size == 1
                where(arel_table[:name].lower.eq(names.first))
              else
                where(arel_table[:name].lower.in(names))
              end

            scope = scope.listable if consider_ban_case
            scope
          end

          def find_or_create_by_names(name_or_names)
            names = Array(name_or_names).map { |str| [ normalize_tag_name(str), str ] }.uniq(&:first)

            names.filter_map do |(normalized_name, display_name)|
              # create!, like Mastodon: callers skip a hashtag that raises
              # RecordInvalid. An unsaved tag would fail their whole update.
              tag = begin
                matching_name(normalized_name, false).first || create!(
                  name: normalized_name,
                  display_name: display_name.gsub(Tag::HASHTAG_INVALID_CHARS_RE, "")
                )
              rescue ActiveRecord::RecordNotUnique
                matching_name(normalized_name, false).first
              rescue ActiveRecord::RecordInvalid
                raise if normalized_name.length <= Tag::HASHTAG_LENGTH_LIMIT

                next # The post is kept, without this hashtag.
              end
              yield tag if block_given?
              tag
            end
          end
        end
      end
    end
  end
end
