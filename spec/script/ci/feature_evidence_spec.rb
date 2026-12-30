# frozen_string_literal: true

require "fileutils"
require "json"
require "tmpdir"
require_relative "../../../script/ci/feature_evidence"

RSpec.describe FeatureEvidence do
  around { |example| Dir.mktmpdir { |dir| @dir = dir; example.run } }

  def write(path, content)
    target = File.join(@dir, path)
    FileUtils.mkdir_p(File.dirname(target))
    File.write(target, content.is_a?(String) ? content : JSON.generate(content))
  end

  def load(format, **options)
    environment = { "name" => "one", "artifact" => "art", "report" => "results.json", "job" => "host-integration" }.merge(options.transform_keys(&:to_s))
    described_class.load({ "suite" => { "format" => format, "environments" => [ environment ] } }, dir: @dir, run: run, jobs: jobs).fetch([ "suite", "one" ])
  end

  let(:run) { { "id" => "7", "attempt" => "2", "url" => "https://example.test/runs/7", "commit" => "c0ffee" } }
  let(:jobs) { [ { "name" => "host-integration", "html_url" => "https://example.test/jobs/1", "run_attempt" => 1, "conclusion" => "success" } ] }

  it "reads RSpec reports, whatever directory the specs ran in, without failure messages" do
    write("art/results.json", "examples" => [
      { "file_path" => "./spec/requests/a_spec.rb", "full_description" => "A works", "status" => "passed", "run_time" => 0.1234 },
      { "file_path" => "/home/x/gem/spec/browser/b_spec.rb", "full_description" => "B works", "status" => "failed", "run_time" => 1, "exception" => { "message" => "token abc" } },
      { "file_path" => "./spec/requests/a_spec.rb", "full_description" => "A waits", "status" => "pending", "pending_message" => "later" }
    ])

    expect(load("rspec").observations.map(&:to_a)).to eq([
      [ "spec/requests/a_spec.rb", "A works", "passed", 0.123 ], [ "spec/browser/b_spec.rb", "B works", "failed", 1.0 ], [ "spec/requests/a_spec.rb", "A waits", "skipped", nil ]
    ])
  end

  it "takes the commits, versions and services from the evidence, and the job from the run" do
    write("art/results.json", "examples" => tested["examples"])
    write("art/identity.json", "gem_commit" => "c0ffee", "mastodon_commit" => "def", "gem_version" => "4.7.7.0", "mastodon_version" => "4.7.7", "ruby_version" => "4.0.1")

    environment = load("rspec", identity: "identity.json", services: %w[postgresql])
    expect(environment.problems).to be_empty
    expect(environment.revision).to include("gem_commit" => "c0ffee", "mastodon_commit" => "def", "gem_version" => "4.7.7.0", "mastodon_version" => "4.7.7", "ruby_version" => "4.0.1")
    expect(environment.services).to eq(%w[postgresql])
    expect(environment.job).to eq("name" => "host-integration", "url" => "https://example.test/jobs/1", "attempt" => "1")
  end

  it "leaves out a commit that wasn't recorded, and links the run when the jobs are unknown" do
    write("art/results.json", "examples" => tested["examples"])
    jobs.clear
    environment = load("rspec", job: "other")
    expect(environment.problems).to be_empty
    expect(environment.revision).to include("gem_commit" => nil, "mastodon_commit" => nil)
    expect(environment.job).to eq("name" => "other", "url" => "https://example.test/runs/7", "attempt" => "2")
  end

  it "reads Vitest reports by the file in this repository" do
    write("art/results.json", "testResults" => [
      { "name" => "/w/host/app/javascript/mastodon/features/__tests__/newsmast_local_only-test.jsx",
        "assertionResults" => [ { "fullName" => "posting sends", "status" => "passed", "duration" => 12.5 }, { "fullName" => "posting waits", "status" => "todo" } ] },
      { "name" => "/w/host/app/javascript/mastodon/utils/numbers.ts", "assertionResults" => [ { "fullName" => "n", "status" => "passed" } ] }
    ])
    expect(load("vitest").observations.map(&:to_a)).to eq([
      [ "spec/javascript/host/newsmast_local_only-test.jsx", "posting sends", "passed", 0.013 ],
      [ "spec/javascript/host/newsmast_local_only-test.jsx", "posting waits", "skipped", nil ],
      [ "app/javascript/mastodon/utils/numbers.ts", "n", "passed", nil ]
    ])
  end

  it "reads the output of node --test" do
    write("art/results.json", "✔ the composer reads limits (1.99ms)\n✖ the callback (dispatches) (0.5ms)\n﹣ waits (0.1ms) # SKIP\n✔ later (0.1ms) # TODO\nℹ tests 4\n\n✖ failing tests:\n\ntest at x.cjs:1:1\n✖ the callback (dispatches) (0.5ms)\n")
    expect(load("node_test").observations.map { |entry| [ entry.name, entry.status ] })
      .to eq([ [ "the composer reads limits", "passed" ], [ "the callback (dispatches)", "failed" ], [ "waits", "skipped" ], [ "later", "skipped" ] ])
  end

  it "reads the staging smoke checks" do
    write("art/results.json", "verdict" => "passed", "mismatches" => [], "revision" => { "host_revision" => "9ba", "gem_version" => "4.7.7.0", "mastodon_version" => "4.7.7", "features" => { "search_server" => true } },
                              "checks" => [ { "id" => "draft", "status" => "passed", "seconds" => 0.5, "detail" => "private" }, { "id" => "edit", "status" => "blocked", "detail" => "x" } ])
    environment = load("smoke")
    expect(environment.observations.map(&:to_a)).to eq([ [ nil, "draft", "passed", 0.5 ], [ nil, "edit", "blocked", nil ] ])
    expect(environment.revision).to include("mastodon_commit" => "9ba", "features" => { "search_server" => true })
  end

  it "reads the verdict of a verification, with the service that answered" do
    write("art/results.json", "check" => "search", "verdict" => "passed", "service" => { "distribution" => "opensearch", "version" => "2.19.9" })
    write("art/revisions.json", "gem_commit" => "c0ffee", "mastodon_commit" => "def")
    environment = load("verification", identity: "revisions.json")
    expect(environment.observations.map(&:to_a)).to eq([ [ nil, "search", "passed", nil ] ])
    expect(environment.services).to eq([ "opensearch 2.19.9" ])
    expect(environment.revision).to include("gem_commit" => "c0ffee", "mastodon_commit" => "def")
  end

  it "finds a report that the artifact keeps in another directory" do
    write("art/_temp/smoke/smoke.json", "verdict" => "passed", "checks" => [])
    expect(load("smoke", report: "**/smoke.json").problems).to be_empty
  end

  {
    "a missing artifact" => [ nil, /art has no results.json/ ],
    "a report that is no JSON" => [ "{", /results.json can't be read/ ],
    "a report of another kind" => [ "[]", /results.json can't be read/ ]
  }.each do |name, (content, message)|
    it "says so for #{name}" do
      write("art/results.json", content) if content
      environment = load("rspec")
      expect(environment.observations).to be_nil
      expect(environment.problems).to include(message)
    end
  end

  let(:tested) { { "examples" => [ { "file_path" => "./spec/a_spec.rb", "full_description" => "A", "status" => "passed" } ] } }

  it "says when the job didn't accept its own evidence" do
    write("art/results.json", "examples" => [])
    write("art/summary.json", "verdict" => "passed", "errors" => [ "exit status 1" ])
    expect(load("rspec", summary: "summary.json").problems).to include(/art was not accepted as evidence/)

    write("art/summary.json", "verdict" => "blocked")
    expect(load("rspec", summary: "summary.json").problems).to include(/art was not accepted as evidence \(blocked\)/)
  end

  {
    "no verdict of the job" => [ "rspec", {}, { summary: "summary.json" }, /art has no usable summary.json/ ],
    "no commit" => [ "rspec", {}, { identity: "identity.json" }, /art doesn't say which commit ran/ ],
    "a report without a test" => [ "rspec", { "examples" => [] }, {}, /art was not accepted as evidence \(no tests\)/ ],
    "errors outside of the examples" => [ "rspec", { "errors_outside_of_examples_count" => 1 }, {}, /art was not accepted as evidence \(errors outside of the tests\)/ ],
    "a failed Vitest run" => [ "vitest", { "success" => false }, {}, /art was not accepted as evidence \(failed\)/ ],
    "a failed rehearsal" => [ "smoke", { "verdict" => "failed" }, {}, /art was not accepted as evidence \(failed\)/ ],
    "a rehearsal without a verdict" => [ "smoke", {}, {}, /art was not accepted as evidence \(no verdict\)/ ],
    "a rehearsal of another deployment" => [ "smoke", { "verdict" => "passed", "mismatches" => [ "x" ] }, {}, /art was not accepted as evidence \(another deployment\)/ ],
    "a job that isn't in the run" => [ "rspec", {}, { job: "other" }, /other is not a job of this run/ ]
  }.each do |name, (format, content, options, message)|
    it "doesn't accept #{name}" do
      write("art/results.json", format == "rspec" ? tested.merge(content) : content)
      expect(load(format, **options).problems).to contain_exactly(message)
    end
  end

  it "doesn't accept another commit, or a job that didn't succeed, whose artifact may be from an earlier attempt" do
    write("art/results.json", tested)
    write("art/identity.json", "gem_commit" => "abc")
    jobs.first["conclusion"] = "failure"
    expect(load("rspec", identity: "identity.json").problems).to contain_exactly(/art is of abc, not of c0ffee/, /host-integration ended with failure/)
  end

  it "doesn't accept a rehearsal with other features than the suite is for" do
    write("art/results.json", "verdict" => "passed", "revision" => { "features" => { "search_server" => false, "local_feed" => "public" } })
    expect(load("smoke", features: { "search_server" => false }).problems).to be_empty
    expect(load("smoke", features: { "search_server" => true }).problems).to contain_exactly(/art ran with search_server false, not true/)
  end

  it "takes the latest attempt of a job" do
    write("art/results.json", tested)
    jobs.push("name" => "host-integration", "html_url" => "https://example.test/jobs/2", "run_attempt" => 2, "conclusion" => "failure")
    environment = load("rspec")
    expect(environment.job).to include("url" => "https://example.test/jobs/2", "attempt" => "2")
    expect(environment.problems).to contain_exactly(/host-integration ended with failure/)
  end

  it "names the jobs that failed, or were cancelled like one that hangs, before they passed" do
    jobs.push({ "name" => "host-integration", "run_attempt" => 0, "conclusion" => "failure", "html_url" => "https://example.test/jobs/0" },
              { "name" => "lint", "run_attempt" => 1, "conclusion" => "cancelled" }, { "name" => "lint", "run_attempt" => 2, "conclusion" => "success" },
              { "name" => "smoke", "run_attempt" => 1, "conclusion" => "skipped" }, { "name" => "smoke", "run_attempt" => 2, "conclusion" => "success" },
              { "name" => "test", "run_attempt" => 1, "conclusion" => "failure" }, { "name" => "test", "run_attempt" => 2, "conclusion" => "failure" })
    expect(described_class.retried(jobs)).to eq([ { "job" => "host-integration", "failed" => [ 0 ], "passed" => 1, "url" => "https://example.test/jobs/0" },
                                                   { "job" => "lint", "failed" => [ 1 ], "passed" => 2, "url" => nil } ])
  end

  it "doesn't choose between two reports" do
    write("art/a/smoke.json", "verdict" => "passed", "checks" => [])
    write("art/b/smoke.json", "verdict" => "failed", "checks" => [])
    environment = load("smoke", report: "**/smoke.json")
    expect(environment.observations).to be_nil
    expect(environment.problems).to contain_exactly(/art has 2 files like/)
  end

  it "has no results from a report that it can't use" do
    write("art/results.json", "examples" => [ { "file_path" => "a", "run_time" => {} } ])
    expect(load("rspec")).to have_attributes(observations: nil, problems: [ /art can't be used \(NoMethodError\)/ ])
    FileUtils.mkdir_p(File.join(@dir, "art/tests.log"))
    expect(load("node_test", report: "tests.log")).to have_attributes(observations: nil, problems: [ /art can't be used/ ])
  end
end
