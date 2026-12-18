# frozen_string_literal: true

module NewsmastMastodon
  # Reads the video local timeline settings from ENV.
  #
  #   VIDEO_LOCAL_TIMELINE_ENABLED=true
  #   VIDEO_LOCAL_TIMELINE_URL_PREFIXES=https://buehne-ptube.channel.org,https://other.tube
  #   VIDEO_LOCAL_TIMELINE_MAX_ITEMS=400
  #
  # The feature is only enabled when the flag is true and at least one prefix is set.
  module VideoTimelineConfig
    DEFAULT_MAX_ITEMS = 400

    # Characters that may follow a prefix for it to count as a match, so that
    # "https://video.example" does not match "https://video.example.evil.com".
    URL_BOUNDARY = %r{[/?#\s<>"'()\[\]]}

    # @return [Boolean]
    def self.enabled?
      flag = ActiveModel::Type::Boolean.new.cast(ENV.fetch("VIDEO_LOCAL_TIMELINE_ENABLED", "false"))
      flag == true && url_prefixes.any?
    end

    # @return [Array<String>] normalised prefixes, e.g. ["https://buehne-ptube.channel.org"]
    def self.url_prefixes
      ENV.fetch("VIDEO_LOCAL_TIMELINE_URL_PREFIXES", "")
         .split(",")
         .filter_map { |value| normalize_prefix(value) }
         .uniq
    end

    # @return [Integer]
    def self.max_items
      value = ENV.fetch("VIDEO_LOCAL_TIMELINE_MAX_ITEMS", "").to_i
      value.positive? ? value : DEFAULT_MAX_ITEMS
    end

    # Bare hosts get "https://"; trailing slashes are removed.
    #
    # @param value [String]
    # @return [String, nil]
    def self.normalize_prefix(value)
      prefix = value.to_s.strip.downcase
      end_index = prefix.bytesize
      end_index -= 1 while end_index.positive? && prefix.getbyte(end_index - 1) == 47
      prefix = prefix.byteslice(0, end_index)
      return nil if prefix.empty?

      prefix.match?(%r{\Ahttps?://}) ? prefix : "https://#{prefix}"
    end

    # True when the URL starts with one of the configured prefixes.
    #
    # @param url [String, nil]
    # @return [Boolean]
    def self.url_matches?(url)
      candidate = url.to_s.strip
      return false if candidate.empty?

      url_prefixes.any? { |prefix| candidate.match?(/\A#{Regexp.escape(prefix)}(?=#{URL_BOUNDARY}|\z)/i) }
    end

    # True when the text contains a URL starting with one of the configured prefixes.
    #
    # @param text [String, nil]
    # @return [Boolean]
    def self.text_matches?(text)
      return false if text.to_s.empty?

      url_prefixes.any? { |prefix| text.match?(/#{Regexp.escape(prefix)}(?=#{URL_BOUNDARY}|\z)/i) }
    end
  end
end
