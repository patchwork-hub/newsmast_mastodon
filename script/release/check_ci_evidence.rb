# frozen_string_literal: true

# Checks that a release commit passed CI: the newest push run of
# .github/workflows/ci.yml on its mastodon-X.Y.Z branch, for exactly that
# commit, succeeded in every required job, and its spec evidence is valid.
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
require "tmpdir"
require_relative "ci_evidence"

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

    # { artifact name => parsed summary.json or nil } for spec-evidence-*
    # and verification-*.
    def evidence_summaries(run_id)
      Dir.mktmpdir do |dir|
        _out, err, status = Open3.capture3("gh", "run", "download", run_id.to_s, "--repo", @repo,
                                           "--pattern", "spec-evidence-*", "--pattern", "verification-*", "--dir", dir)
        return {} if !status.success? && err.include?("no valid artifacts")
        raise ApiError, "gh run download #{run_id} failed: #{err.strip}" unless status.success?

        Dir.children(dir).to_h do |name|
          path = File.join(dir, name, "summary.json")
          summary = begin
            JSON.parse(File.read(path)) if File.file?(path)
          rescue JSON::ParserError
            nil
          end
          [ name, summary ]
        end
      end
    end
  end

  module_function

  def run(argv, env: ENV, out: $stdout, client: nil, sleeper: ->(seconds) { sleep(seconds) }, clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
    options = parse(argv, env)
    client ||= GhClient.new(options[:repo])

    sha = options[:sha] || resolve_tag(client, options[:tag])
    if options[:expect_sha] && options[:expect_sha] != sha
      return fail_with(out, [ "#{options[:tag]} points to #{sha}, but this workflow is running for #{options[:expect_sha]}. Was the tag moved?" ])
    end

    branch = "mastodon-#{options[:version].split('.').first(3).join('.')}"
    out.puts "Checking CI for #{sha} on #{branch} (#{options[:version]})."

    selection = wait_for_run(client, sha, branch, options, out, sleeper, clock)
    selection.notices.each { |n| out.puts "::notice::#{n}" }
    unless selection.ok?
      errors = selection.errors.dup
      if selection.pending?
        errors << "CI hasn't finished. Re-run this job once it has: gh run rerun #{env.fetch('GITHUB_RUN_ID', '<this run>')} --failed"
      end
      return fail_with(out, errors)
    end

    run_id = selection.run["id"]
    jobs = client.get("actions/runs/#{run_id}/jobs?filter=latest&per_page=100").fetch("jobs")
    errors = CiEvidence.check_jobs(jobs).errors
    errors += CiEvidence.check_evidence(client.evidence_summaries(run_id), jobs: jobs, version: options[:version]).errors
    return fail_with(out, errors) unless errors.empty?

    out.puts "Ready: CI run #{run_id} passed every required job for #{sha}, with valid spec evidence: #{selection.run['html_url']}"
    0
  rescue OptionParser::ParseError, ApiError, KeyError, JSON::ParserError => e
    out.puts "::error::#{e.message}"
    2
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

  def wait_for_run(client, sha, branch, options, out, sleeper, clock)
    deadline = clock.call + options[:wait]
    loop do
      runs = client.get("actions/runs?head_sha=#{sha}&per_page=100").fetch("workflow_runs")
      selection = CiEvidence.select_run(runs, sha: sha, branch: branch, repo: options[:repo])
      return selection unless selection.pending? && clock.call + options[:interval] <= deadline

      out.puts "#{selection.errors.first} Waiting #{options[:interval]}s."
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
