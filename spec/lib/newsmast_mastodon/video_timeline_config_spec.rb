# frozen_string_literal: true

require "rails_helper"

RSpec.describe NewsmastMastodon::VideoTimelineConfig do
  around do |example|
    keys = %w[VIDEO_LOCAL_TIMELINE_ENABLED VIDEO_LOCAL_TIMELINE_URL_PREFIXES VIDEO_LOCAL_TIMELINE_MAX_ITEMS]
    original = keys.index_with { |key| ENV.fetch(key, nil) }
    example.run
  ensure
    original.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
  end

  describe ".url_prefixes" do
    it "normalises bare hosts, case, trailing slashes and duplicates" do
      ENV["VIDEO_LOCAL_TIMELINE_URL_PREFIXES"] = " Buehne-PTube.channel.org/ , https://buehne-ptube.channel.org,http://other.tube/videos//,, "

      expect(described_class.url_prefixes).to eq([ "https://buehne-ptube.channel.org", "http://other.tube/videos" ])
    end

    it "preserves long internal slash sequences and removes trailing ones" do
      slashes = "/" * 10_000
      ENV["VIDEO_LOCAL_TIMELINE_URL_PREFIXES"] = "EXAMPLE.com/#{slashes}video#{slashes},#{slashes}"

      expect(described_class.url_prefixes).to eq([ "https://example.com/#{slashes}video" ])
    end
  end

  describe ".enabled?" do
    it "requires both the flag and at least one prefix" do
      ENV["VIDEO_LOCAL_TIMELINE_ENABLED"] = "true"
      ENV["VIDEO_LOCAL_TIMELINE_URL_PREFIXES"] = ""
      expect(described_class.enabled?).to be(false)

      ENV["VIDEO_LOCAL_TIMELINE_URL_PREFIXES"] = "buehne-ptube.channel.org"
      expect(described_class.enabled?).to be(true)

      ENV["VIDEO_LOCAL_TIMELINE_ENABLED"] = "false"
      expect(described_class.enabled?).to be(false)
    end
  end

  describe ".max_items" do
    it "falls back to the default for missing or invalid values" do
      ENV.delete("VIDEO_LOCAL_TIMELINE_MAX_ITEMS")
      expect(described_class.max_items).to eq(400)

      ENV["VIDEO_LOCAL_TIMELINE_MAX_ITEMS"] = "-5"
      expect(described_class.max_items).to eq(400)

      ENV["VIDEO_LOCAL_TIMELINE_MAX_ITEMS"] = "50"
      expect(described_class.max_items).to eq(50)
    end
  end

  describe "matching" do
    before { ENV["VIDEO_LOCAL_TIMELINE_URL_PREFIXES"] = "https://buehne-ptube.channel.org" }

    it "matches URLs on the configured host only" do
      expect(described_class.url_matches?("https://buehne-ptube.channel.org/w/abc123")).to be(true)
      expect(described_class.url_matches?("HTTPS://BUEHNE-PTUBE.CHANNEL.ORG")).to be(true)
      expect(described_class.url_matches?("https://buehne-ptube.channel.org.evil.com/w/abc")).to be(false)
      expect(described_class.url_matches?("https://example.com/?u=https://buehne-ptube.channel.org/w/1")).to be(false)
      expect(described_class.url_matches?(nil)).to be(false)
    end

    it "finds the URL anywhere in the status text" do
      expect(described_class.text_matches?("New video! https://buehne-ptube.channel.org/w/abc123 #theatre")).to be(true)
      expect(described_class.text_matches?("https://buehne-ptube.channel.org.evil.com/w/abc")).to be(false)
      expect(described_class.text_matches?("no links here")).to be(false)
    end
  end
end
