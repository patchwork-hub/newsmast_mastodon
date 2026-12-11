# frozen_string_literal: true

require "spec_helper"
require_relative "../../script/upgrade/method_drift"

# Every prepended method that replaces upstream behaviour (never calls `super`)
# must have a baseline in config/method_baselines.yml, so bin/check-method-drift
# can flag upstream changes inside it on a Mastodon bump (RUNBOOK Phase B.5).
RSpec.describe "Method override baselines" do
  discovered = MethodDrift.discover_overrides
  manifest   = MethodDrift.load_manifest
  keys       = manifest.map { |entry| entry["key"] }

  it "discovers the known full-method copies" do
    expect(discovered.map(&:key)).to include(
      "Api::V1::AccountsController#create",
      "PostStatusService#postprocess_status!",
      "AccountStatusesFilter#results",
      "User#prepare_new_user!"
    )
  end

  it "resolves every prepended module in prepend_concerns.rb to gem source" do
    unresolved = MethodDrift.prepends.map(&:last).reject { |name| MethodDrift.resolve_module(name) }

    expect(unresolved).to be_empty
  end

  it "tracks every replacing override in config/method_baselines.yml" do
    untracked = discovered.map(&:key) - keys

    expect(untracked).to be_empty,
      "Untracked replacing overrides: #{untracked.join(', ')}. " \
      "Run bin/check-method-drift <pristine upstream checkout> --update."
  end

  it "has no stale entries in config/method_baselines.yml" do
    expect(keys - discovered.map(&:key)).to be_empty
  end

  it "records a file and baseline for every upstream method" do
    incomplete = manifest.select do |entry|
      entry["upstream"] && (entry["upstream_file"].to_s.empty? || entry["baseline_sha256"].to_s.empty?)
    end

    expect(incomplete.map { |entry| entry["key"] }).to be_empty
  end

  it "ignores methods that call super" do
    source = <<~RUBY
      module Example
        def wraps = super
        def forwards(...) = super(...)
        def replaces = 1
      end
    RUBY
    mod  = Prism.parse(source).value.statements.body.first
    defs = MethodDrift.direct_defs(mod).reject { |defn| MethodDrift.calls_super?(defn) }

    expect(defs.map(&:name)).to eq([ :replaces ])
  end
end
