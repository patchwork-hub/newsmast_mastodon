# frozen_string_literal: true

require "spec_helper"
require "yaml"
require_relative "../../lib/newsmast_mastodon/install_manifest"

# Every host file that `newsmast_mastodon:install` overwrites must be listed in
# config/override_baselines.yml, otherwise `bin/check-override-drift` cannot
# warn when upstream changes the file on a Mastodon bump (RUNBOOK Phase E.4).
RSpec.describe "Override manifest completeness" do
  root           = File.expand_path("../..", __dir__)
  manifest       = YAML.safe_load_file(File.join(root, "config/override_baselines.yml")).fetch("overrides")
  manifest_paths = manifest.map { |entry| entry["path"] }

  # The installer copies exactly the files in NewsmastMastodon::InstallManifest,
  # including every Chewy index under app/chewy/newsmast_mastodon/.
  chewy_files     = Dir.glob(File.join(root, NewsmastMastodon::InstallManifest::CHEWY_SOURCE, "*.rb")).map { |f| File.basename(f) }
  installed_paths = NewsmastMastodon::InstallManifest.entries(chewy_files).map(&:target)

  it "finds the overrides installed by newsmast_mastodon:install" do
    expect(installed_paths).to include(
      "app/javascript/mastodon/actions/compose.js",
      "app/views/admin/shared/_status.html.haml",
      "app/chewy/statuses_index.rb"
    )
  end

  installed_paths.uniq.each do |path|
    it "tracks #{path} in config/override_baselines.yml" do
      expect(manifest_paths).to include(path),
        "#{path} is installed by newsmast_mastodon:install but missing from " \
        "config/override_baselines.yml; add it and run bin/check-override-drift --update."
    end
  end

  it "records a baseline for every upstream override" do
    missing = manifest.select { |entry| entry["upstream"] && entry["baseline_sha256"].to_s.empty? }

    expect(missing.map { |entry| entry["path"] }).to be_empty
  end
end
