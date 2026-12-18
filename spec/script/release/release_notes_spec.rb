# frozen_string_literal: true

require "open3"
require "rbconfig"
require "tmpdir"

RSpec.describe "script/release/release_notes.rb" do
  let(:script) { File.expand_path("../../../script/release/release_notes.rb", __dir__) }

  let(:changelog) do
    <<~MD
      # Changelog

      ## [Unreleased]

      - Not released yet.

      ## [4.7.7.0] - 2026-12-12

      Intro line.

      ### Fixed

      - A fix.

      ## [4.7.6.0] - 2026-12-12

      - Older entry.
    MD
  end

  def notes(version, text = changelog)
    Dir.mktmpdir do |dir|
      path = File.join(dir, "CHANGELOG.md")
      File.write(path, text)
      Open3.capture3(RbConfig.ruby, script, version, path)
    end
  end

  it "prints the tag pin and only that version's CHANGELOG entry" do
    out, err, status = notes("4.7.7.0")

    expect(status).to be_success, err
    expect(out).to start_with("Targets Mastodon 4.7.7. Pin it in the host Gemfile:")
    expect(out).to include(%(gem "newsmast_mastodon", git: "https://github.com/patchwork-hub/newsmast_mastodon.git", tag: "v4.7.7.0"))
    expect(out).to include("Intro line.", "### Fixed", "- A fix.")
    expect(out).not_to include("Not released yet.", "Older entry.", "## [")
  end

  it "takes the last entry up to the end of the file" do
    out, _err, status = notes("4.7.6.0")

    expect(status).to be_success
    expect(out).to include("- Older entry.")
  end

  it "fails when the version has no dated entry" do
    _out, err, status = notes("4.7.8.0", changelog.sub("[4.7.7.0] - 2026-12-12", "[4.7.8.0] - Unreleased"))

    expect(status).not_to be_success
    expect(err).to include("no dated entry for 4.7.8.0")
  end
end
