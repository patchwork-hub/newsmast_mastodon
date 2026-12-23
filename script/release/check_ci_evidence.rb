# frozen_string_literal: true

# Checks that a release commit passed CI and the Security workflow: the newest
# push run of each on its mastodon-X.Y.Z branch, for exactly that commit. Every
# job that config/release_matrix.yml and script/upgrade/starting_points.rb plan
# for the commit must have run and succeeded, with valid evidence from the
# attempt that ran it. Needs the commit and every release tag in this checkout.
#
# In the `Verify release tag` workflow (after the tag is pushed):
#   ruby script/release/check_ci_evidence.rb --tag v4.7.7.1 --expect-sha "$GITHUB_SHA" --wait 5400
#
# Before signing, on the commit you are about to tag (needs `gh auth login`):
#   ruby script/release/check_ci_evidence.rb --sha "$(git rev-parse HEAD)" --version 4.7.7.1
#
# Exit status: 0 ready, 1 not ready (or CI still running after --wait seconds),
# 2 invalid invocation or a GitHub API error.

require "json"
require "open3"
require "optparse"
require "tempfile"
require_relative "ci_evidence"
require_relative "release_matrix"

module CheckCiEvidence
  TAG = /\Av(\d+\.\d+\.\d+\.\d+)\z/
  VERSION = /\A\d+\.\d+\.\d+\.\d+\z/

  class ApiError < StandardError; end

  # Talks to GitHub through the gh CLI (GH_TOKEN, or `gh auth login` locally).
  class GhClient
    def initialize(repo)
      @repo = repo
    end

    def get(path)
      out, err, status = Open3.capture3("gh", "api", "-H", "Accept: application/vnd.github+json", "repos/#{@repo}/#{path}")
      raise ApiError, "gh api repos/#{@repo}/#{path} failed: #{err.strip}" unless status.success?

      JSON.parse(out)
    end

    # Every entry of a list that GitHub returns in pages.
    def list(path, key)
      entries = []
      (1..).each do |page|
        found = get("#{path}#{path.include?('?') ? '&' : '?'}per_page=100&page=#{page}")
        entries.concat(found.fetch(key))
        return entries if found.fetch(key).empty? || entries.size >= found.fetch("total_count")
      end
    end

    # By ID, because a run can have more than one artifact of a name. Each file
    # is nil when it is missing or not JSON.
    def evidence(artifact)
      Tempfile.create([ "evidence", ".zip" ], binmode: true) do |zip|
        path = "repos/#{@repo}/actions/artifacts/#{artifact.fetch('id')}/zip"
        _out, err, status = Open3.capture3("sh", "-c", 'exec gh api "$1" > "$2"', "sh", path, zip.path)
        raise ApiError, "gh api #{path} failed: #{err.strip}" unless status.success?

        names, status = Open3.capture2("unzip", "-Z1", zip.path, err: File::NULL)
        raise ApiError, "#{artifact['name']} is not a readable archive" unless status.success?

        { "summary" => "summary.json", "provenance" => EvidenceProvenance::FILE }.transform_values { |file| read(zip.path, names.lines(chomp: true), file) }
      end
    end

    private

    # The one nearest to the top: evidence can contain that of other jobs.
    def read(zip, names, file)
      found = names.select { |name| File.basename(name) == file }.group_by { |name| name.count("/") }.min_by(&:first)&.last
      return unless found&.one?

      text, status = Open3.capture2("unzip", "-p", zip, found.first)
      JSON.parse(text) if status.success?
    rescue JSON::ParserError
      nil
    end
  end

  DOWNLOADS = 5 # at once

  module_function

  def run(argv, env: ENV, out: $stdout, client: nil, sleeper: ->(seconds) { sleep(seconds) }, clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }, planner: method(:plan))
    options = parse(argv, env)
    client ||= GhClient.new(options[:repo])

    sha = options[:sha] || resolve_tag(client, options[:tag])
    if options[:expect_sha] && options[:expect_sha] != sha
      return fail_with(out, [ "#{options[:tag]} points to #{sha}, but this workflow is running for #{options[:expect_sha]}. Was the tag moved?" ])
    end

    branch = "mastodon-#{options[:version].split('.').first(3).join('.')}"
    out.puts "Checking CI for #{sha} on #{branch} (#{options[:version]})."

    selections = wait_for_runs(client, sha, branch, options, out, sleeper, clock)
    selections.flat_map(&:notices).each { |n| out.puts "::notice::#{n}" }
    unless selections.all?(&:ok?)
      errors = selections.flat_map(&:errors)
      if selections.any?(&:pending?)
        errors << "CI hasn't finished. Re-run this job once it has: gh run rerun #{env.fetch('GITHUB_RUN_ID', '<this run>')} --failed"
      end
      return fail_with(out, errors)
    end

    results = check_runs(client, *selections.map(&:run), sha, options, planner)
    results.flat_map(&:notices).each { |n| out.puts "::notice::#{n}" }
    errors = results.flat_map(&:errors)
    return fail_with(out, errors) unless errors.empty?

    ci, security = selections.map(&:run)
    out.puts "Ready: CI run #{ci['id']} passed every required job for #{sha}, with valid evidence: #{ci['html_url']}"
    out.puts "Security run #{security['id']} passed too: #{security['html_url']}"
    0
  rescue ReleaseMatrix::Error => e
    fail_with(out, [ e.message ])
  rescue OptionParser::ParseError, ApiError, KeyError, JSON::ParserError => e
    out.puts "::error::#{e.message}"
    2
  end

  def check_runs(client, ci, security, sha, options, planner)
    jobs = CiEvidence.latest_jobs(client.list("actions/runs/#{ci['id']}/jobs?filter=all", "jobs"), ci)
    # When the job that picked the starting points did so, or this run started.
    picked = jobs.dig("#{CiEvidence::VERIFICATION} / versions", "started_at") || ci["created_at"]
    plan = planner.call(sha: sha, version: options[:version], before: picked && Time.iso8601(picked))
    entries = CiEvidence.expected(plan)
    artifacts, problems = CiEvidence.select_artifacts(client.list("actions/runs/#{ci['id']}/artifacts", "artifacts"), entries, jobs)
    evidence = artifacts.each_slice(DOWNLOADS).flat_map do |some|
      some.map { |name, artifact| Thread.new { Thread.current.report_on_exception = false; [ name, client.evidence(artifact) ] } }.map(&:value)
    end.to_h
    security_jobs = CiEvidence.latest_jobs(client.list("actions/runs/#{security['id']}/jobs?filter=all", "jobs"), security)

    [ CiEvidence.check_jobs(entries.map(&:name), jobs, run: ci, sha: sha, matrices: plan.matrices.keys),
      CiEvidence::Result.new(problems, []),
      CiEvidence.check_evidence(evidence, entries: entries, latest: jobs, run: ci, plan: plan, version: options[:version], repo: options[:repo]),
      CiEvidence.check_jobs(plan.security_jobs, security_jobs, run: security, sha: sha, label: "Security") ]
  end

  def plan(sha:, version:, before:)
    ReleaseMatrix.resolve(File.expand_path("../..", __dir__), sha: sha, target: version.split(".").first(3).join("."), before: before)
  end

  def parse(argv, env)
    options = { repo: env["GH_REPO"], wait: 0, interval: 60 }
    OptionParser.new do |o|
      o.on("--repo OWNER/NAME") { |v| options[:repo] = v }
      o.on("--tag TAG") { |v| options[:tag] = v }
      o.on("--sha SHA") { |v| options[:sha] = v }
      o.on("--version VERSION") { |v| options[:version] = v }
      o.on("--expect-sha SHA") { |v| options[:expect_sha] = v }
      o.on("--wait SECONDS", Integer) { |v| options[:wait] = v }
      o.on("--interval SECONDS", Integer) { |v| options[:interval] = v }
    end.parse!(argv)

    raise OptionParser::MissingArgument, "--repo (or GH_REPO)" if options[:repo].to_s.empty?
    raise OptionParser::InvalidArgument, "give either --tag or --sha" unless options[:tag].nil? ^ options[:sha].nil?
    if options[:tag]
      version = options[:tag][TAG, 1] or raise OptionParser::InvalidArgument, "--tag #{options[:tag]} is not vX.Y.Z.N"
      raise OptionParser::InvalidArgument, "--version #{options[:version]} doesn't match the tag" if options[:version] && options[:version] != version

      options[:version] = version
    end
    raise OptionParser::InvalidArgument, "--sha must be a full 40-character commit SHA" if options[:sha] && !options[:sha].match?(/\A\h{40}\z/)
    raise OptionParser::InvalidArgument, "--version must be X.Y.Z.N" unless options[:version].to_s.match?(VERSION)

    options
  end

  # The commit an annotated tag points to (following nested tags).
  def resolve_tag(client, tag)
    object = client.get("git/ref/tags/#{tag}").fetch("object")
    5.times do
      return object.fetch("sha") if object.fetch("type") == "commit"
      raise ApiError, "#{tag} points to a #{object['type']}, not a commit" unless object["type"] == "tag"

      object = client.get("git/tags/#{object.fetch('sha')}").fetch("object")
    end
    raise ApiError, "#{tag} is nested too deeply"
  end

  # The CI and the Security run. Stops waiting as soon as one of them failed.
  def wait_for_runs(client, sha, branch, options, out, sleeper, clock)
    deadline = clock.call + options[:wait]
    loop do
      runs = client.get("actions/runs?head_sha=#{sha}&per_page=100").fetch("workflow_runs")
      selections = { "CI" => CiEvidence::WORKFLOW_PATH, "Security" => CiEvidence::SECURITY_PATH }.map do |label, workflow|
        CiEvidence.select_run(runs, sha: sha, branch: branch, repo: options[:repo], workflow: workflow, label: label)
      end
      pending = selections.select(&:pending?)
      failed = selections.any? { |selection| selection.state == :failed }
      return selections if pending.empty? || failed || clock.call + options[:interval] > deadline

      out.puts "#{pending.first.errors.first} Waiting #{options[:interval]}s."
      sleeper.call(options[:interval])
    end
  end

  def fail_with(out, errors)
    errors.each { |e| out.puts "::error::#{e}" }
    out.puts "Not ready for release. See docs/internal/mastodon-upgrade/release.md."
    1
  end
end

exit CheckCiEvidence.run(ARGV.dup) if $PROGRAM_NAME == __FILE__
