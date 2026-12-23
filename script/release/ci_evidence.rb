# frozen_string_literal: true

require "time"
require_relative "../ci/evidence_provenance"
require_relative "../ci/required_jobs"
require_relative "release_matrix"

# Release readiness for one commit: the CI and Security workflows' own push runs
# on the release branch, for exactly that commit, succeeded. Every job of the
# plan (ReleaseMatrix) ran, and each one's evidence is there, comes from the
# attempt that ran the job, and is valid for the version.
#
# Pure logic over GitHub API data: script/release/check_ci_evidence.rb fetches
# it, both in the `Verify release tag` workflow and locally before signing.
module CiEvidence
  WORKFLOW_PATH = ".github/workflows/ci.yml"
  SECURITY_PATH = ".github/workflows/security.yml"
  EVENT = "push"
  HOST_ARTIFACT = "spec-evidence-host"
  # Jobs of the upgrade verification, which CI calls as one reusable workflow.
  # GitHub names them "upgrade-verification / <job>". Each must have run.
  VERIFICATION = "upgrade-verification"
  VERIFICATION_JOBS = %w[versions database-upgrade frontend search regressions host-core-part host-core].map { |job| "#{VERIFICATION} / #{job}" }.freeze
  # The staging smoke rehearsal, called the same way.
  STAGING = "staging-smoke"
  STAGING_JOBS = [ "#{STAGING} / rehearse" ].freeze
  # The jobs every release-branch push run must have succeeded: all of
  # ci-ok's jobs except the ones skipped on push, plus ci-ok itself.
  REQUIRED_JOBS = (RequiredJobs::SKIPPABLE.reject { |_job, events| events.include?(EVENT) }.keys - [ VERIFICATION, STAGING ] +
                   VERIFICATION_JOBS + STAGING_JOBS + [ "ci-ok" ]).freeze

  # What the jobs upload, without the matrix value at the end.
  ARTIFACTS = {
    "host-integration" => HOST_ARTIFACT,
    "test" => "spec-evidence-standalone-ruby",
    "test-postgres-subset" => "spec-evidence-postgres-subset",
    STAGING_JOBS.first => "staging-smoke-rehearsal"
  }.merge((VERIFICATION_JOBS - [ "#{VERIFICATION} / versions" ]).to_h { |job| [ job, job.sub("#{VERIFICATION} / ", "verification-") ] }).freeze
  # Their own verdict is only the job's result.
  WITHOUT_SUMMARY = [ "test-postgres-subset", STAGING_JOBS.first ].freeze
  WITHOUT_MASTODON = [ "test", "test-postgres-subset", "#{VERIFICATION} / host-core" ].freeze

  # One job that must have run. value: its place in the matrix, if any.
  Expected = Struct.new(:base, :value, :artifact, keyword_init: true) do
    def name = value ? "#{base} (#{value})" : base
  end

  Selection = Struct.new(:run, :state, :errors, :notices) do
    def ok? = state == :success
    def pending? = state == :pending
  end

  Result = Struct.new(:errors, :notices) do
    def ok? = errors.empty?
  end

  module_function

  # runs: workflow runs from the API (any workflow, event or branch). Picks the
  # newest run of `workflow` for this push of `sha` to `branch` in `repo`.
  # Older runs for the same commit are superseded, even when they passed.
  def select_run(runs, sha:, branch:, repo:, workflow: WORKFLOW_PATH, label: "CI")
    notices = []
    candidates = Array(runs).select do |run|
      next false unless run["head_sha"] == sha

      reason = untrusted_reason(run, branch, repo, workflow)
      notices << "Ignored run #{run['id']} (#{run['name']}, #{run['event']}): #{reason}." if reason && run["name"] == label
      reason.nil?
    end

    if candidates.empty?
      return Selection.new(nil, :missing, [
        "No #{workflow} push run on #{branch} for #{sha}. Push the commit to #{branch} " \
        "(a run on an earlier commit, a pull request or a manual run doesn't count)."
      ], notices)
    end

    run = candidates.max_by { |r| [ r["run_number"].to_i, r["run_attempt"].to_i ] }
    (candidates - [ run ]).each { |old| notices << "Run #{old['id']} is superseded by run #{run['id']}." }

    label = "#{label} run #{run['id']} (attempt #{run['run_attempt'] || 1}) for #{sha[0, 12]}"
    if run["status"] != "completed"
      Selection.new(run, :pending, [ "#{label} is still #{run['status']}: #{run['html_url']}" ], notices)
    elsif run["conclusion"] != "success"
      Selection.new(run, :failed, [ "#{label} concluded #{run['conclusion'].inspect}: #{run['html_url']}" ], notices)
    else
      Selection.new(run, :success, [], notices)
    end
  end

  def untrusted_reason(run, branch, repo, workflow)
    path = run["path"].to_s.split("@").first
    return "workflow #{run['path'].inspect} is not #{workflow}" unless path == workflow
    return "event #{run['event'].inspect} is not #{EVENT}" unless run["event"] == EVENT
    return "branch #{run['head_branch'].inspect} is not #{branch}" unless run["head_branch"] == branch
    return "it ran in #{run.dig('repository', 'full_name').inspect}" unless run.dig("repository", "full_name") == repo
    return "its code came from #{run.dig('head_repository', 'full_name').inspect}" unless run.dig("head_repository", "full_name") == repo

    nil
  end

  # Every job of the plan that CI must have run.
  def expected(plan)
    REQUIRED_JOBS.flat_map do |job|
      values = plan.matrices.fetch(job, [ nil ])
      values.map { |value| Expected.new(base: job, value: value, artifact: ARTIFACTS[job] && [ ARTIFACTS[job], value ].compact.join("-")) }
    end
  end

  # jobs: the jobs of every attempt of `run`. Returns { name => job } for the
  # latest one, each with "ran_in", the attempt that really ran it. After a
  # partial rerun GitHub lists a job that was kept once more under the new
  # attempt's number, with the times of the attempt that ran it.
  def latest_jobs(jobs, run)
    jobs.select { |job| job["run_attempt"] == run["run_attempt"] }.to_h do |job|
      same = jobs.select { |other| other.values_at("name", "started_at", "completed_at", "conclusion") == job.values_at("name", "started_at", "completed_at", "conclusion") }
      [ job["name"], job.merge("ran_in" => same.map { |other| other["run_attempt"] }.min) ]
    end
  end

  # names: the jobs that must have run. latest: from .latest_jobs. matrices: the
  # jobs that may have nothing beyond the plan.
  def check_jobs(names, latest, run:, sha:, label: "CI", matrices: [])
    return Result.new([ "GitHub lists no jobs of attempt #{run['run_attempt']} of #{label} run #{run['id']}." ], []) if latest.empty?

    errors = names.flat_map { |name| latest.key?(name) ? job_errors(latest[name], sha, label) : [ "Required #{label} job `#{name}` is not in the run." ] }
    (latest.keys - names).each do |name|
      job = matrices.find { |matrix| name.start_with?("#{matrix} (") } or next
      advice = job == ReleaseMatrix::DATABASE ? "script/upgrade/starting_points.rb no longer picks that release. Re-run all jobs of the run." : "Add it to #{ReleaseMatrix::POLICY}."
      errors << "#{label} job `#{name}` is not in the plan. #{advice}"
    end
    kept = names.count { |name| latest[name] && latest[name]["ran_in"] != run["run_attempt"] }
    Result.new(errors, kept.zero? ? [] : [ "#{kept} jobs of #{label} run #{run['id']} passed in an earlier attempt and were kept." ])
  end

  def job_errors(job, sha, label)
    errors = []
    errors << "#{label} job `#{job['name']}` concluded #{job['conclusion'].inspect}." unless job["conclusion"] == "success"
    errors << "#{label} job `#{job['name']}` ran for #{job['head_sha']}, not for #{sha}." unless job["head_sha"] == sha
    errors
  end

  # Which artifact of the run is each job's. GitHub keeps those of earlier
  # attempts under the same name, so take the one uploaded since the job
  # started. Returns [ { name => artifact }, errors ].
  def select_artifacts(artifacts, entries, latest)
    errors = []
    chosen = entries.filter_map do |entry|
      job = latest[entry.name]
      next if entry.artifact.nil? || job.nil? || job["conclusion"] != "success"

      usable = artifacts.select { |artifact| artifact["name"] == entry.artifact && !artifact["expired"] }
      current = usable.select { |artifact| Time.iso8601(artifact["created_at"]) >= Time.iso8601(job["started_at"]) }
      if usable.empty?
        errors << "Evidence artifact `#{entry.artifact}` is missing or expired. Re-run CI on the release branch for this commit."
      elsif current.empty?
        errors << "Evidence artifact `#{entry.artifact}` is older than the job that should have uploaded it."
      elsif current.size > 1
        errors << "The run has #{current.size} artifacts named `#{entry.artifact}` since that job started, so it isn't clear which one counts."
      else
        next [ entry.artifact, current.first ]
      end
      nil
    end
    [ chosen.to_h, errors ]
  end

  # evidence: { artifact => { "summary" =>, "provenance" => } }, each the parsed
  # file, or nil when it is missing or unreadable.
  def check_evidence(evidence, entries:, latest:, run:, plan:, version:, repo:)
    line = version.split(".").first(3).join(".")
    present = entries.select { |entry| evidence.key?(entry.artifact) }
    errors = present.flat_map do |entry|
      summary, provenance = evidence[entry.artifact].values_at("summary", "provenance")
      found = check_provenance(entry, provenance, run: run, attempt: latest[entry.name]["ran_in"], version: version, repo: repo)
      found += check_results(entry, summary, provenance, line, version, run["head_sha"], plan) unless WITHOUT_SUMMARY.include?(entry.base)
      found
    end
    commits = present.group_by { |entry| evidence[entry.artifact]["provenance"].then { |found| found["mastodon_commit"] if found.is_a?(Hash) } }.except(nil)
    if commits.size > 1
      errors << "The evidence is of different Mastodon commits: #{commits.map { |commit, group| "#{commit} (#{group.map(&:artifact).join(', ')})" }.join('; ')}."
    end
    Result.new(errors, [])
  end

  def check_provenance(entry, provenance, run:, attempt:, version:, repo:)
    name = "Evidence `#{entry.artifact}`"
    return [ "#{name} has no readable #{EvidenceProvenance::FILE}." ] unless provenance.is_a?(Hash)

    missing = EvidenceProvenance::FIELDS.reject { |field| provenance.key?(field) }
    missing << "mastodon_commit" if provenance.key?("mastodon_commit") && provenance["mastodon_commit"].nil? && !WITHOUT_MASTODON.include?(entry.base)
    wanted = {
      "format" => EvidenceProvenance::FORMAT, "artifact" => entry.artifact, "repository" => repo, "workflow" => WORKFLOW_PATH, "event" => EVENT,
      "ref" => "refs/heads/#{run['head_branch']}", "commit" => run["head_sha"], "run_id" => run["id"], "run_attempt" => attempt,
      "job" => entry.base.split(" / ").last, "gem_commit" => run["head_sha"], "gem_version" => version
    }
    ruby = provenance["ruby_version"].to_s
    other_ruby = entry.base == "test" && !ruby.empty? && !ruby.start_with?("#{entry.value}.")
    missing << "ruby_version" if provenance.key?("ruby_version") && ruby.empty?
    (other_ruby ? [ "#{name} ran on Ruby #{ruby.inspect}, not #{entry.value}." ] : []) + missing.map { |field| "#{name} has no #{field} in its provenance." } +
      wanted.except(*missing).reject { |field, value| provenance[field] == value }.map { |field, value| "#{name} has #{field} #{provenance[field].inspect}, not #{value}." }
  end

  def check_results(entry, summary, provenance, line, version, sha, plan)
    return check_specs(entry, summary, provenance, line, version, sha) if %w[test host-integration].include?(entry.base)

    name = "Evidence `#{entry.artifact}`"
    return [ "#{name} has no readable summary.json." ] unless summary.is_a?(Hash)

    errors = []
    errors << "#{name} says #{summary['verdict'].inspect}, not \"passed\"." unless summary["verdict"] == "passed"
    errors + case entry.base.delete_prefix("#{VERIFICATION} / ")
    when "database-upgrade" then check_upgrade(name, summary, plan.starting_points.fetch(entry.value), line, version, sha)
    when "search"
      service = summary["service"].is_a?(Hash) ? summary["service"]["distribution"] : nil
      service == entry.value ? [] : [ "#{name} ran with #{service.inspect}, not #{entry.value}." ]
    when "frontend" then []
    else
      identity = summary["identity"].is_a?(Hash) ? summary["identity"] : {}
      { "gem_version" => version, "mastodon_version" => line }.reject { |key, value| identity[key] == value }
                                                              .map { |key, value| "#{name} tested #{key.tr('_', ' ')} #{identity[key].inspect}, not #{value}." }
    end
  end

  # The specs record what they ran in themselves (spec/rails_helper.rb), so it
  # also has to agree with the job's provenance.
  def check_specs(entry, summary, provenance, line, version, sha)
    errors = check_summary(entry.artifact, summary, line, version)
    return errors unless summary.is_a?(Hash)

    identity = summary["identity"].is_a?(Hash) ? summary["identity"] : {}
    host = entry.base == "host-integration"
    wanted = { "schema_version" => 1, "mode" => host ? "host" : "standalone", "engine_loaded" => true, "strict_host_boot" => host,
               "host_environment_loaded" => host, "gem_commit" => sha }
    wanted.merge!(provenance.slice("ruby_version", "mastodon_commit")) if provenance.is_a?(Hash)
    name = "Evidence `#{entry.artifact}`"
    errors += wanted.reject { |key, value| identity.key?(key) && identity[key] == value }
                    .map { |key, value| "#{name} has #{key} #{identity[key].inspect} in its results, not #{value.inspect}." }
    errors << "#{name} has no rails_version in its results." if identity["rails_version"].to_s.empty?
    errors
  end

  # point: the starting point, from ReleaseMatrix.
  def check_upgrade(name, summary, point, line, version, sha)
    before, after = %w[before after].map { |side| summary.dig("versions", side) || {} }
    from = { "gem_version" => point["gem_version"], "gem_revision" => point["revision"], "gem_commit" => point["commit"] }
    to = { "gem_version" => version, "gem_commit" => sha, "mastodon_version" => line }
    errors = from.reject { |key, value| before[key] == value }.map { |key, value| "#{name} started from #{key} #{before[key].inspect}, not #{value}." }
    errors += to.reject { |key, value| after[key] == value }.map { |key, value| "#{name} ended at #{key} #{after[key].inspect}, not #{value}." }
    errors << "#{name} says it started from #{summary['starting_point'].inspect}, not #{point['roles'].inspect}." unless summary["starting_point"] == point["roles"]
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
