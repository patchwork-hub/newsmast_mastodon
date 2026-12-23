# frozen_string_literal: true

require "stringio"
require "yaml"
require_relative "../../../script/release/ci_evidence"
require_relative "../../../script/release/check_ci_evidence"

RSpec.describe CheckCiEvidence do
  let(:repo) { "patchwork-hub/newsmast_mastodon" }
  let(:sha) { "a" * 40 }
  let(:tag_object_sha) { "b" * 40 }
  let(:branch) { "mastodon-4.7.7" }
  let(:version) { "4.7.7.1" }

  # Stands in for GitHub: serves the API paths the script reads.
  class FakeClient
    attr_reader :requests

    def initialize(responses, summaries)
      @responses = responses
      @summaries = summaries
      @requests = []
    end

    def get(path)
      @requests << path
      value = @responses.fetch(path.sub(/\?.*/, "")) { raise CheckCiEvidence::ApiError, "404 #{path}" }
      value.respond_to?(:call) ? value.call : value
    end

    def evidence_summaries(_run_id) = @summaries
  end

  def ci_run(id: 10, number: 5, attempt: 1, status: "completed", conclusion: "success", **overrides)
    {
      "id" => id, "name" => "CI", "path" => ".github/workflows/ci.yml", "event" => "push",
      "head_branch" => branch, "head_sha" => sha, "run_number" => number, "run_attempt" => attempt,
      "status" => status, "conclusion" => conclusion, "html_url" => "https://github.com/#{repo}/actions/runs/#{id}",
      "repository" => { "full_name" => repo }, "head_repository" => { "full_name" => repo }
    }.merge(overrides.transform_keys(&:to_s))
  end

  def jobs(**conclusions)
    matrices = { "test" => %w[3.3 3.4 4.0], "upgrade-verification / search" => %w[elasticsearch opensearch],
                 "upgrade-verification / database-upgrade" => %w[v4.7.6.0], "upgrade-verification / host-core-part" => %w[specs-1 specs-2 browser gem-browser] }
    names = CiEvidence::REQUIRED_JOBS.flat_map { |job| matrices.key?(job) ? matrices[job].map { |value| "#{job} (#{value})" } : [ job ] }
    names.map { |name| { "name" => name, "conclusion" => conclusions.fetch(name.to_sym, "success") } }
  end

  def summary(suite, verdict: "passed", gem_version: version, mastodon_version: "4.7.7")
    { "suite" => suite, "verdict" => verdict, "errors" => verdict == "passed" ? [] : [ "No examples ran." ],
      "identity" => { "mode" => suite, "gem_version" => gem_version, "mastodon_version" => suite == "host" ? mastodon_version : nil } }
  end

  def verification(verdict: "passed", mastodon_version: "4.7.7")
    { "verdict" => verdict, "identity" => { "gem_version" => version, "mastodon_version" => mastodon_version } }
  end

  def summaries(**overrides)
    {
      "spec-evidence-host" => summary("host"),
      "spec-evidence-standalone-ruby-3.3" => summary("standalone"),
      "spec-evidence-standalone-ruby-3.4" => summary("standalone"),
      "spec-evidence-standalone-ruby-4.0" => summary("standalone"),
      "verification-database-upgrade-v4.7.6.0" => { "verdict" => "passed" },
      "verification-frontend" => { "verdict" => "passed" },
      "verification-search-elasticsearch" => { "verdict" => "passed" },
      "verification-search-opensearch" => { "verdict" => "passed" },
      "verification-regressions" => verification,
      "verification-host-core" => verification,
      "verification-host-core-part-specs-1" => verification,
      "verification-host-core-part-specs-2" => verification,
      "verification-host-core-part-browser" => verification,
      "verification-host-core-part-gem-browser" => verification
    }.merge(overrides.transform_keys(&:to_s)).compact
  end

  def client(runs: [ ci_run ], run_jobs: jobs, evidence: summaries)
    FakeClient.new(
      {
        "git/ref/tags/v#{version}" => { "object" => { "type" => "tag", "sha" => tag_object_sha } },
        "git/tags/#{tag_object_sha}" => { "object" => { "type" => "commit", "sha" => sha } },
        "actions/runs" => runs.respond_to?(:call) ? -> { { "workflow_runs" => runs.call } } : { "workflow_runs" => runs },
        "actions/runs/10/jobs" => { "jobs" => run_jobs },
        "actions/runs/11/jobs" => { "jobs" => run_jobs }
      },
      evidence
    )
  end

  def check(client, *args, sleeper: ->(_) { raise "unexpected wait" }, clock: -> { 0 })
    out = StringIO.new
    argv = [ "--repo", repo, "--tag", "v#{version}", "--expect-sha", sha, *args ]
    status = described_class.run(argv, env: { "GITHUB_RUN_ID" => "999" }, out: out, client: client, sleeper: sleeper, clock: clock)
    [ status, out.string ]
  end

  it "passes a successful push run for the tagged commit with valid evidence" do
    status, output = check(client)
    expect(status).to eq(0), output
    expect(output).to include("Ready: CI run 10 passed every required job for #{sha}")
  end

  it "requires every CI job except the ones skipped on push" do
    expect(CiEvidence::REQUIRED_JOBS).to include("ci-ok", "host-integration", "test", "changelog-policy")
    expect(CiEvidence::REQUIRED_JOBS).not_to include("release-flow")
  end

  describe "choosing the run" do
    it "blocks when only a previous commit is green" do
      status, output = check(client(runs: [ ci_run(head_sha: "c" * 40) ]))
      expect(status).to eq(1)
      expect(output).to include("No .github/workflows/ci.yml push run on #{branch} for #{sha}")
    end

    it "blocks when the latest attempt was a cancelled rerun" do
      status, output = check(client(runs: [ ci_run(attempt: 2, conclusion: "cancelled") ]))
      expect(status).to eq(1)
      expect(output).to include("CI run 10 (attempt 2) for #{sha[0, 12]} concluded \"cancelled\"")
    end

    it "blocks a matching commit from another workflow named CI" do
      status, output = check(client(runs: [ ci_run(path: ".github/workflows/ci-copy.yml") ]))
      expect(status).to eq(1)
      expect(output).to include("Ignored run 10 (CI, push): workflow \".github/workflows/ci-copy.yml\" is not .github/workflows/ci.yml")
    end

    it "blocks a pull request run and a manual run against another host" do
      runs = [ ci_run(id: 10, event: "pull_request", head_branch: "feature"), ci_run(id: 11, event: "workflow_dispatch") ]
      status, output = check(client(runs: runs))
      expect(status).to eq(1)
      expect(output).to include("event \"pull_request\" is not push", "event \"workflow_dispatch\" is not push", "No .github/workflows/ci.yml push run")
    end

    it "blocks a run from another branch or a fork" do
      runs = [ ci_run(id: 10, head_branch: "mastodon-4.7.6"), ci_run(id: 11, head_repository: { "full_name" => "someone/fork" }) ]
      status, output = check(client(runs: runs))
      expect(status).to eq(1)
      expect(output).to include("branch \"mastodon-4.7.6\" is not #{branch}", "its code came from \"someone/fork\"")
    end

    it "uses the newest run, so a passing run superseded by a failing one blocks" do
      runs = [ ci_run(id: 10, number: 5), ci_run(id: 11, number: 6, conclusion: "failure") ]
      status, output = check(client(runs: runs))
      expect(status).to eq(1)
      expect(output).to include("Run 10 is superseded by run 11", "CI run 11 (attempt 1) for #{sha[0, 12]} concluded \"failure\"")
    end

    it "accepts a newer passing run after an older failure" do
      runs = [ ci_run(id: 11, number: 5, conclusion: "failure"), ci_run(id: 10, number: 6) ]
      expect(check(client(runs: runs)).first).to eq(0)
    end
  end

  describe "waiting for CI" do
    it "waits for a run in progress and passes once it succeeds" do
      responses = [ [ ci_run(status: "in_progress", conclusion: nil) ], [ ci_run ] ]
      time = 0
      waits = []
      status, output = check(client(runs: -> { responses.shift }), "--wait", "600", "--interval", "60",
                             sleeper: ->(s) { waits << s; time += s }, clock: -> { time })
      expect(status).to eq(0), output
      expect(waits).to eq([ 60 ])
    end

    it "gives a retry command when CI is still running after the wait" do
      time = 0
      status, output = check(client(runs: [ ci_run(status: "queued", conclusion: nil) ]), "--wait", "120", "--interval", "60",
                             sleeper: ->(s) { time += s }, clock: -> { time })
      expect(status).to eq(1)
      expect(output).to include("is still queued", "gh run rerun 999 --failed")
    end
  end

  describe "jobs and evidence" do
    it "blocks when a required job failed or is missing" do
      run_jobs = jobs("host-integration": "failure").reject { |job| job["name"] == "override-drift" }
      status, output = check(client(run_jobs: run_jobs))
      expect(status).to eq(1)
      expect(output).to include("CI job `host-integration` concluded \"failure\"", "Required CI job `override-drift` is not in the run")
    end

    it "blocks when the host evidence is missing or was not accepted" do
      expect(check(client(evidence: summaries("spec-evidence-host" => nil))).last)
        .to include("Evidence artifact `spec-evidence-host` is missing or expired")
      expect(check(client(evidence: summaries("spec-evidence-host" => summary("host", verdict: "failed")))).last)
        .to include("Evidence `spec-evidence-host` was not accepted: No examples ran.")
    end

    it "blocks evidence for another Mastodon or gem version" do
      evidence = summaries("spec-evidence-host" => summary("host", mastodon_version: "4.7.6"),
                           "spec-evidence-standalone-ruby-3.4" => summary("standalone", gem_version: "4.7.7.0"))
      output = check(client(evidence: evidence)).last
      expect(output).to include("tested Mastodon \"4.7.6\", not 4.7.7", "tested gem \"4.7.7.0\", not 4.7.7.1")
    end

    it "requires standalone evidence for every Ruby the test job ran" do
      output = check(client(evidence: summaries("spec-evidence-standalone-ruby-4.0" => nil))).last
      expect(output).to include("Evidence artifact `spec-evidence-standalone-ruby-4.0` is missing")
    end
  end

  describe "the upgrade verification" do
    it "requires each of its jobs by name, so a skipped or missing one blocks" do
      without = jobs.reject { |job| job["name"].start_with?("upgrade-verification /") } + [ { "name" => "upgrade-verification", "conclusion" => "skipped" } ]
      output = check(client(run_jobs: without)).last
      %w[versions database-upgrade frontend search regressions host-core-part host-core].each do |job|
        expect(output).to include("Required CI job `upgrade-verification / #{job}` is not in the run")
      end
      expect(check(client(run_jobs: jobs("upgrade-verification / search (opensearch)": "failure"))).last)
        .to include("CI job `upgrade-verification / search (opensearch)` concluded \"failure\"")
    end

    it "requires a passed verdict from each job's evidence, for the released versions" do
      evidence = summaries("verification-search-opensearch" => nil, "verification-frontend" => { "verdict" => "blocked" },
                           "verification-regressions" => verification(mastodon_version: "4.7.6"), "verification-host-core" => "broken")
      status, output = check(client(evidence: evidence))
      expect(status).to eq(1)
      expect(output).to include("Evidence artifact `verification-search-opensearch` is missing", "`verification-frontend` says \"blocked\"",
                                "`verification-regressions` tested mastodon version \"4.7.6\", not 4.7.7", "`verification-host-core` has no readable summary.json")
    end

    it "lists exactly the jobs of the workflow, and the artifacts they upload" do
      workflow = YAML.safe_load_file(File.expand_path("../../../.github/workflows/upgrade-verification.yml", __dir__), aliases: true)
      names = workflow["jobs"].keys
      expect(CiEvidence::VERIFICATION_JOBS).to match_array(names.map { |name| "upgrade-verification / #{name}" })

      uploads = workflow["jobs"].transform_values { |job| job["steps"].map { |step| step.dig("with", "name") }.compact }
      expect(uploads.delete("versions")).to be_empty
      uploads.each { |name, artifacts| expect(artifacts).to contain_exactly(a_string_matching(/\Averification-#{name}(-\$\{\{.*\}\})?\z/)) }
    end
  end

  describe "the staging smoke rehearsal" do
    it "is required, so a skipped, missing or failed one blocks" do
      without = jobs.reject { |job| job["name"].start_with?("staging-smoke") }
      expect(check(client(run_jobs: without + [ { "name" => "staging-smoke", "conclusion" => "skipped" } ])).last)
        .to include("Required CI job `staging-smoke / rehearse` is not in the run")
      expect(check(client(run_jobs: jobs("staging-smoke / rehearse": "failure"))).last)
        .to include("CI job `staging-smoke / rehearse` concluded \"failure\"")
    end

    it "is the workflow's only job" do
      workflow = YAML.safe_load_file(File.expand_path("../../../.github/workflows/staging-smoke.yml", __dir__), aliases: true)
      expect(CiEvidence::STAGING_JOBS).to eq(workflow["jobs"].keys.map { |name| "staging-smoke / #{name}" })
    end
  end

  describe "the tag and invocation" do
    it "blocks when the tag points somewhere other than the commit being released" do
      out = StringIO.new
      status = described_class.run([ "--repo", repo, "--tag", "v#{version}", "--expect-sha", "d" * 40 ], out: out, client: client)
      expect(status).to eq(1)
      expect(out.string).to include("v#{version} points to #{sha}, but this workflow is running for #{'d' * 40}")
    end

    it "checks a commit before it is tagged" do
      out = StringIO.new
      status = described_class.run([ "--repo", repo, "--sha", sha, "--version", version ], out: out, client: client)
      expect(status).to eq(0), out.string
    end

    it "rejects invalid invocations" do
      [ [ "--tag", "v4.7.7" ], [ "--sha", "abc", "--version", version ], [ "--sha", sha ], [ "--tag", "v#{version}", "--sha", sha ], [] ]
        .each do |args|
        out = StringIO.new
        expect(described_class.run([ "--repo", repo, *args ], out: out, client: client)).to eq(2), args.inspect
      end
    end

    it "reports an API error as invalid" do
      out = StringIO.new
      status = described_class.run([ "--repo", repo, "--tag", "v4.7.7.9" ], out: out, client: client)
      expect(status).to eq(2)
      expect(out.string).to include("404 git/ref/tags/v4.7.7.9")
    end
  end
end
