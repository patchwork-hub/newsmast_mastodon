# frozen_string_literal: true

require "spec_helper"
require_relative "../../script/ci/feature_report"

# config/features says what this gem has to do, and which tests show it.
# docs/ci/features.md explains it.
RSpec.describe "The registered features" do
  root = File.expand_path("../..", __dir__)
  registry = FeatureRegistry.new(FeatureReport.files(root))

  it "are described completely" do
    # A gap that expired doesn't fail unrelated pull requests; the report has it.
    expect(registry.problems(today: Date.new(2000, 1, 1))).to be_empty
  end

  it "cover each service, worker, setting and changed class or file of this gem" do
    inventory = FeatureCoverage.inventory(registry, FeatureInventory.from_files(root)).compact
    expect(inventory.keys).to include("services", "workers", "flags", "overrides")
    expect(inventory.transform_values { |found| found.slice("unclassified", "unknown") }).to all(satisfy { |_, found| found.values.all?(&:empty?) })
  end

  # Only for the files that this run has loaded.
  it "name tests by their whole name" do
    names = RSpec.world.all_examples.group_by { |example| File.expand_path(example.metadata[:rerun_file_path] || example.file_path) }
                 .transform_values { |examples| examples.map(&:full_description) }
    missing = registry.cases.reject do |entry|
      loaded = entry["file"] && names[File.join(root, entry["file"])]
      loaded.nil? || loaded.count(entry["name"]) == 1
    end
    expect(missing.map { |entry| "#{entry['id']}: #{entry['file']}: #{entry['name']}" }).to be_empty
  end
end
