# frozen_string_literal: true

module NewsmastMastodon
  module ImageTimelineConfig
    DEFAULT_MAX_ITEMS = 400

    def self.enabled?
      ActiveModel::Type::Boolean.new.cast(ENV["IMAGE_LOCAL_TIMELINE_ENABLED"]) == true
    end

    def self.max_items
      value = ENV["IMAGE_LOCAL_TIMELINE_MAX_ITEMS"].to_i
      value.positive? ? value : DEFAULT_MAX_ITEMS
    end
  end
end
