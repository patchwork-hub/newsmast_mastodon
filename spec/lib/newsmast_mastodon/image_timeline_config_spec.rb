# frozen_string_literal: true

require "rails_helper"

RSpec.describe NewsmastMastodon::ImageTimelineConfig do
  around do |example|
    keys = %w[IMAGE_LOCAL_TIMELINE_ENABLED IMAGE_LOCAL_TIMELINE_MAX_ITEMS VIDEO_LOCAL_TIMELINE_ENABLED]
    original = keys.index_with { |key| ENV.delete(key) }
    example.run
  ensure
    original.each { |key, value| ENV[key] = value }
  end

  it "defaults off and operates independently of the video flag" do
    ENV["VIDEO_LOCAL_TIMELINE_ENABLED"] = "true"
    expect(described_class.enabled?).to be(false)
    ENV["VIDEO_LOCAL_TIMELINE_ENABLED"] = "false"
    ENV["IMAGE_LOCAL_TIMELINE_ENABLED"] = "true"
    expect(described_class.enabled?).to be(true)
    ENV["IMAGE_LOCAL_TIMELINE_ENABLED"] = "false"
    expect(described_class.enabled?).to be(false)
  end

  it "accepts a positive capacity and defaults to 400" do
    expect(described_class.max_items).to eq(400)
    ENV["IMAGE_LOCAL_TIMELINE_MAX_ITEMS"] = "12"
    expect(described_class.max_items).to eq(12)
    ENV["IMAGE_LOCAL_TIMELINE_MAX_ITEMS"] = "-1"
    expect(described_class.max_items).to eq(400)
  end
end
