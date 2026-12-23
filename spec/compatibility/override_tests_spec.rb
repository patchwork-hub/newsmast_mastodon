# frozen_string_literal: true

require "spec_helper"
require "date"
require "yaml"
require_relative "../../script/upgrade/method_drift"

# Everything this gem changes in Mastodon has a test that would notice if the
# change stopped working. config/override_tests.yml says which.
RSpec.describe "Tests of the overrides" do
  root = File.expand_path("../..", __dir__)
  list = YAML.safe_load_file(File.join(root, "config/override_tests.yml"), permitted_classes: [ Date ])
  files = list["files"].transform_values { |tests| tests.except("scenarios") }
  named = list["classes"].to_h { |entry| [ entry.values_at("class", "module"), entry["tests"] ] }.merge(files)

  it "covers every module that the gem adds to a class of Mastodon" do
    expect(list["classes"].map { |entry| entry.values_at("class", "module") }).to match_array(MethodDrift.hooks.map { |hook| hook.first(2) })
  end

  it "covers every file of Mastodon that the gem replaces" do
    overrides = YAML.safe_load_file(File.join(root, "config/override_baselines.yml"))["overrides"]
    expect(list["files"].keys).to match_array(overrides.map { |entry| entry["path"] })
  end

  it "has a browser test for every page and every part of the web app" do
    pages = files.select { |path, _| path.start_with?("app/javascript/", "app/views/") }
    expect(pages.reject { |_, tests| tests.keys.any? { |file| file.start_with?("spec/browser/") } }).to be_empty
  end

  it "names tests that exist" do
    missing = named.flat_map do |override, tests|
      next [ "#{override}: no tests" ] if tests.nil? || tests.empty?

      tests.flat_map do |file, examples|
        path = File.join(root, file)
        next [ "#{override}: #{file}" ] unless File.file?(path)

        source = File.read(path, encoding: "UTF-8")
        (examples == "all" ? [] : Array(examples)).reject { |text| source.include?("it #{text.inspect} do") || source.include?("it #{text.inspect}, :") }
                                                  .map { |text| "#{override}: #{file}: #{text}" }
      end
    end

    expect(missing).to be_empty
  end
end
