# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "stringio"
require "tmpdir"
require_relative "../../../script/ci/feature_report"

RSpec.describe FeatureReport do
  around { |example| Dir.mktmpdir { |dir| @dir = dir; example.run } }

  let(:env) do
    { "GITHUB_RUN_ID" => "7", "GITHUB_RUN_ATTEMPT" => "2", "GITHUB_SERVER_URL" => "https://github.com", "GITHUB_REPOSITORY" => "x/y", "GITHUB_SHA" => "c0ffee",
      "GITHUB_STEP_SUMMARY" => File.join(@dir, "step.md") }
  end
  let(:out) { StringIO.new }
  let(:root) { File.join(@dir, "repo") }
  let(:feature) { <<~YAML }
    id: drafts
    title: Drafts
    owner: team
    criticality: critical
    scenarios:
      - id: DRAFT-001
        expected: Publishing a | b works.
        required_suites: [host_request]
        cases:
          - { id: DRAFT-001.1, suite: host_request, file: spec/requests/d_spec.rb, name: Drafts publishes }
  YAML

  def write(path, content)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content.is_a?(String) ? content : JSON.generate(content))
  end

  before do
    write(File.join(root, "config/features/drafts.yml"), feature)
    write(File.join(root, "config/feature_suites.yml"), <<~YAML)
      suites:
        host_request:
          format: rspec
          files: spec/requests/*_spec.rb
          environments: [{ name: host, artifact: spec-evidence-host, report: results.json, job: host-integration }]
    YAML
    write(File.join(@dir, "evidence/spec-evidence-host/results.json"),
          "examples" => [ { "file_path" => "./spec/requests/d_spec.rb", "full_description" => "Drafts publishes", "status" => "passed", "run_time" => 0.2 } ])
    write(File.join(@dir, "evidence/spec-evidence-host/inventory.json"), "routes" => [ { "name" => "drafts#index", "route" => "GET /drafts", "replaces" => "x#show" } ], "modules" => [])
    write(File.join(@dir, "jobs.json"), [ { "name" => "host-integration", "html_url" => "https://github.com/x/y/job/1", "run_attempt" => 2, "conclusion" => "success" } ])
  end

  def run(*extra)
    described_class.run([ "--root", root, "--evidence", File.join(@dir, "evidence"), "--jobs", File.join(@dir, "jobs.json"), "--output", File.join(@dir, "out"), *extra ], env: env, out: out)
  end

  def report = JSON.parse(File.read(File.join(@dir, "out/feature-results.json")))
  def markdown = File.read(File.join(@dir, "out/feature-report.md"))

  it "writes the results with their source, and a page to read" do
    expect(run).to eq(0)
    expect(report).to include("schema_version" => 1, "run" => a_hash_including("id" => "7", "url" => "https://github.com/x/y/actions/runs/7"))
    expect(report["results"]).to contain_exactly(a_hash_including("case" => "DRAFT-001.1", "status" => "passed", "job_url" => "https://github.com/x/y/job/1"))
    expect(report.dig("inventory", "routes")).to include("unclassified" => [ "drafts#index" ])
    expect(report["discovered"]["routes"]).to eq([ { "name" => "drafts#index", "route" => "GET /drafts", "replaces" => "x#show" } ])

    expect(markdown).to include("| drafts | critical | 1 of 1 |", "| DRAFT-001 | Publishing a \\| b works. | passed | 1 of 1 |", "[host-integration](https://github.com/x/y/job/1)")
    expect(File.read(env["GITHUB_STEP_SUMMARY"])).to eq(markdown)
    expect(out.string).to include("1 of 1 scenarios passed")
  end

  it "reports what is wrong without failing: a required check comes later" do
    FileUtils.rm_rf(File.join(@dir, "evidence/spec-evidence-host"))
    expect(run).to eq(0)
    expect(report["results"].first["status"]).to eq("not_run")
    expect(report["findings"]).to include(/spec-evidence-host has no results.json/, /inventory of routes is missing/)
    expect(out.string).to include("0 of 1 scenarios passed")
  end

  it "says that it couldn't check the jobs" do
    write(File.join(@dir, "jobs.json"), "[]")
    expect(run).to eq(0)
    expect(report["findings"]).to include(/list of the run's jobs is missing/)
  end

  it "takes only what a running Mastodon knows from its inventory, and nothing from a malformed one" do
    inventory = File.join(@dir, "evidence/spec-evidence-host/inventory.json")
    write(inventory, "routes" => [ "x", { "name" => nil } ], "modules" => "y", "declared" => [ 1 ], "services" => [ { "name" => "forged" } ])
    expect(run).to eq(0)
    expect(report["findings"]).to include("The inventory of routes is missing", "The inventory of modules is missing")
    expect(report.dig("inventory", "services", "total")).to eq(0)
  end

  it "reports mistakes in the registry" do
    write(File.join(root, "config/features/drafts.yml"), feature.sub("owner: team", "owner: ''"))
    expect(run).to eq(0)
    expect(report["findings"]).to include("drafts: owner is missing")
  end

  it "removes secrets" do
    write(File.join(root, "config/features/drafts.yml"), feature.sub("publishes }", "publishes hunter22 }"))
    env["APP_PASSWORD"] = "hunter22"
    run
    expect(File.read(File.join(@dir, "out/feature-results.json")) + markdown).not_to include("hunter22")
  end

  it "fails for a registry that can't be read, and a wrong call" do
    write(File.join(root, "config/features/drafts.yml"), "a: [")
    expect(run).to eq(2)
    expect(out.string).to include("::error::config/features/drafts.yml can't be read")
    expect(described_class.run([ "--evidence", "x" ], env: env, out: out)).to eq(2)
  end

  describe "with a base" do
    def git(*args) = Open3.capture2e("git", "-c", "user.name=t", "-c", "user.email=t@example.test", "-c", "commit.gpgsign=false", "-C", root, *args).then { |output, status| status.success? ? output.strip : raise(output) }

    before do
      git("init", "-q")
      git("add", ".")
      git("commit", "-qm", "base")
      @base = git("rev-parse", "HEAD")
    end

    it "compares with the registry of the base, as it was committed there" do
      write(File.join(root, "config/features/drafts.yml"), feature.sub("a | b works", "a works"))
      expect(run("--base", @base)).to eq(0)
      expect(report["baseline"]).to include("commit" => @base, "changes" => [ a_hash_including("id" => "DRAFT-001", "change" => "expected", "explained" => false) ])
      expect(report["findings"]).to include(/DRAFT-001: expected changed without an explanation/)
      expect(markdown).to include("DRAFT-001 | expected | no")
    end

    it "says so when the base has no registry, or isn't there" do
      git("rm", "-rq", "--cached", "config")
      git("commit", "-qm", "without")
      run("--base", git("rev-parse", "HEAD"))
      expect(report["baseline"]).to include("changes" => nil, "note" => "the base has no registry")

      run("--base", "0" * 40)
      expect(report["baseline"]["note"]).to eq("the base can't be read")
      expect(report["findings"]).to include("The registry of the base can't be read")
    end
  end
end
