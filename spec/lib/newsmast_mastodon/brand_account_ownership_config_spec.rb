# frozen_string_literal: true

require "rails_helper"

RSpec.describe NewsmastMastodon::BrandAccountOwnershipConfig do
  around do |example|
    original = ENV.fetch("BRAND_ACCOUNT_OWNERSHIP_ENABLED", nil)
    example.run
  ensure
    original.nil? ? ENV.delete("BRAND_ACCOUNT_OWNERSHIP_ENABLED") : ENV["BRAND_ACCOUNT_OWNERSHIP_ENABLED"] = original
  end

  describe ".enabled?" do
    it "is disabled by default" do
      ENV.delete("BRAND_ACCOUNT_OWNERSHIP_ENABLED")

      expect(described_class.enabled?).to be(false)
    end

    it "parses boolean-like values" do
      { "true" => true, "1" => true, "false" => false, "0" => false, "" => false }.each do |value, expected|
        ENV["BRAND_ACCOUNT_OWNERSHIP_ENABLED"] = value

        expect(described_class.enabled?).to be(expected), "expected #{value.inspect} to be #{expected}"
      end
    end
  end
end
