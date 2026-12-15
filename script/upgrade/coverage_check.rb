# frozen_string_literal: true

require "date"
require_relative "coverage_tests"
require_relative "verification"
require_relative "../ci/spec_results"

# Decides whether focused tests and Mastodon's own suite count as evidence for
# an upgrade. Pure logic: script/ci/check_coverage.rb reads the files.
module CoverageCheck
  MODES = { "engine" => "host", "upstream" => "upstream" }.freeze
  EXCEPTION_FIELDS = %w[file description reason owner expires].freeze
  MAX_LISTED = 60

  # One suite's run: the RSpec JSON report, the recorded identity and RSpec's
  # exit status, each nil when missing.
  Run = Struct.new(:report, :identity, :exit_code, keyword_init: true)

  class PolicyError < StandardError; end

  module_function

  # Mastodon's own examples that fail because the engine changes what they
  # test (host_core.known_failures in config/upgrade_policy.yml).
  def load_policy(data)
    entries = data.is_a?(Hash) ? data.dig("host_core", "known_failures") : nil
    raise PolicyError, "the policy has no host_core.known_failures list" unless entries.is_a?(Array)

    entries.each do |entry|
      missing = EXCEPTION_FIELDS.reject { |field| entry.is_a?(Hash) && !entry[field].to_s.strip.empty? }
      raise PolicyError, "known failure #{entry.inspect} needs #{missing.join(', ')}" if missing.any?
      raise PolicyError, "known failure #{entry['description'].inspect}: expires must be a date (YYYY-MM-DD)" unless entry["expires"].is_a?(Date)
    end
    keys = entries.map { |entry| entry.values_at("file", "description") }
    duplicate = keys.find { |key| keys.count(key) > 1 }
    raise PolicyError, "duplicate known failure: #{duplicate.join(' ')}" if duplicate

    entries
  end

  # Findings for a run that can't be used at all: it is missing, or is not the
  # suite, versions or engine it claims to be. Failing examples are not its
  # business. Empty means the report can be read.
  def usable(label, suite, run, mastodon_version:, gem_version:)
    return [ Verification.blocked("#{label}: the #{suite} tests did not run") ] if run.nil? || run.report.nil?

    errors = []
    examples = SpecResults.check_report(run.report, errors)
    if examples
      counts = SpecResults::STATUSES.to_h { |status| [ status, examples.count { |e| e["status"] == status } ] }
      SpecResults.check_counts(run.report["summary"], examples, counts, errors)
      # On the previous Mastodon only tests that must fail may have run.
      # .previous checks why each one failed.
      errors.reject! { |error| error.start_with?("No example passed") } if counts["failed"].positive?
      # RSpec exits with 1 when examples fail, and only then.
      errors << "RSpec exited with status #{run.exit_code.inspect}" unless run.exit_code == (counts["failed"].zero? ? 0 : 1)
    end
    identity = run.identity.is_a?(Hash) ? run.identity : {}
    errors << "the engine was not loaded" unless identity["engine_loaded"] == true
    errors << "expected the #{MODES.fetch(suite)} suite, not #{identity['mode'].inspect}" unless identity["mode"] == MODES.fetch(suite)
    { "mastodon_version" => mastodon_version, "gem_version" => gem_version }.each do |key, wanted|
      actual = identity[key].to_s.sub(/\+.*\z/, "")
      errors << "expected #{key.tr('_', ' ')} #{wanted}, not #{identity[key].inspect}" unless actual == wanted
    end
    errors.map { |error| Verification.failed("#{label}, #{suite} tests: #{error}") }
  end

  # The tests with `previous` must fail there, for the stated reason. Returns
  # [ findings, outcomes ].
  def previous(tests, runs)
    findings = []
    outcomes = tests.select(&:fails_with).map do |test|
      found = Array(runs[test.suite]&.report&.fetch("examples", nil)).select { |example| test.match?(example) }
      message = found.map { |example| example.dig("exception", "message") }.join("\n")
      problem =
        if found.empty? then "did not run"
        elsif found.any? { |example| example["status"] != "failed" }
          "#{found.map { |example| example['status'] }.uniq.join(', ')}, so it doesn't detect the problem"
        elsif !message.include?(test.fails_with) then "failed for another reason than #{test.fails_with.inspect}: #{message.strip.lines.first(4).map(&:strip).join(' ')[0, 400]}"
        end
      findings << Verification.failed("On the previous Mastodon, #{test.label} #{problem}") if problem
      { "test" => test.label, "outcome" => problem || "failed as expected", "message" => message.strip[0, 1000] }
    end
    [ findings, outcomes ]
  end

  # Failing examples that no reviewed entry explains, and entries that are out
  # of date. complete: the whole suite ran, so an unused entry is worth a note.
  def failures(label, suite, run, known:, today:, complete: false)
    failed = Array(run&.report&.fetch("examples", nil)).select { |example| example["status"] == "failed" }
    known = suite == "upstream" ? known : []
    entry_for = ->(example) { known.find { |k| k["file"] == path(example) && k["description"] == example["full_description"] } }
    excused, unknown = failed.partition { |example| entry_for.call(example) }

    findings = unknown.first(MAX_LISTED).map do |example|
      reason = example.dig("exception", "message").to_s.strip.lines.first(3).map(&:strip).reject(&:empty?).join(" ")[0, 240]
      Verification.failed("#{label}: #{path(example)}:#{example['line_number']} #{example['full_description'].inspect} failed: #{reason}")
    end
    findings << Verification.failed("#{label}: #{unknown.size - MAX_LISTED} more examples failed") if unknown.size > MAX_LISTED
    expired = excused.map { |example| entry_for.call(example) }.select { |entry| entry["expires"] < today }
    findings += expired.map { |entry| Verification.failed("The known failure #{entry['description'].inspect} expired on #{entry['expires'].iso8601} (owner #{entry['owner']})") }

    unused = complete ? known - excused.map { |example| entry_for.call(example) } : []
    notices = unused.map { |entry| "Known failure no longer fails: #{entry['file']} #{entry['description'].inspect}. Remove it from the policy." }
    [ findings, notices, excused.size ]
  end

  # No reviewed exception may cover an example that a coverage row names.
  def check_exceptions(known, tests)
    clash = known.find { |entry| tests.any? { |t| t.suite == "upstream" && t.description && t.file == entry["file"] && t.description == entry["description"] } }
    raise PolicyError, "#{clash['file']} #{clash['description'].inspect} is required coverage and can't be a known failure" if clash
  end

  def counts(run)
    examples = Array(run&.report&.fetch("examples", nil))
    SpecResults::STATUSES.to_h { |status| [ status, examples.count { |e| e["status"] == status } ] }.merge("examples" => examples.size)
  end

  def path(example) = example["file_path"].to_s.delete_prefix("./")
end
