# frozen_string_literal: true

# The tests that cover an upgrade, and whether they ran and passed.
#
# A test is an engine spec (this repository, run inside the host) or an
# upstream spec (Mastodon's own, run with the engine installed):
#
#   - spec/integration/upstream_security_spec.rb        # engine, whole file
#   - suite: upstream
#     file: spec/policies/collection_policy_spec.rb
#     description: CollectionPolicy show? denies access  # optional: one example
#     previous:                                          # optional
#       fails_with: not to grant
#
# `previous` says the example must fail on the previous Mastodon with that
# text in its failure message, which shows that it detects the problem.
#
# Standard library only.
module CoverageTests
  SUITES = %w[engine upstream].freeze
  KEYS = %w[suite file description previous].freeze

  class Error < StandardError; end

  Test = Struct.new(:suite, :file, :description, :fails_with, keyword_init: true) do
    def label = [ suite == "upstream" ? "Mastodon's #{file}" : file, (description.inspect if description) ].compact.join(" ")

    def match?(example)
      example["file_path"].to_s.delete_prefix("./") == file && (description.nil? || example["full_description"] == description)
    end
  end

  # RSpec JSON reports by suite. excused: upstream examples that are known to
  # fail with the engine installed, each with "file" and "description".
  class Evidence
    def initialize(reports, excused = [])
      @reports = reports
      @excused = excused
    end

    def description
      @reports.map { |suite, report| "#{suite}: RSpec report with #{examples(suite).size} examples" if report }.compact.join("; ")
    end

    def examples(suite) = Array(@reports[suite]&.fetch("examples", nil))

    # "passed", or why the test doesn't count. A reviewed exception only
    # covers a whole file's other examples, never an example named by itself.
    def result(test)
      found = examples(test.suite).select { |example| test.match?(example) }
      return "did not run" if found.empty?

      found = found.reject { |example| excused?(test, example) } if test.description.nil?
      return "failed" if found.any? { |example| example["status"] == "failed" }
      return "had no passing example" if found.none? { |example| example["status"] == "passed" }
      return "had pending examples" unless found.all? { |example| example["status"] == "passed" }

      "passed"
    end

    private

    def excused?(test, example)
      test.suite == "upstream" && example["status"] == "failed" &&
        @excused.any? { |entry| entry["file"] == test.file && entry["description"] == example["full_description"] }
    end
  end

  module_function

  def parse(entries)
    Array(entries).map do |entry|
      entry = { "file" => entry } if entry.is_a?(String)
      raise Error, "a test must be a path or a mapping, not #{entry.inspect}" unless entry.is_a?(Hash)

      unknown = entry.keys - KEYS
      raise Error, "unknown keys for test #{entry['file']}: #{unknown.join(', ')}" if unknown.any?

      suite = entry.fetch("suite", "engine")
      raise Error, "test #{entry['file']}: suite must be #{SUITES.join(' or ')}" unless SUITES.include?(suite)
      # The path ends up on a command line and is copied between checkouts.
      unless entry["file"].to_s.match?(%r{\Aspec/(?:[\w-]+/)*[\w-]+_spec\.rb\z})
        raise Error, "#{entry['file'].inspect} is not a spec file path"
      end

      Test.new(suite: suite, file: entry["file"], description: entry["description"], fails_with: previous(entry))
    end
  end

  def previous(entry)
    return unless entry.key?("previous")

    text = entry["previous"].is_a?(Hash) ? entry["previous"]["fails_with"].to_s : ""
    if entry["description"].to_s.empty? || text.strip.empty?
      raise Error, "test #{entry['file']}: previous needs the example's description and fails_with, part of its failure message"
    end

    text
  end

  # config/upgrade_coverage.yml => { name => { "paths" => [...], "tests" => [Test] } }
  def load_areas(data)
    areas = data.is_a?(Hash) ? data["areas"] : nil
    raise Error, "the coverage file has no areas" unless areas.is_a?(Hash) && areas.any?

    areas.to_h do |name, area|
      paths = Array(area["paths"])
      tests = parse(area["tests"])
      raise Error, "area #{name} needs paths and tests" if paths.empty? || tests.empty?

      [ name, { "paths" => paths, "tests" => tests } ]
    end
  end

  # Every test named by the areas and the reviewed decisions.
  def all(areas, decisions)
    listed = %w[advisories fixes decisions].flat_map { |key| Array(decisions[key]) }.flat_map { |entry| parse(entry["tests"]) }
    (areas.values.flat_map { |area| area["tests"] } + listed).uniq
  end
end
