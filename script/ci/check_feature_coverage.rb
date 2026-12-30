# frozen_string_literal: true

# Decides whether the `feature-coverage` job passes: every registered feature
# needs evidence from this run, see docs/ci/features.md.
#
#   EVENT_NAME=pull_request ruby script/ci/check_feature_coverage.rb features/feature-results.json
#
# Reads what script/ci/feature_report.rb wrote. GITHUB_SHA and GITHUB_RUN_ID
# say which run the report must be of.
#
# Exit status: 0 everything is shown or has a known gap, 1 it isn't, 2 a wrong
# call.

require "json"

module CheckFeatureCoverage
  SCHEMA = 1
  NO_REGISTRY = "the base has no registry"
  # A scenario with a known gap doesn't block until the gap expires, which is a
  # finding of the report.
  ACCEPTED = %w[passed gap].freeze

  module_function

  # report: the parsed feature-results.json, nil when there is none.
  def errors(report, commit:, run_id:, event_name:)
    return [ "There is no readable feature report." ] unless report.is_a?(Hash)
    return [ "The feature report has schema #{report['schema_version'].inspect}, not #{SCHEMA}." ] unless report["schema_version"] == SCHEMA

    source_errors(report["run"], commit, run_id) + comparison_errors(report["baseline"], event_name) + content_errors(report)
  end

  def source_errors(run, commit, run_id)
    run = {} unless run.is_a?(Hash)
    [ ("The feature report is of commit #{run['commit'].inspect.delete('"')}, not #{commit}." unless run["commit"] == commit),
      ("The feature report is of run #{run['id'].inspect.delete('"')}, not #{run_id}." unless run["id"] == run_id) ].compact
  end

  # Without the comparison, a pull request could take out what it doesn't meet.
  def comparison_errors(baseline, event_name)
    return [] unless event_name == "pull_request"

    baseline = {} unless baseline.is_a?(Hash)
    baseline["changes"].is_a?(Array) || baseline["note"] == NO_REGISTRY ? [] : [ "The registry wasn't compared with the base of the pull request." ]
  end

  def content_errors(report)
    empty = %w[results scenarios].reject { |key| report[key].is_a?(Array) && report[key].any? }.map { |key| "The feature report has no #{key}." }
    # One line for each status: a job that failed leaves most scenarios
    # incomplete, and the findings above say why.
    open = Array(report["scenarios"]).grep(Hash).reject { |entry| ACCEPTED.include?(entry["status"]) }.group_by { |entry| entry["status"] }.map do |status, entries|
      "#{entries.size} #{entries.one? ? 'scenario is' : 'scenarios are'} #{status}: #{entries.map { |entry| entry['scenario'] }.join(', ')}"
    end
    findings = report["findings"].is_a?(Array) ? report["findings"].map(&:to_s) : [ "The feature report has no findings, not even an empty list." ]
    empty + findings + open
  end

  def run(argv, env: ENV, out: $stdout)
    commit, run_id, event_name = env.values_at("GITHUB_SHA", "GITHUB_RUN_ID", "EVENT_NAME").map(&:to_s)
    if argv.size != 1 || [ commit, run_id, event_name ].any?(&:empty?)
      out.puts "::error::Usage: GITHUB_SHA=... GITHUB_RUN_ID=... EVENT_NAME=... check_feature_coverage.rb REPORT"
      return 2
    end

    report = read(argv.first)
    errors = errors(report, commit: commit, run_id: run_id, event_name: event_name)
    Array(report && report["notices"]).each { |notice| out.puts "::warning::#{line(notice)}" }
    errors.each { |error| out.puts "::error::#{line(error)}" }
    return 1 if errors.any?

    gaps = report["scenarios"].count { |entry| entry["status"] == "gap" }
    out.puts "Every registered feature has evidence from this run#{" or, for #{gaps} scenarios, a known gap" if gaps.positive?}."
    0
  end

  def read(path)
    data = JSON.parse(File.read(path, encoding: "UTF-8"))
    data if data.is_a?(Hash)
  rescue JSON::ParserError, SystemCallError
    nil
  end

  def line(text) = text.to_s.gsub(/\s+/, " ")
end

exit CheckFeatureCoverage.run(ARGV) if $PROGRAM_NAME == __FILE__
