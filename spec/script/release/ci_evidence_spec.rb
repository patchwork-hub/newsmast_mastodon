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
    def initialize(responses, evidence)
      @responses = responses
      @evidence = evidence
    end

    def get(path)
      value = @responses.fetch(path.sub(/\?.*/, "")) { raise CheckCiEvidence::ApiError, "404 #{path}" }
      value.respond_to?(:call) ? value.call : value
    end

    def list(path, key) = get(path).fetch(key)
    def evidence(artifact) = @evidence.fetch(artifact.fetch("id"))
  end

  let(:plan) do
    ReleaseMatrix::Plan.new(
      matrices: { "lint" => %w[3.3 3.4 4.0], "test" => %w[3.3 3.4 4.0], "upgrade-verification / search" => %w[elasticsearch opensearch],
                  "upgrade-verification / host-core-part" => %w[specs-1 specs-2 browser gem-browser],
                  "upgrade-verification / database-upgrade" => %w[v4.7.6.0 v4.7.7.0] },
      starting_points: { "v4.7.6.0" => start("4.7.6.0", "previous_release"), "v4.7.7.0" => start("4.7.7.0", "same_mastodon") },
      security_jobs: %w[dependency-review bundler-audit lint-workflows codeql]
    )
  end

  def start(version, role) = { "gem_version" => version, "commit" => version.delete(".").ljust(40, "0"), "revision" => version.delete(".").ljust(40, "f"), "roles" => [ role ] }

  def workflow_run(id: 10, number: 5, attempt: 1, status: "completed", conclusion: "success", **overrides)
    {
      "id" => id, "name" => "CI", "path" => ".github/workflows/ci.yml", "event" => "push",
      "head_branch" => branch, "head_sha" => sha, "run_number" => number, "run_attempt" => attempt,
      "status" => status, "conclusion" => conclusion, "html_url" => "https://github.com/#{repo}/actions/runs/#{id}",
      "repository" => { "full_name" => repo }, "head_repository" => { "full_name" => repo }
    }.merge(overrides.transform_keys(&:to_s))
  end
  alias_method :ci_run, :workflow_run

  def security_run(**options) = workflow_run(id: 20, name: "Security", path: ".github/workflows/security.yml", **options)

  def job(name, attempt: 1, at: "2026-12-23T09:00:00Z", conclusion: "success")
    { "name" => name, "conclusion" => conclusion, "run_attempt" => attempt, "head_sha" => sha, "started_at" => at, "completed_at" => at.sub(":00Z", ":50Z") }
  end

  def job_names = CiEvidence::REQUIRED_JOBS.flat_map { |name| plan.matrices.key?(name) ? plan.matrices[name].map { |value| "#{name} (#{value})" } : [ name ] }

  def jobs(**conclusions) = job_names.map { |name| job(name, conclusion: conclusions.fetch(name.to_sym, "success")) }

  def provenance(artifact, job, **changes)
    { "format" => 1, "artifact" => artifact, "repository" => repo, "workflow" => ".github/workflows/ci.yml", "event" => "push",
      "ref" => "refs/heads/#{branch}", "commit" => sha, "run_id" => 10, "run_attempt" => 1, "job" => job[%r{([a-z-]+)(?: \(.*\))?\z}, 1],
      "gem_commit" => sha, "gem_version" => version, "ruby_version" => job[/\Atest \((.+)\)/, 1]&.then { |ruby| "#{ruby}.9" } || "4.0.10",
      "mastodon_commit" => job.match?(/\Atest|host-core\z/) ? nil : "e" * 40 }.merge(changes.transform_keys(&:to_s))
  end

  def suite(name, **changes)
    host = name == "host"
    { "suite" => name, "verdict" => "passed", "errors" => [],
      "identity" => { "mode" => name, "gem_version" => version, "gem_commit" => sha, "mastodon_version" => host ? "4.7.7" : nil,
                      "mastodon_commit" => host ? "e" * 40 : nil, "ruby_version" => "4.0.10", "rails_version" => "8.1.4.1",
                      "schema_version" => 1, "engine_loaded" => true, "strict_host_boot" => host, "host_environment_loaded" => host }.merge(changes.delete(:identity) || {}) }.merge(changes.transform_keys(&:to_s))
  end

  def checked(**changes) = { "verdict" => "passed", "identity" => { "gem_version" => version, "mastodon_version" => "4.7.7" } }.merge(changes.transform_keys(&:to_s))

  def upgraded(tag)
    point = plan.starting_points[tag]
    { "verdict" => "passed", "starting_point" => point["roles"], "deployments" => [],
      "versions" => { "before" => { "gem_version" => point["gem_version"], "gem_revision" => point["revision"], "gem_commit" => point["commit"] },
                      "after" => { "mastodon_version" => "4.7.7", "gem_version" => version, "gem_commit" => sha } } }
  end

  # { artifact => { "summary" =>, "provenance" => } }, all as they should be.
  def evidence
    @evidence ||= {
      [ "spec-evidence-host", "host-integration" ] => suite("host"),
      **%w[3.3 3.4 4.0].to_h { |ruby| [ [ "spec-evidence-standalone-ruby-#{ruby}", "test (#{ruby})" ], suite("standalone", identity: { "ruby_version" => "#{ruby}.9" }) ] },
      [ "spec-evidence-postgres-subset", "test-postgres-subset" ] => nil,
      **%w[v4.7.6.0 v4.7.7.0].to_h { |tag| [ [ "verification-database-upgrade-#{tag}", "upgrade-verification / database-upgrade (#{tag})" ], upgraded(tag) ] },
      [ "verification-frontend", "upgrade-verification / frontend" ] => { "verdict" => "passed" },
      **%w[elasticsearch opensearch].to_h { |name| [ [ "verification-search-#{name}", "upgrade-verification / search (#{name})" ], { "verdict" => "passed", "service" => { "distribution" => name } } ] },
      [ "verification-regressions", "upgrade-verification / regressions" ] => checked,
      [ "verification-host-core", "upgrade-verification / host-core" ] => checked,
      **%w[specs-1 specs-2 browser gem-browser].to_h { |part| [ [ "verification-host-core-part-#{part}", "upgrade-verification / host-core-part (#{part})" ], checked ] },
      [ "staging-smoke-rehearsal", "staging-smoke / rehearse" ] => nil
    }.to_h { |(artifact, job), summary| [ artifact, { "summary" => summary, "provenance" => provenance(artifact, job) } ] }
  end

  def artifacts(at: "2026-12-23T09:00:40Z") = evidence.keys.map { |name| { "id" => name, "name" => name, "expired" => false, "created_at" => at } }

  def client(runs: [ ci_run, security_run ], run_jobs: jobs, uploaded: artifacts, security_jobs: plan.security_jobs.map { |name| job(name) })
    FakeClient.new(
      {
        "git/ref/tags/v#{version}" => { "object" => { "type" => "tag", "sha" => tag_object_sha } },
        "git/tags/#{tag_object_sha}" => { "object" => { "type" => "commit", "sha" => sha } },
        "actions/runs" => runs.respond_to?(:call) ? -> { { "workflow_runs" => runs.call } } : { "workflow_runs" => runs },
        "actions/runs/10/jobs" => { "jobs" => run_jobs },
        "actions/runs/10/artifacts" => { "artifacts" => uploaded },
        "actions/runs/11/jobs" => { "jobs" => run_jobs },
        "actions/runs/20/jobs" => { "jobs" => security_jobs }
      },
      evidence
    )
  end

  def check(client, *args, sleeper: ->(_) { raise "unexpected wait" }, clock: -> { 0 })
    out = StringIO.new
    argv = [ "--repo", repo, "--tag", "v#{version}", "--expect-sha", sha, *args ]
    status = described_class.run(argv, env: { "GITHUB_RUN_ID" => "999" }, out: out, client: client, sleeper: sleeper, clock: clock, planner: ->(**) { plan })
    [ status, out.string ]
  end

  # The errors only, so that a test sees everything that blocks.
  def errors(...) = check(...).last.lines.grep(/\A::error::/).map { |line| line.delete_prefix("::error::").chomp }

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
      status, output = check(client(runs: [ ci_run(head_sha: "c" * 40), security_run ]))
      expect(status).to eq(1)
      expect(output).to include("No .github/workflows/ci.yml push run on #{branch} for #{sha}")
    end

    it "blocks when the latest attempt was a cancelled rerun" do
      status, output = check(client(runs: [ ci_run(attempt: 2, conclusion: "cancelled"), security_run ]))
      expect(status).to eq(1)
      expect(output).to include("CI run 10 (attempt 2) for #{sha[0, 12]} concluded \"cancelled\"")
    end

    it "blocks a matching commit from another workflow named CI" do
      status, output = check(client(runs: [ ci_run(path: ".github/workflows/ci-copy.yml"), security_run ]))
      expect(status).to eq(1)
      expect(output).to include("Ignored run 10 (CI, push): workflow \".github/workflows/ci-copy.yml\" is not .github/workflows/ci.yml")
    end

    it "blocks a pull request run and a manual run against another host" do
      runs = [ ci_run(id: 10, event: "pull_request", head_branch: "feature"), ci_run(id: 11, event: "workflow_dispatch"), security_run ]
      status, output = check(client(runs: runs))
      expect(status).to eq(1)
      expect(output).to include("event \"pull_request\" is not push", "event \"workflow_dispatch\" is not push", "No .github/workflows/ci.yml push run")
    end

    it "blocks a run from another branch or a fork" do
      runs = [ ci_run(id: 10, head_branch: "mastodon-4.7.6"), ci_run(id: 11, head_repository: { "full_name" => "someone/fork" }), security_run ]
      status, output = check(client(runs: runs))
      expect(status).to eq(1)
      expect(output).to include("branch \"mastodon-4.7.6\" is not #{branch}", "its code came from \"someone/fork\"")
    end

    it "uses the newest run, so a passing run superseded by a failing one blocks" do
      runs = [ ci_run(id: 10, number: 5), ci_run(id: 11, number: 6, conclusion: "failure"), security_run ]
      status, output = check(client(runs: runs))
      expect(status).to eq(1)
      expect(output).to include("Run 10 is superseded by run 11", "CI run 11 (attempt 1) for #{sha[0, 12]} concluded \"failure\"")
    end

    it "accepts a newer passing run after an older failure" do
      runs = [ ci_run(id: 11, number: 5, conclusion: "failure"), ci_run(id: 10, number: 6), security_run ]
      expect(check(client(runs: runs)).first).to eq(0)
    end
  end

  describe "waiting for CI" do
    it "waits for both runs and passes once they succeed" do
      responses = [ [ ci_run(status: "in_progress", conclusion: nil), security_run ], [ ci_run, security_run(status: "in_progress", conclusion: nil) ], [ ci_run, security_run ] ]
      time = 0
      waits = []
      status, output = check(client(runs: -> { responses.shift }), "--wait", "600", "--interval", "60",
                             sleeper: ->(s) { waits << s; time += s }, clock: -> { time })
      expect(status).to eq(0), output
      expect(waits).to eq([ 60, 60 ])
    end

    it "gives a retry command when CI is still running after the wait" do
      time = 0
      status, output = check(client(runs: [ ci_run(status: "queued", conclusion: nil), security_run ]), "--wait", "120", "--interval", "60",
                             sleeper: ->(s) { time += s }, clock: -> { time })
      expect(status).to eq(1)
      expect(output).to include("is still queued", "gh run rerun 999 --failed")
    end
  end

  describe "the planned jobs" do
    it "blocks when a job failed, was skipped or is missing" do
      expect(errors(client(run_jobs: jobs("host-integration": "failure", "staging-smoke / rehearse": "skipped").reject { |job| job["name"] == "override-drift" })))
        .to include("CI job `host-integration` concluded \"failure\".", "CI job `staging-smoke / rehearse` concluded \"skipped\".", "Required CI job `override-drift` is not in the run.")
    end

    # The rest of the matrix ran and passed, so only the plan can tell.
    [ "upgrade-verification / search (opensearch)", "upgrade-verification / host-core-part (specs-2)", "upgrade-verification / host-core-part (gem-browser)",
      "upgrade-verification / database-upgrade (v4.7.7.0)", "test (3.3)", "lint (4.0)" ].each do |name|
      it "blocks when #{name} never ran" do
        expect(errors(client(run_jobs: jobs.reject { |job| job["name"] == name }))).to include("Required CI job `#{name}` is not in the run.")
      end
    end

    it "blocks a matrix job that the policy doesn't know" do
      expect(errors(client(run_jobs: jobs + [ job("test (4.1)") ]))).to eq([ "CI job `test (4.1)` is not in the plan. Add it to config/release_matrix.yml." ])
    end

    it "says why a database start is not in the plan" do
      extra = job("upgrade-verification / database-upgrade (v4.7.5.0)")
      expect(errors(client(run_jobs: jobs + [ extra ]))).to contain_exactly(/\(v4.7.5.0\)` is not in the plan.*starting_points.rb no longer picks that release.*Re-run all jobs/)
    end

    it "blocks a job of another commit" do
      run_jobs = jobs.each { |job| job["head_sha"] = "c" * 40 if job["name"] == "lint (3.3)" }
      expect(errors(client(run_jobs: run_jobs))).to eq([ "CI job `lint (3.3)` ran for #{'c' * 40}, not for #{sha}." ])
    end

    it "requires evidence from exactly the jobs of the workflows that upload some" do
      uploads = { "ci" => nil, "upgrade-verification" => "upgrade-verification", "staging-smoke" => "staging-smoke" }.flat_map do |file, prefix|
        workflow = YAML.safe_load_file(File.expand_path("../../../.github/workflows/#{file}.yml", __dir__), aliases: true)
        workflow["jobs"].flat_map do |name, job|
          Array(job["steps"]).map { |step| step.dig("with", "name") if step["uses"].to_s.start_with?("actions/upload-artifact@") }.grep(/\A(spec-evidence|verification|staging-smoke)-/)
                             .map { |artifact| [ [ prefix, name ].compact.join(" / "), artifact.sub(/\$\{\{.*\}\}/, "") ] }
        end
      end

      expect(CiEvidence.expected(plan).select(&:artifact).map { |entry| [ entry.base, entry.artifact.delete_suffix(entry.value.to_s) ] }.uniq).to match_array(uploads)
    end
  end

  describe "the Security workflow" do
    it "has to pass for the same commit, as a push" do
      expect(errors(client(runs: [ ci_run ]))).to contain_exactly(/No .github\/workflows\/security.yml push run on #{branch} for #{sha}/)
      expect(errors(client(runs: [ ci_run, security_run(event: "pull_request") ]))).to contain_exactly(/No .github\/workflows\/security.yml push run/)
      expect(errors(client(runs: [ ci_run, security_run(conclusion: "failure") ]))).to contain_exactly(/Security run 20 .* concluded "failure"/)
    end

    it "blocks when one of its jobs was skipped or is missing" do
      found = [ job("dependency-review", conclusion: "skipped"), job("bundler-audit"), job("lint-workflows") ]
      expect(errors(client(security_jobs: found))).to contain_exactly("Security job `dependency-review` concluded \"skipped\".", "Required Security job `codeql` is not in the run.")
    end
  end

  describe "evidence" do
    it "blocks when an artifact is missing or expired" do
      uploaded = artifacts.reject { |artifact| artifact["name"] == "verification-search-opensearch" }
      uploaded.find { |artifact| artifact["name"] == "spec-evidence-host" }["expired"] = true
      expect(errors(client(uploaded: uploaded))).to contain_exactly(/`verification-search-opensearch` is missing or expired/, /`spec-evidence-host` is missing or expired/)
    end

    it "blocks when any field that says where it comes from is missing" do
      fields = provenance("verification-frontend", "upgrade-verification / frontend").keys
      expect(fields).to match_array(EvidenceProvenance::FIELDS)
      fields.each do |field|
        kept = evidence["verification-frontend"]["provenance"].delete(field)
        expect(errors(client)).to contain_exactly(/`verification-frontend` has no #{field} in its provenance/)
        evidence["verification-frontend"]["provenance"][field] = kept
      end
      evidence["verification-frontend"]["provenance"] = nil
      expect(errors(client)).to contain_exactly(/`verification-frontend` has no readable provenance.json/)
    end

    {
      "another commit" => { "commit" => "c" * 40 }, "another tested commit" => { "gem_commit" => "c" * 40 }, "a pull request" => { "event" => "pull_request" },
      "another branch" => { "ref" => "refs/heads/mastodon-4.7.6" }, "another run" => { "run_id" => 9 }, "another workflow" => { "workflow" => ".github/workflows/other.yml" },
      "another job" => { "job" => "search" }, "another gem version" => { "gem_version" => "4.7.7.0" }, "a fork" => { "repository" => "someone/fork" },
      "another artifact" => { "artifact" => "verification-regressions" }, "another format" => { "format" => 2 }
    }.each do |name, change|
      it "blocks evidence of #{name}" do
        evidence["verification-frontend"]["provenance"].merge!(change)
        expect(errors(client)).to contain_exactly(/`verification-frontend` has #{change.keys.first} #{Regexp.escape(change.values.first.inspect)}, not /)
      end
    end

    it "blocks when two jobs tested different Mastodon commits" do
      evidence["verification-search-opensearch"]["provenance"]["mastodon_commit"] = "f" * 40
      expect(errors(client)).to contain_exactly(/different Mastodon commits.*verification-search-opensearch/)
    end

    it "blocks results that were not accepted, or that can't be read" do
      evidence["spec-evidence-host"]["summary"].merge!("verdict" => "failed", "errors" => [ "No examples ran." ])
      evidence["verification-frontend"]["summary"]["verdict"] = "blocked"
      evidence["verification-host-core"]["summary"] = nil
      expect(errors(client)).to contain_exactly(/`spec-evidence-host` was not accepted: No examples ran/, /`verification-frontend` says "blocked"/, /`verification-host-core` has no readable summary.json/)
    end

    it "blocks results of other versions, or that don't say" do
      evidence["spec-evidence-host"]["summary"]["identity"]["mastodon_version"] = "4.7.6"
      evidence["spec-evidence-standalone-ruby-3.4"]["summary"]["identity"]["gem_version"] = "4.7.7.0"
      evidence["verification-regressions"]["summary"].delete("identity")
      expect(errors(client)).to contain_exactly(/tested Mastodon "4.7.6", not 4.7.7/, /tested gem "4.7.7.0", not 4.7.7.1/, /regressions` tested gem version nil/, /regressions` tested mastodon version nil/)
    end

    it "blocks results from another environment than the job's" do
      evidence["spec-evidence-standalone-ruby-3.4"]["summary"]["identity"]["ruby_version"] = "3.40.1"
      evidence["verification-search-opensearch"]["summary"]["service"]["distribution"] = "elasticsearch"
      evidence["spec-evidence-host"]["summary"]["identity"]["gem_commit"] = "c" * 40
      expect(errors(client)).to contain_exactly(/has ruby_version "3.40.1" in its results, not "3.4.9"/, /ran with "elasticsearch", not opensearch/, /`spec-evidence-host` has gem_commit "c{40}" in its results/)
      evidence["spec-evidence-standalone-ruby-3.4"]["provenance"]["ruby_version"] = "3.40.1"
      expect(errors(client)).to include(/`spec-evidence-standalone-ruby-3.4` ran on Ruby "3.40.1", not 3.4/)
    end

    it "blocks a spec summary without any one field of its identity, or with another value" do
      identity = evidence["spec-evidence-host"]["summary"]["identity"]
      identity.keys.each do |field|
        kept = identity.delete(field)
        expect(errors(client)).not_to be_empty, "without #{field}"
        identity[field] = field == "rails_version" ? "" : "other"
        expect(errors(client)).not_to be_empty, "with another #{field}"
        identity[field] = kept
      end
      expect(errors(client)).to be_empty
    end

    it "reports provenance that is not an object, next to other problems" do
      evidence["verification-frontend"]["provenance"] = []
      evidence["verification-host-core"]["provenance"] = nil
      expect(errors(client)).to contain_exactly(/`verification-frontend` has no readable provenance.json/, /`verification-host-core` has no readable provenance.json/)
    end

    it "blocks a database upgrade that started or ended somewhere else" do
      summary = evidence["verification-database-upgrade-v4.7.7.0"]["summary"]
      summary["versions"]["before"]["gem_commit"] = "c" * 40
      summary["versions"]["after"].delete("gem_commit")
      summary["starting_point"] = %w[deployed:production]
      expect(errors(client)).to contain_exactly(/started from gem_commit "c{40}"/, /ended at gem_commit nil/, /says it started from \["deployed:production"\]/)
    end
  end

  # GitHub lists a job that didn't run again under the new attempt too, with the
  # times of the attempt that ran it.
  describe "a partial rerun" do
    let(:again) { "2026-12-23T10:00:00Z" }
    let(:rerun) { "upgrade-verification / search (opensearch)" }

    def rerun_jobs
      first = jobs("upgrade-verification / search (opensearch)": "failure")
      first + first.map { |job| job["name"] == rerun ? job(rerun, attempt: 2, at: again) : job.merge("run_attempt" => 2) }
    end

    def rerun_client(uploaded: artifacts + [ artifacts(at: "2026-12-23T10:00:40Z").find { |artifact| artifact["name"] == "verification-search-opensearch" } ])
      client(runs: [ ci_run(attempt: 2), security_run ], run_jobs: rerun_jobs, uploaded: uploaded)
    end

    it "accepts the jobs that passed before, by the attempt that ran them" do
      evidence["verification-search-opensearch"]["provenance"]["run_attempt"] = 2
      status, output = check(rerun_client)
      expect(status).to eq(0), output
      expect(output).to include("::notice::#{job_names.size - 1} jobs of CI run 10 passed in an earlier attempt and were kept")
    end

    it "blocks the evidence of the attempt that failed" do
      expect(errors(rerun_client(uploaded: artifacts))).to contain_exactly(/`verification-search-opensearch` is older than the job that should have uploaded it/)
      expect(errors(rerun_client)).to contain_exactly(/`verification-search-opensearch` has run_attempt 1, not 2/)
    end

    it "blocks two artifacts of one attempt" do
      twice = artifacts(at: "2026-12-23T10:00:40Z").select { |artifact| artifact["name"] == "verification-search-opensearch" }
      evidence["verification-search-opensearch"]["provenance"]["run_attempt"] = 2
      expect(errors(rerun_client(uploaded: artifacts + twice + twice))).to contain_exactly(/2 artifacts named `verification-search-opensearch`/)
    end

    it "blocks an incomplete list of jobs" do
      expect(errors(client(runs: [ ci_run(attempt: 2), security_run ]))).to include(/GitHub lists no jobs of attempt 2/)
    end
  end

  describe "the tag and invocation" do
    it "blocks when the commit has no usable plan" do
      out = StringIO.new
      planner = ->(**) { raise ReleaseMatrix::Error, "no policy" }
      expect(described_class.run([ "--repo", repo, "--sha", sha, "--version", version ], out: out, client: client, planner: planner)).to eq(1)
      expect(out.string).to include("::error::no policy")
    end

    it "blocks when the tag points somewhere other than the commit being released" do
      out = StringIO.new
      status = described_class.run([ "--repo", repo, "--tag", "v#{version}", "--expect-sha", "d" * 40 ], out: out, client: client, planner: ->(**) { plan })
      expect(status).to eq(1)
      expect(out.string).to include("v#{version} points to #{sha}, but this workflow is running for #{'d' * 40}")
    end

    it "checks a commit before it is tagged" do
      out = StringIO.new
      status = described_class.run([ "--repo", repo, "--sha", sha, "--version", version ], out: out, client: client, planner: ->(**) { plan })
      expect(status).to eq(0), out.string
    end

    it "rejects invalid invocations" do
      [ [ "--tag", "v4.7.7" ], [ "--sha", "abc", "--version", version ], [ "--sha", sha ], [ "--tag", "v#{version}", "--sha", sha ], [] ]
        .each do |args|
        out = StringIO.new
        expect(described_class.run([ "--repo", repo, *args ], out: out, client: client, planner: ->(**) { plan })).to eq(2), args.inspect
      end
    end

    it "reports an API error as invalid" do
      out = StringIO.new
      status = described_class.run([ "--repo", repo, "--tag", "v4.7.7.9" ], out: out, client: client, planner: ->(**) { plan })
      expect(status).to eq(2)
      expect(out.string).to include("404 git/ref/tags/v4.7.7.9")
    end
  end
end
