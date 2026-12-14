# frozen_string_literal: true

require "spec_helper"
require_relative "../../../lib/newsmast_mastodon/install_manifest"

RSpec.describe NewsmastMastodon::InstallManifest do
  let(:gem_root) { File.expand_path("../../..", __dir__) }
  let(:chewy_files) { Dir.glob(File.join(gem_root, described_class::CHEWY_SOURCE, "*.rb")).map { |f| File.basename(f) } }

  it "lists every file the installer writes, and each source exists in the gem" do
    entries = described_class.entries(chewy_files)
    expect(entries.map(&:target)).to include("app/chewy/statuses_index.rb", "app/javascript/mastodon/actions/compose.js",
                                             "app/views/admin/shared/_status.html.haml")
    entries.each { |entry| expect(File).to exist(File.join(gem_root, entry.source)), entry.source }
  end

  it "strips the gem namespace from Chewy indexes only" do
    chewy, copy = described_class.entries([ "statuses_index.rb" ]).values_at(0, 1)
    source = "class NewsmastMastodon::StatusesIndex < Chewy::Index\nend\n"
    expect(described_class.installed_content(chewy, source)).to eq("class StatusesIndex < Chewy::Index\nend\n")
    expect(described_class.installed_content(copy, source)).to eq(source)
  end

  it "recognises a marker written at any time, and nothing else" do
    expect(described_class.marker?(described_class.marker_content("2026-12-14 10:00:00 UTC"))).to be(true)
    expect(described_class.marker?(described_class.marker_content("x") + "extra\n")).to be(false)
  end
end
