# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require "yaml"
require_relative "../../../script/ci/spec_results"
require_relative "../../../script/ci/check_spec_results"

RSpec.describe SpecResults do
  let(:today) { Date.new(2026, 12, 14) }
  let(:host_only_description) { "Schema paths are empty outside Mastodon" }
  let(:policy_data) do
    {
      "version" => 1,
      "suites" => {
        "standalone" => {
          "allowed_pending_messages" => [ { "message" => "Mastodon host integration required", "reason" => "host only" } ]
        },
        "host" => {
          "pending_exceptions" => [
            {
              "file" => "spec/lib/schema_spec.rb", "description" => host_only_description,
              "reason" => "dummy app only", "owner" => "@maintainers", "expires" => "2027-06-30"
            }
          ],
          "required" => [ { "file" => "spec/integration/upstream_security_spec.rb", "reason" => "4.7.7 fix" } ]
        }
      }
    }
  end
  let(:policy) { described_class.load_policy(policy_data) }

  def example(status, file: "spec/models/thing_spec.rb", description: "Thing works", message: nil, line: 3)
    { "id" => "./#{file}[1:1]", "description" => description.split.last, "full_description" => description,
      "status" => status, "file_path" => "./#{file}", "line_number" => line, "run_time" => 0.01,
      "pending_message" => message }.compact
  end

  def report(examples, **summary)
    {
      "version" => "3.13.0", "seed" => 1234, "examples" => examples,
      "summary" => {
        "duration" => 1.0,
        "example_count" => examples.size,
        "failure_count" => examples.count { |e| e["status"] == "failed" },
        "pending_count" => examples.count { |e| e["status"] == "pending" },
        "errors_outside_of_examples_count" => 0
      }.merge(summary.transform_keys(&:to_s))
    }
  end

  def identity(suite, **overrides)
    {
      "schema_version" => 1, "mode" => suite, "host_environment_loaded" => suite == "host",
      "strict_host_boot" => suite == "host", "engine_loaded" => true,
      "gem_version" => "4.7.7.0", "mastodon_version" => suite == "host" ? "4.7.7" : nil
    }.merge(overrides.transform_keys(&:to_s))
  end

  def host_examples
    [
      example("passed"),
      example("passed", file: "spec/integration/upstream_security_spec.rb", description: "rejects ambiguous documents"),
      example("pending", file: "spec/lib/schema_spec.rb", description: host_only_description, message: "runs only outside a Mastodon host")
    ]
  end

  def check(suite: "host", examples: host_examples, results: :default, identity: nil, exit_code: 0, **options)
    described_class.check(
      suite: suite,
      results: results == :default ? report(examples) : results,
      identity: identity || self.identity(suite),
      exit_code: exit_code,
      policy: policy.fetch(suite),
      today: today,
      **options
    )
  end

  it "accepts a host run whose only pending example has an approved exception" do
    result = check
    expect(result.errors).to be_empty
    expect(result.summary).to include("verdict" => "passed", "seed" => 1234)
    expect(result.summary["counts"]).to eq("examples" => 3, "passed" => 2, "failed" => 0, "pending" => 1)
    expect(result.summary["pending"].first).to include("excused_by" => "exception", "owner" => "@maintainers")
  end

  it "accepts a standalone run whose pending examples have an allowed message" do
    examples = [ example("passed"), example("pending", message: "Mastodon host integration required") ]
    result = check(suite: "standalone", examples: examples)
    expect(result.errors).to be_empty
    expect(result.summary["pending"].first).to include("excused_by" => "allowed_pending_message")
  end

  describe "the report" do
    it "rejects a missing report" do
      expect(check(results: nil).errors).to include(/report is missing or is not valid JSON/)
    end

    it "rejects a report without examples or summary" do
      expect(check(results: { "examples" => [] }).errors).to include(/no examples list or summary/)
    end

    it "rejects an example with an unknown status" do
      bad = report([ example("passed").merge("status" => "skipped") ])
      expect(check(results: bad).errors).to include(/1 malformed example/)
    end

    it "rejects summary counts that don't match the examples" do
      result = check(results: report(host_examples, example_count: 10, pending_count: 0))
      expect(result.errors).to include(/example_count \(10\) doesn't match its examples \(3\)/,
                                       /pending_count \(0\) doesn't match its examples \(1\)/)
    end

    it "rejects an empty suite" do
      expect(check(suite: "standalone", examples: []).errors).to include("No examples ran.")
    end

    it "rejects a suite where every example is pending" do
      examples = [ example("pending", message: "Mastodon host integration required") ]
      expect(check(suite: "standalone", examples: examples).errors).to include(/No example passed/)
    end

    it "rejects errors outside of examples" do
      result = check(results: report(host_examples, errors_outside_of_examples_count: 2))
      expect(result.errors).to include(/2 error\(s\) occurred outside of examples/)
    end

    it "lists failed examples" do
      result = check(examples: host_examples + [ example("failed", description: "Thing breaks", line: 9) ], exit_code: 1)
      expect(result.errors).to include("RSpec exited with status 1.", "Failed: spec/models/thing_spec.rb:9 Thing breaks")
    end
  end

  describe "the exit code" do
    it "rejects a nonzero exit even when every example passed" do
      expect(check(exit_code: 1).errors).to eq([ "RSpec exited with status 1." ])
    end

    it "rejects an unknown exit code" do
      expect(check(exit_code: nil).errors).to include(/exit code was not recorded/)
    end
  end

  describe "the suite identity" do
    it "rejects a run without an identity (the suite never booted)" do
      result = described_class.check(suite: "host", results: report(host_examples), identity: nil, exit_code: 0,
                                     policy: policy["host"], today: today)
      expect(result.errors).to include(/suite identity is missing/)
    end

    it "rejects a host run that fell back to the dummy app" do
      result = check(identity: identity("standalone"))
      expect(result.errors).to include(/Expected the host suite, but the run was "standalone"/,
                                       /host environment did not load/, /NEWSMAST_STRICT_HOST_BOOT=1/)
    end

    it "rejects a host run without strict boot" do
      expect(check(identity: identity("host", strict_host_boot: false)).errors).to include(/NEWSMAST_STRICT_HOST_BOOT=1/)
    end

    it "rejects a run where the engine didn't load" do
      expect(check(identity: identity("host", engine_loaded: false)).errors).to include(/engine .* was not loaded/)
    end

    it "checks the expected Mastodon and gem versions" do
      expect(check(expect: { mastodon_version: "4.7.7", gem_version: "4.7.7.0" }).errors).to be_empty
      expect(check(identity: identity("host", mastodon_version: "4.7.7+build"), expect: { mastodon_version: "4.7.7" }).errors).to be_empty
      expect(check(expect: { mastodon_version: "4.7.6" }).errors).to include(/Expected Mastodon 4.7.6, but the suite reported "4.7.7"/)
    end
  end

  describe "pending examples" do
    it "rejects a new pending example in the host suite" do
      result = check(examples: host_examples + [ example("pending", description: "New gap", message: "Not implemented") ])
      expect(result.errors).to include(/Unexpected pending example in the host suite \("Not implemented"\): spec\/models\/thing_spec.rb:3 New gap/)
    end

    it "does not let a standalone reason excuse a skipped host example" do
      skipped = example("pending", description: "Host only", message: "Mastodon host integration required")
      expect(check(examples: host_examples + [ skipped ]).errors).to include(/Unexpected pending example in the host suite/)
    end

    it "rejects an expired exception" do
      result = check(today: Date.new(2027, 7, 1))
      expect(result.errors).to include(/Pending exception expired on 2027-06-30 \(owner @maintainers\)/)
    end

    it "reports an exception that is no longer needed" do
      examples = host_examples.map { |e| e.merge("status" => "passed").except("pending_message") }
      result = check(examples: examples)
      expect(result.errors).to be_empty
      expect(result.notices).to include(/no longer needed .*Schema paths are empty/)
    end
  end

  describe "required regressions" do
    it "rejects a required regression that is pending, even with a matching exception" do
      examples = host_examples.map do |e|
        e["file_path"].include?("upstream_security") ? e.merge("status" => "pending", "pending_message" => "Mastodon host integration required") : e
      end
      expect(check(examples: examples).errors).to include(/Required regression pending \(it can't be excused\)/)
    end

    it "rejects a required regression that didn't run" do
      examples = host_examples.reject { |e| e["file_path"].include?("upstream_security") }
      expect(check(examples: examples).errors).to include("Required regression did not run: spec/integration/upstream_security_spec.rb")
    end

    it "rejects a failed required regression" do
      examples = host_examples.map { |e| e["file_path"].include?("upstream_security") ? e.merge("status" => "failed") : e }
      expect(check(examples: examples, exit_code: 1).errors).to include(/Required regression failed/)
    end
  end

  describe ".load_policy" do
    def load(**host)
      described_class.load_policy(policy_data.merge("suites" => policy_data["suites"].merge("host" => policy_data["suites"]["host"].merge(host.transform_keys(&:to_s)))))
    end

    let(:exception) { policy_data.dig("suites", "host", "pending_exceptions", 0) }

    it "rejects allowed pending messages for the host suite" do
      expect { load(allowed_pending_messages: [ { "message" => "x", "reason" => "y" } ]) }
        .to raise_error(SpecResults::PolicyError, /only for the standalone suite/)
    end

    it "rejects an exception without an owner or expiry" do
      expect { load(pending_exceptions: [ exception.except("owner", "expires") ]) }
        .to raise_error(SpecResults::PolicyError, /missing owner, expires/)
    end

    it "rejects an exception with a malformed expiry" do
      expect { load(pending_exceptions: [ exception.merge("expires" => "soon") ]) }
        .to raise_error(SpecResults::PolicyError, /"soon" is not a date/)
    end

    it "rejects duplicate exceptions" do
      expect { load(pending_exceptions: [ exception, exception ]) }.to raise_error(SpecResults::PolicyError, /duplicate/)
    end

    it "rejects an exception for a required regression" do
      required = exception.merge("file" => "spec/integration/upstream_security_spec.rb")
      expect { load(pending_exceptions: [ required ]) }.to raise_error(SpecResults::PolicyError, /required regression/)
    end

    it "rejects an unknown suite or version" do
      expect { described_class.load_policy(policy_data.merge("version" => 2)) }.to raise_error(SpecResults::PolicyError, /version/)
      expect { described_class.load_policy("version" => 1, "suites" => { "other" => {} }) }
        .to raise_error(SpecResults::PolicyError, /unknown suites/)
    end

    it "accepts the repository's policy" do
      path = File.expand_path("../../../config/upgrade_policy.yml", __dir__)
      policy = described_class.load_policy(YAML.safe_load_file(path, permitted_classes: [ Date ]))
      expect(policy["host"]["required"]).not_to be_empty
      expect(policy["host"]["allowed_pending_messages"]).to be_empty
    end
  end
end

RSpec.describe "script/ci/check_spec_results.rb" do
  let(:script) { File.expand_path("../../../script/ci/check_spec_results.rb", __dir__) }

  # The script also redacts secret-looking variables it inherits, such as
  # DB_PASS=postgres in the host-integration job, so the fixture's URL uses a
  # scheme no CI secret contains.
  def results(status: "passed")
    examples = [
      { "id" => "./spec/a_spec.rb[1:1]", "full_description" => "A works", "status" => "passed",
        "file_path" => "./spec/a_spec.rb", "line_number" => 1 },
      { "id" => "./spec/b_spec.rb[1:1]", "full_description" => "B works", "status" => status,
        "file_path" => "./spec/b_spec.rb", "line_number" => 2,
        "exception" => { "message" => "could not connect to amqp://app:s3cr3t-pw@broker:5672/app" } }
    ]
    {
      "seed" => 1, "examples" => examples,
      "summary" => { "example_count" => 2, "failure_count" => status == "failed" ? 1 : 0, "pending_count" => 0,
                     "errors_outside_of_examples_count" => 0 }
    }
  end

  def run_script(dir, results:, exit_code: "0", extra: [], env: {})
    File.write(File.join(dir, "results.json"), JSON.generate(results)) if results
    File.write(File.join(dir, "identity.json"), JSON.generate("mode" => "standalone", "engine_loaded" => true))
    File.write(File.join(dir, "console.log"), "token=abcd1234\n")
    args = [ "--suite", "standalone", "--results", File.join(dir, "results.json"), "--identity", File.join(dir, "identity.json"),
             "--exit-code", exit_code, "--log", File.join(dir, "console.log"), "--evidence-dir", File.join(dir, "evidence"), *extra ]
    Open3.capture2e(clean_env.merge(env), RbConfig.ruby, script, *args)
  end

  # The script must not see the runner's secrets (CI sets DB_PASS) or write
  # these fixtures' failures into the real Actions step summary.
  def clean_env
    ENV.keys.select { |name| name.match?(CheckSpecResults::SECRET_NAME) || name == "GITHUB_STEP_SUMMARY" }.to_h { |name| [ name, nil ] }
  end

  it "exits 0 for valid evidence and writes the summary" do
    Dir.mktmpdir do |dir|
      output, status = run_script(dir, results: results)
      expect(status.exitstatus).to eq(0), output
      expect(output).to include("standalone suite: 2 examples, 2 passed, 0 failed, 0 pending - valid evidence")
      expect(JSON.parse(File.read(File.join(dir, "evidence", "summary.json")))).to include("verdict" => "passed")
    end
  end

  it "exits 1 for a failed run and redacts credentials from the evidence" do
    Dir.mktmpdir do |dir|
      output, status = run_script(dir, results: results(status: "failed"), exit_code: "1", env: { "API_TOKEN" => "abcd1234" })
      expect(status.exitstatus).to eq(1)
      expect(output).to include("::error::RSpec exited with status 1.", "::error::Failed: spec/b_spec.rb:2 B works")

      evidence = Dir[File.join(dir, "evidence", "*")].to_h { |path| [ File.basename(path), File.read(path) ] }
      expect(evidence.keys).to contain_exactly("summary.json", "results.json", "identity.json", "console.log")
      expect(evidence.values.join).not_to include("s3cr3t-pw", "abcd1234")
      expect(evidence["results.json"]).to include("amqp://[REDACTED]@broker:5672/app")
      expect(evidence["console.log"]).to include("token=[REDACTED]")
    end
  end

  it "adds the inventory of the host to the evidence, when the suite wrote one" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "inventory.json"), JSON.generate("routes" => []))
      run_script(dir, results: results, extra: [ "--inventory", File.join(dir, "inventory.json") ])
      expect(File.read(File.join(dir, "evidence", "inventory.json"))).to eq('{"routes":[]}')

      File.delete(File.join(dir, "inventory.json"))
      _output, status = run_script(dir, results: results, extra: [ "--inventory", File.join(dir, "inventory.json") ])
      expect(status.exitstatus).to eq(0)
    end
  end

  it "exits 1 when RSpec was stopped while it wrote the report" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "results.json"), JSON.generate(results)[0..-20])
      output, status = run_script(dir, results: nil)
      expect(status.exitstatus).to eq(1)
      expect(output).to include("report is missing or is not valid JSON")
      expect(JSON.parse(File.read(File.join(dir, "evidence", "summary.json")))).to include("verdict" => "failed")
    end
  end

  it "exits 1 when the report is missing or the exit code is empty" do
    Dir.mktmpdir do |dir|
      output, status = run_script(dir, results: nil, exit_code: "")
      expect(status.exitstatus).to eq(1)
      expect(output).to include("report is missing", "exit code was not recorded", "no usable report")
    end
  end

  describe ".redact" do
    it "removes URL userinfo, including a password with an empty username" do
      text = "redis://:hunter22@cache:6379/0 and postgres://app:pw@db/app and https://example.org/path"
      expect(CheckSpecResults.redact(text, {}))
        .to eq("redis://[REDACTED]@cache:6379/0 and postgres://[REDACTED]@db/app and https://example.org/path")
    end

    it "removes secret values as written and as escaped inside JSON" do
      secret = "p\"a\\ss\nword"
      text = "raw: #{secret}\njson: #{JSON.generate('message' => "failed with #{secret}")}"
      redacted = CheckSpecResults.redact(text, { "DB_PASS" => secret, "HOME" => "/home/runner" })
      expect(redacted).to eq("raw: [REDACTED]\njson: {\"message\":\"failed with [REDACTED]\"}")
    end
  end

  it "exits 2 for an invalid policy" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "policy.yml"), "version: 2\nsuites: {}\n")
      output, status = run_script(dir, results: results, extra: [ "--policy", File.join(dir, "policy.yml") ])
      expect(status.exitstatus).to eq(2)
      expect(output).to include("unsupported policy version 2")
    end
  end

  it "exits 2 without a suite" do
    _output, status = Open3.capture2e(clean_env, RbConfig.ruby, script, "--results", "x", "--identity", "y")
    expect(status.exitstatus).to eq(2)
  end
end
