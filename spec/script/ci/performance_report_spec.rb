# frozen_string_literal: true

require "json"
require "stringio"
require "tmpdir"
require_relative "../../../script/ci/performance_report"

RSpec.describe PerformanceReport do
  start = Time.utc(2026, 12, 23, 6)

  define_method(:at) { |seconds| (start + seconds).iso8601 }

  def job(name, from: 10, to: 20, ready: 0, conclusion: "success", attempt: 1, steps: [])
    { "name" => name, "conclusion" => conclusion, "run_attempt" => attempt, "created_at" => at(ready), "started_at" => at(from), "completed_at" => at(to), "steps" => steps }
  end

  def frontend(name, reused, build: "success")
    steps = [ { "name" => "Build the frontend for the tests", "conclusion" => build } ]
    steps << { "name" => "Reused the saved frontend build", "conclusion" => reused } if reused
    job(name, steps: steps)
  end

  def workflow_run(id: 1, event: "pull_request", branch: "fix/x", conclusion: "success", attempt: 1, started: 0)
    { "id" => id, "name" => "CI", "event" => event, "head_branch" => branch, "head_sha" => "sha#{id}", "conclusion" => conclusion, "run_attempt" => attempt,
      "html_url" => "u", "created_at" => at(0), "run_started_at" => at(started) }
  end

  def code_jobs
    [ job("verification-scope", to: 15), job("upgrade-verification / versions"), job("host-integration", from: 25, to: 200, ready: 15), job("ci-ok", from: 300, to: 310, ready: 295) ]
  end

  def check(name, to, from: 5, conclusion: "success") = { "name" => name, "conclusion" => conclusion, "started_at" => at(from), "completed_at" => at(to) }

  def measure(run = workflow_run, jobs = code_jobs, checks = [], required: %w[CodeQL lint-workflows])
    described_class.measure(run, jobs, checks, required: required)
  end

  describe "one run" do
    it "separates waiting for a runner from running" do
      row = measure["jobs"].find { |entry| entry["name"] == "host-integration" }
      expect(row).to include("queue" => 10, "run" => 175, "family" => "host-integration")
      expect(measure).to include("total" => 310, "job_seconds" => 5 + 10 + 175 + 10)
    end

    it "groups the jobs of a matrix, and leaves out the times of jobs that didn't run" do
      rows = measure(workflow_run, [ job("test (3.4)"), job("release-flow", conclusion: "skipped"), job("lint", conclusion: "cancelled") ])["jobs"]
      expect(rows.map { |row| row["family"] }).to eq(%w[test release-flow lint])
      expect(rows.map { |row| row.values_at("queue", "run") }).to eq([ [ 10, 10 ], [ nil, nil ], [ nil, nil ] ])
    end

    it "counts the first failure or the features' result as feedback, whichever is first, but not ci-ok" do
      expect(measure["feedback"]).to eq(200)
      expect(measure(workflow_run, code_jobs + [ job("lint (3.4)", to: 60, conclusion: "failure") ])["feedback"]).to eq(60)
      expect(measure(workflow_run, [ job("ci-ok", conclusion: "failure"), job("test (3.4)") ])["feedback"]).to be_nil
    end

    it "takes the first result of each required security check that belongs to the run" do
      checks = [ check("CodeQL", 80), check("CodeQL", 900, from: 800), check("lint-workflows", 30), check("lint-workflows", -3000, from: -3100), check("bundler-audit", 500) ]
      expect(measure(workflow_run, code_jobs, checks)).to include("security" => 80, "required_checks" => { "ci-ok" => "success", "CodeQL" => "success", "lint-workflows" => "success" })
    end

    it "gives no time when a required security check is missing, except CodeQL on a push" do
      checks = [ check("lint-workflows", 30) ]
      expect(measure(workflow_run, code_jobs, checks)).to include("security" => nil, "required_checks" => include("CodeQL" => nil))
      expect(measure(workflow_run(event: "push", branch: "mastodon-4.7.7"), code_jobs, checks)["security"]).to eq(30)
    end

    it "measures a re-run from its own start, without the jobs it kept and the security checks" do
      jobs = [ job("test (3.4)"), job("ci-ok", from: 1010, to: 1020, ready: 1000, attempt: 2) ]
      row = measure(workflow_run(attempt: 2, started: 1000), jobs)
      expect(row).to include("total" => 20, "job_seconds" => 10, "required_checks" => { "ci-ok" => "success" })
    end
  end

  describe "the group of a run" do
    def cohort(run, *jobs) = measure(run, jobs)["cohort"]

    let(:scope) { job("verification-scope") }
    let(:skipped) { job("upgrade-verification", conclusion: "skipped") }

    it "follows what the scope job decided" do
      expect(cohort(workflow_run, scope, job("upgrade-verification / search (opensearch)"))).to eq("Code pull requests")
      expect(cohort(workflow_run, scope, skipped)).to eq("Documentation pull requests")
      expect(cohort(workflow_run(event: "push", branch: "mastodon-4.7.7"), scope)).to eq("Release pushes")
    end

    # Its long jobs were skipped too, but not because it is documentation.
    it "is unknown for a pull request that failed the quick checks, and for other runs" do
      expect(cohort(workflow_run, job("verification-scope", conclusion: "failure"), skipped)).to eq("Other runs")
      expect(cohort(workflow_run(event: "push", branch: "main"), scope, skipped)).to eq("Other runs")
      expect(cohort(workflow_run(event: "workflow_dispatch"), scope)).to eq("Other runs")
    end
  end

  describe "the frontend build" do
    def cache(*jobs) = measure(workflow_run, jobs)["cache"]

    it "is warm or cold only when every job says the same" do
      expect(cache(frontend("a", "success"), frontend("b", "success"))).to eq("warm")
      expect(cache(frontend("a", "skipped"), frontend("b", "skipped"))).to eq("cold")
      expect(cache(frontend("a", "success"), frontend("b", "skipped"))).to eq("mixed")
      expect(cache(job("lint"))).to be_nil
    end

    # GitHub skips the second step then as well, which is not a miss.
    it "is not recorded when the build failed, or by older runs" do
      expect(cache(frontend("a", "skipped", build: "failure"))).to eq("unrecorded")
      expect(cache(frontend("a", "success"), frontend("b", nil))).to eq("unrecorded")
    end
  end

  it "uses the nearest rank for p95, and says nothing without values" do
    expect(described_class.stats((1..20).to_a.reverse)).to eq("n" => 20, "median" => 11, "p95" => 19)
    expect(described_class.stats([ 5, nil, 1, 3 ])).to eq("n" => 3, "median" => 3, "p95" => 5)
    expect(described_class.stats([ nil ])).to eq("n" => 0)
  end

  it "takes times only from runs that passed at the first attempt, and counts the others" do
    attempts = [ measure, measure(workflow_run(id: 2, conclusion: "failure")), measure(workflow_run(id: 3, conclusion: "cancelled")),
                 measure(workflow_run(id: 2, attempt: 2, started: 1000), code_jobs.map { |entry| entry.merge("run_attempt" => 2) }) ]
    summary = described_class.summarize(attempts)["Code pull requests"]

    expect(summary).to include("runs" => 3, "retries" => 1, "first_attempts" => { "success" => 1, "failure" => 1, "cancelled" => 1 })
    expect(summary["times"]["all"]["total"]).to eq("n" => 1, "median" => 310, "p95" => 310)
    expect(summary["jobs"]["host-integration"]["run"]["n"]).to eq(1)
  end

  describe "the command" do
    # Answers the API paths from a hash of { path => body }, and records them.
    let(:client_class) do
      Class.new do
        attr_reader :paths

        def initialize(answers)
          @answers = answers
          @paths = []
        end

        def get(path)
          @paths << path
          @answers.fetch(path) { raise CheckUpstreamReleases::ApiError, "gh api #{path} failed: HTTP 502" }
        end
      end
    end

    let(:out) { StringIO.new }
    let(:err) { StringIO.new }

    def list_path(page = 1, filter: "") = "repos/o/r/actions/workflows/ci.yml/runs?status=completed#{filter}&per_page=100&page=#{page}"

    def answers(runs, filter: "")
      runs.each_with_object({ list_path(filter: filter) => { "workflow_runs" => runs } }) do |run, found|
        found["repos/o/r/commits/#{run['head_sha']}/check-runs?filter=all&per_page=100&page=1"] = { "check_runs" => [ check("lint-workflows", 30), check("dependency-review", 20), check("CodeQL", 90) ] }
        (1..run["run_attempt"]).each do |number|
          found["repos/o/r/actions/runs/#{run['id']}/attempts/#{number}/jobs?per_page=100&page=1"] = { "jobs" => code_jobs.map { |entry| entry.merge("run_attempt" => number) } }
        end
      end
    end

    def report(client, *argv) = described_class.run([ "--repo", "o/r", *argv ], env: {}, out: out, err: err, client: client)

    it "reads the first attempt of a run that was repeated" do
      run = workflow_run(attempt: 2, started: 1000)
      client = client_class.new(answers([ run ]).merge("repos/o/r/actions/runs/1/attempts/1" => workflow_run(conclusion: "failure")))

      Dir.mktmpdir do |dir|
        path = File.join(dir, "report.json")
        expect(report(client, "--json", path)).to eq(0)
        expect(JSON.parse(File.read(path))["attempts"].map { |row| row.values_at("attempt", "conclusion") }).to eq([ [ 1, "failure" ], [ 2, "success" ] ])
      end
      expect(out.string).to include("| Code pull requests | 1 | 0 | 1 | 0 | 1 |")
    end

    it "stops a group at its size, and the whole at the most runs" do
      runs = (1..5).map { |id| workflow_run(id: id) }
      expect(report(client_class.new(answers(runs)), "--per-cohort", "2")).to eq(0)
      expect(out.string).to include("2 completed CI runs", "| Code pull requests | 2 | 2 |")

      client = client_class.new(answers(runs))
      report(client, "--max-runs", "1")
      expect(client.paths.grep(%r{/jobs\?}).size).to eq(1)
    end

    it "reads every page of the runs, and only since a date" do
      runs = (1..101).map { |id| workflow_run(id: id, event: "push", branch: "main") }
      filter = "&created=%3E%3D2026-12-23"
      client = client_class.new(answers(runs).merge(list_path(1, filter: filter) => { "workflow_runs" => runs.first(100) }, list_path(2, filter: filter) => { "workflow_runs" => runs.last(1) }))
      expect(report(client, "--since", "2026-12-23")).to eq(0)
      expect(out.string).to include("101 completed CI runs", "101 attempts are not in a group")
    end

    it "is incomplete when a run or the list can't be read, but shows the rest" do
      found = answers([ workflow_run, workflow_run(id: 2) ])
      found.delete("repos/o/r/actions/runs/2/attempts/1/jobs?per_page=100&page=1")
      expect(report(client_class.new(found))).to eq(3)
      expect(out.string).to include("> **Incomplete:** run 2: gh api", "| Code pull requests | 1 | 1 |")
      expect(report(client_class.new({}))).to eq(3)
      expect(out.string).to include("No completed runs were found.")
    end

    it "rejects an invalid invocation" do
      [ %w[--per-cohort 0], %w[--since yesterday], %w[--other], %w[extra] ].each { |argv| expect(report(nil, *argv)).to eq(2) }
      expect(described_class.run([], env: {}, out: out, err: err)).to eq(2)
    end
  end

  it "requires the same security checks as the release branches" do
    expect(described_class.required_security_checks).to contain_exactly("CodeQL", "dependency-review", "lint-workflows")
  end
end
