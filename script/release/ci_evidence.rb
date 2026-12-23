# frozen_string_literal: true

require_relative "../ci/required_jobs"

# Release readiness for one commit: the CI workflow's own push run on the
# release branch, for exactly that commit, succeeded in full, and its spec
# evidence (script/ci/check_spec_results.rb) is valid for the version.
#
# Pure logic over GitHub API data: script/release/check_ci_evidence.rb fetches
# it, both in the `Verify release tag` workflow and locally before signing.
module CiEvidence
  WORKFLOW_PATH = ".github/workflows/ci.yml"
  EVENT = "push"
  HOST_ARTIFACT = "spec-evidence-host"
  STANDALONE_ARTIFACT = /\Aspec-evidence-standalone-ruby-(.+)\z/
  # Jobs of the upgrade verification, which CI calls as one reusable workflow.
  # GitHub names them "upgrade-verification / <job>". Each must have run.
  VERIFICATION = "upgrade-verification"
  VERIFICATION_JOBS = %w[versions database-upgrade frontend search regressions host-core-part host-core].map { |job| "#{VERIFICATION} / #{job}" }.freeze
  # The staging smoke rehearsal, called the same way. It uploads no summary.
  STAGING = "staging-smoke"
  STAGING_JOBS = [ "#{STAGING} / rehearse" ].freeze
  # The jobs every release-branch push run must have succeeded: all of
  # ci-ok's jobs except the ones skipped on push, plus ci-ok itself.
  REQUIRED_JOBS = (RequiredJobs::SKIPPABLE.reject { |_job, events| events.include?(EVENT) }.keys - [ VERIFICATION, STAGING ] +
                   VERIFICATION_JOBS + STAGING_JOBS + [ "ci-ok" ]).freeze

  Selection = Struct.new(:run, :state, :errors, :notices) do
    def ok? = state == :success
    def pending? = state == :pending
  end

  Result = Struct.new(:errors, :notices) do
    def ok? = errors.empty?
  end

  module_function

  # runs: workflow runs from the API (any workflow, event or branch). Picks the
  # newest run of the CI workflow for this push of `sha` to `branch` in `repo`.
  # Older runs for the same commit are superseded, even when they passed.
  def select_run(runs, sha:, branch:, repo:)
    notices = []
    candidates = Array(runs).select do |run|
      next false unless run["head_sha"] == sha

      reason = untrusted_reason(run, branch, repo)
      notices << "Ignored run #{run['id']} (#{run['name']}, #{run['event']}): #{reason}." if reason
      reason.nil?
    end

    if candidates.empty?
      return Selection.new(nil, :missing, [
        "No #{WORKFLOW_PATH} push run on #{branch} for #{sha}. Push the commit to #{branch} " \
        "(a run on an earlier commit, a pull request or a manual run doesn't count)."
      ], notices)
    end

    run = candidates.max_by { |r| [ r["run_number"].to_i, r["run_attempt"].to_i ] }
    (candidates - [ run ]).each { |old| notices << "Run #{old['id']} is superseded by run #{run['id']}." }

    label = "CI run #{run['id']} (attempt #{run['run_attempt'] || 1}) for #{sha[0, 12]}"
    if run["status"] != "completed"
      Selection.new(run, :pending, [ "#{label} is still #{run['status']}: #{run['html_url']}" ], notices)
    elsif run["conclusion"] != "success"
      Selection.new(run, :failed, [ "#{label} concluded #{run['conclusion'].inspect}: #{run['html_url']}" ], notices)
    else
      Selection.new(run, :success, [], notices)
    end
  end

  def untrusted_reason(run, branch, repo)
    path = run["path"].to_s.split("@").first
    return "workflow #{run['path'].inspect} is not #{WORKFLOW_PATH}" unless path == WORKFLOW_PATH
    return "event #{run['event'].inspect} is not #{EVENT}" unless run["event"] == EVENT
    return "branch #{run['head_branch'].inspect} is not #{branch}" unless run["head_branch"] == branch
    return "it ran in #{run.dig('repository', 'full_name').inspect}" unless run.dig("repository", "full_name") == repo
    return "its code came from #{run.dig('head_repository', 'full_name').inspect}" unless run.dig("head_repository", "full_name") == repo

    nil
  end

  # jobs: the jobs of the selected run's latest attempt.
  def check_jobs(jobs, required: REQUIRED_JOBS)
    errors = []
    required.each do |name|
      matching = Array(jobs).select { |job| job["name"] == name || job["name"].to_s.start_with?("#{name} (") }
      if matching.empty?
        errors << "Required CI job `#{name}` is not in the run."
        next
      end
      matching.reject { |job| job["conclusion"] == "success" }.each do |job|
        errors << "CI job `#{job['name']}` concluded #{job['conclusion'].inspect}."
      end
    end
    Result.new(errors, [])
  end

  # summaries: { artifact name => parsed summary.json, or nil if unreadable }
  # for the run's spec-evidence-* and verification-* artifacts. jobs: as for
  # .check_jobs, to know which Ruby versions and verification jobs ran.
  def check_evidence(summaries, jobs:, version:)
    errors = []
    line = version.to_s.split(".").first(3).join(".")

    expected = [ HOST_ARTIFACT ]
    Array(jobs).each do |job|
      ruby = job["name"].to_s[/\Atest \((.+)\)\z/, 1]
      expected << "spec-evidence-standalone-ruby-#{ruby}" if ruby
    end
    errors << "The run has no standalone `test` jobs, so there is no standalone evidence." if expected.size == 1

    expected.each do |name|
      unless summaries.key?(name)
        errors << "Evidence artifact `#{name}` is missing or expired. Re-run CI on the release branch for this commit."
        next
      end
      errors.concat(check_summary(name, summaries[name], line, version))
    end

    verification_artifacts(jobs).each do |name|
      if !summaries.key?(name)
        errors << "Evidence artifact `#{name}` is missing or expired. Re-run CI on the release branch for this commit."
      elsif !summaries[name].is_a?(Hash)
        errors << "Evidence `#{name}` has no readable summary.json."
      else
        errors.concat(check_verification_summary(name, summaries[name], line, version))
      end
    end

    Result.new(errors, [])
  end

  # "upgrade-verification / search (opensearch)" uploads
  # "verification-search-opensearch". `versions` uploads nothing.
  def verification_artifacts(jobs)
    Array(jobs).filter_map do |job|
      match = job["name"].to_s.match(%r{\A#{VERIFICATION} / ([a-z-]+)(?: \((.+)\))?\z})
      next if match.nil? || match[1] == "versions"

      [ "verification", match[1], match[2] ].compact.join("-")
    end
  end

  def check_verification_summary(name, summary, line, version)
    errors = []
    errors << "Evidence `#{name}` says #{summary['verdict'].inspect}, not \"passed\"." unless summary["verdict"] == "passed"
    return errors unless summary.key?("identity")

    { "gem_version" => version, "mastodon_version" => line }.each do |key, wanted|
      actual = summary["identity"].is_a?(Hash) ? summary["identity"][key] : nil
      errors << "Evidence `#{name}` tested #{key.tr('_', ' ')} #{actual.inspect}, not #{wanted}." unless actual == wanted
    end
    errors
  end

  def check_summary(name, summary, line, version)
    return [ "Evidence `#{name}` has no readable summary.json." ] unless summary.is_a?(Hash)

    errors = []
    suite = name == HOST_ARTIFACT ? "host" : "standalone"
    errors << "Evidence `#{name}` is for the #{summary['suite'].inspect} suite, not #{suite}." if summary["suite"] != suite
    unless summary["verdict"] == "passed"
      errors << "Evidence `#{name}` was not accepted: #{Array(summary['errors']).first(3).join(' ')}".strip
    end

    identity = summary["identity"] || {}
    if identity["gem_version"] != version
      errors << "Evidence `#{name}` tested gem #{identity['gem_version'].inspect}, not #{version}."
    end
    if suite == "host" && identity["mastodon_version"].to_s.sub(/\+.*\z/, "") != line
      errors << "Evidence `#{name}` tested Mastodon #{identity['mastodon_version'].inspect}, not #{line}."
    end
    errors
  end
end
