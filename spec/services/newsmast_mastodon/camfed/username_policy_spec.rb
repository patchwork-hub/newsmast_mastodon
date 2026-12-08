# frozen_string_literal: true

require "rails_helper"

RSpec.describe NewsmastMastodon::Camfed::UsernamePolicy do
  it "rejects usernames outside the accepted format without querying account data" do
    expect(described_class.new.check("Bad Name")).to have_attributes(available: false, reason: "invalid")
    expect(described_class.new.check("x" * 31)).to have_attributes(available: false, reason: "invalid")
  end

  it "normalizes valid usernames to lowercase" do
    expect(described_class.new.normalize("Backend_Test")).to eq("backend_test")
    expect(described_class::USERNAME_FORMAT.match?("backend_test")).to be(true)
  end
end
