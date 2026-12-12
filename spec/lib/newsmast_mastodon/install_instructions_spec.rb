# frozen_string_literal: true

require "spec_helper"
require "newsmast_mastodon/version"
require "newsmast_mastodon/install_instructions"

RSpec.describe NewsmastMastodon::InstallInstructions do
  describe ".gemfile_pin" do
    it "pins the release tag for the running gem version" do
      expect(described_class.gemfile_pin).to eq(
        %(gem "newsmast_mastodon", git: "https://github.com/patchwork-hub/newsmast_mastodon.git", tag: "v#{NewsmastMastodon::VERSION}")
      )
    end

    it "builds the tag from the given version" do
      expect(described_class.gemfile_pin("4.8.0.1")).to end_with(%(tag: "v4.8.0.1"))
    end
  end

  it "is what the install task shows instead of a hardcoded version" do
    rake = File.read(File.expand_path("../../../lib/tasks/newsmast_mastodon/install.rake", __dir__))

    expect(rake).to include("NewsmastMastodon::InstallInstructions.gemfile_pin")
    expect(rake).not_to match(/gem ['"]newsmast_mastodon['"],\s*['"]\d/)
  end
end
