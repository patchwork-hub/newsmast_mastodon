# frozen_string_literal: true

require "date"
require "fileutils"
require "stringio"
require "tmpdir"
require_relative "../../../script/upgrade/cli"

RSpec.describe NewsmastUpgrade::Evidence do
  let(:inputs) { { "gem" => { "commit" => "abc", "dirty" => false }, "runtimes" => { "ruby" => "3.4.1" } } }
  let(:fingerprint) { NewsmastUpgrade::Inputs.fingerprint(inputs) }
  let(:checks) { described_class::SCOPES.keys }

  def result(status = "passed", **extra)
    { "status" => status, "detail" => "done", "finished_at" => "2026-12-14T12:00:00Z", "inputs_fingerprint" => fingerprint,
      "dirty" => false }.merge(extra.transform_keys(&:to_s))
  end

  def state(results = checks.to_h { |id| [ id, result ] }, decisions: [])
    { "from" => "4.7.7", "target" => "4.7.8", "inputs" => inputs, "results" => results, "decisions" => decisions }
  end

  def build(state, **options) = described_class.build(run_id: "run", state: state, inputs: inputs, **options)

  def gate(report, id) = report["gates"].find { |g| g["id"] == id }

  it "renders identical reports from identical inputs" do
    a = build(state)
    b = build(Marshal.load(Marshal.dump(state)))
    expect(JSON.generate(a)).to eq(JSON.generate(b))
    expect(described_class.markdown(a)).to eq(described_class.markdown(b))
    expect(a).to include("schema_version" => 1, "as_of" => "2026-12-14T12:00:00Z", "verdict" => "passed", "publishable" => true)
  end

  it "records each check with its scope, command, counts, seed and evidence" do
    report = build(state(checks.to_h do |id|
      [ id, result(command: "rspec", exit_code: 0, counts: { "examples" => 5, "failures" => 0, "pending" => 1 }, seed: 42,
                   evidence: "work/logs/#{id}.log") ]
    end))
    check = report["checks"].find { |c| c["id"] == "host-specs" }
    expect(check).to include("scope" => "host", "status" => "passed", "command" => "rspec", "exit_code" => 0, "seed" => 42,
                             "evidence" => "work/logs/host-specs.log", "inputs_fingerprint" => fingerprint)
    expect(described_class.markdown(report)).to include("| host-specs | host | passed | 5 ex, 0 failed, 1 pending |")
  end

  it "uses pending, stale, failed, blocked and not_applicable" do
    results = state["results"].merge("intake" => result("failed"), "host-boot" => result("blocked"),
                                     "host-db" => result(inputs_fingerprint: "old"))
    results.delete("host-specs")
    report = build(state(results), not_applicable: { "compat-specs" => "covered by CI on this line" })
    statuses = report["checks"].to_h { |c| [ c["id"], c["status"] ] }
    expect(statuses).to include("intake" => "failed", "host-boot" => "blocked", "host-db" => "stale",
                                "host-specs" => "pending", "compat-specs" => "not_applicable")
    expect(report["checks"].find { |c| c["id"] == "compat-specs" }["detail"]).to eq("covered by CI on this line")
    expect(report).to include("verdict" => "failed", "publishable" => false)
    expect(report["blockers"]).to eq([ "intake failed: done" ])
  end

  it "requires a policy reason for a check that does not apply" do
    expect(described_class.not_applicable("upgrade_steps" => { "not_applicable" => [ { "step" => "host-boot", "reason" => "no" } ] }))
      .to eq("host-boot" => "no")
    expect { described_class.not_applicable("upgrade_steps" => { "not_applicable" => [ { "step" => "host-boot" } ] }) }
      .to raise_error(NewsmastUpgrade::Error, /needs a reason/)
    expect { described_class.not_applicable("upgrade_steps" => { "not_applicable" => [ { "step" => "deploy", "reason" => "x" } ] }) }
      .to raise_error(NewsmastUpgrade::Error, /unknown step/)
  end

  it "keeps decisions apart from checks, and never lets a later gate stand in for an earlier one" do
    approve = lambda do |id|
      { "gate" => id, "decision" => "approved", "by" => "@maintainer", "note" => "ok", "at" => "2026-12-15T09:00:00Z",
        "inputs_fingerprint" => described_class.decision_fingerprint(inputs, {}) }
    end
    results = state["results"].merge("host-specs" => result("failed"))
    report = build(state(results, decisions: [ approve.call("staging_acceptance"), approve.call("production_approval") ]))
    expect(gate(report, "gem_release")["status"]).to eq("ready")
    expect(gate(report, "host_readiness")).to include("status" => "not_ready", "detail" => "host-specs failed")
    expect(gate(report, "staging_acceptance")).to include("status" => "blocked", "detail" => "an earlier gate is not ready")
    expect(gate(report, "production_approval")["status"]).to eq("blocked")
    expect(report["checks"].map { |c| c["id"] }).not_to include("staging_acceptance")

    ready = build(state(decisions: [ approve.call("production_approval") ]))
    expect(gate(ready, "staging_acceptance")["status"]).to eq("pending")
    expect(gate(ready, "production_approval")["status"]).to eq("blocked")
    expect(ready["outstanding"]).to include("Staging acceptance: needs a decision")
  end

  it "redacts secrets in command arguments, URLs and error output" do
    env = { "DB_PASS" => "s3cr3t-pass", "HOME" => "/home/me" }
    text = "cmd --token=abc123 --password hunter2 redis://user:pw@cache:6379 failed: auth s3cr3t-pass for /home/me"
    expect(described_class.redact(text, env))
      .to eq("cmd --token=[REDACTED] --password [REDACTED] redis://[REDACTED]@cache:6379 failed: auth [REDACTED] for /home/me")
  end

  it "escapes backslashes and pipes in table cells" do
    results = state["results"].merge("intake" => result(detail: "a|b \\| c\\\nnext"))
    expect(described_class.markdown(build(state(results)))).to include("| a\\|b \\\\\\| c\\\\ next |")
  end

  describe "report contents" do
    let(:policy) do
      { "suites" => { "host" => {
        "required" => [ { "file" => "spec/integration/upstream_security_spec.rb", "reason" => "LD-signature fix" } ],
        "pending_exceptions" => [ { "file" => "spec/a_spec.rb", "description" => "A skips in a host", "reason" => "standalone only",
                                    "owner" => "@team", "expires" => Date.new(2027, 6, 30) } ]
      } } }
    end

    def with_host_specs(counts)
      results = state["results"].merge(
        "intake" => result(facts: { "migrations" => [ "db/migrate/20261201000000_add_x.rb" ] }),
        "host-specs" => result(facts: { "examples" => { "spec/integration/upstream_security_spec.rb" => counts } })
      )
      build(state(results), policy: policy)
    end

    it "lists upstream migrations, required regressions and exception owners" do
      report = with_host_specs({ "passed" => 3, "failed" => 0, "pending" => 0 })
      expect(report["security"]).to eq([ { "file" => "spec/integration/upstream_security_spec.rb", "reason" => "LD-signature fix",
                                            "status" => "passed", "counts" => { "passed" => 3, "failed" => 0, "pending" => 0 } } ])
      md = described_class.markdown(report)
      expect(md).to include("## Upstream migrations\n\n- `db/migrate/20261201000000_add_x.rb`",
                            "| `spec/integration/upstream_security_spec.rb` | LD-signature fix | passed | 3 / 0 / 0 |",
                            "| `spec/a_spec.rb` | A skips in a host | @team | 2027-06-30 |")
      expect(report).to include("verdict" => "passed")
    end

    it "blocks on a required regression that failed or never passed" do
      expect(with_host_specs({ "passed" => 2, "failed" => 1, "pending" => 0 })["blockers"])
        .to include("spec/integration/upstream_security_spec.rb (required regression) failed")
      expect(with_host_specs({ "passed" => 0, "failed" => 0, "pending" => 2 })["verdict"]).to eq("failed")
    end

    it "blocks when a required regression has pending examples, or is missing from a suite that passed" do
      expect(with_host_specs({ "passed" => 2, "failed" => 0, "pending" => 1 })["blockers"])
        .to eq([ "spec/integration/upstream_security_spec.rb (required regression) has pending examples" ])
      expect(with_host_specs(nil)["blockers"]).to eq([ "spec/integration/upstream_security_spec.rb (required regression) not run" ])
    end

    it "blocks when the policy exempts the host suite, even with an older result" do
      counts = { "spec/integration/upstream_security_spec.rb" => { "passed" => 3, "failed" => 0, "pending" => 0 } }
      results = state["results"].merge("host-specs" => result(facts: { "examples" => counts }))
      report = build(state(results), policy: policy, not_applicable: { "host-specs" => "no host here" })
      expect(report).to include("verdict" => "failed", "publishable" => false,
                                "blockers" => [ "spec/integration/upstream_security_spec.rb (required regression) not run" ])
    end

    it "says what is missing before the steps ran" do
      report = build(state({}), policy: policy)
      expect(report["security"].first["status"]).to eq("not run")
      expect(report).to include("verdict" => "incomplete", "blockers" => [])
      expect(described_class.markdown(report)).to include("Not recorded: run `intake` with `--from`.")
    end
  end

  it "loads the repository's real policy, dates included" do
    policy = described_class.load_policy(File.expand_path("../../..", __dir__))
    expect(described_class.exceptions(policy)).to all(include("owner" => a_string_starting_with("@"), "expires" => /\A\d{4}-\d{2}-\d{2}\z/))
  end

  it "keeps reviewer notes when the report is rendered again" do
    first = described_class.markdown(build(state))
    edited = first.sub(described_class::NOTES_PLACEHOLDER, "Checked the LD-signature spec by hand. -- @reviewer")
    notes = described_class.reviewer_notes(edited)
    expect(notes).to eq("Checked the LD-signature spec by hand. -- @reviewer")
    expect(described_class.markdown(build(state), notes: notes)).to eq(edited)
  end

  describe "through bin/upgrade" do
    let(:out) { StringIO.new }
    let(:err) { StringIO.new }
    let(:outcomes) { Hash.new { |_h, step| { "status" => "passed", "detail" => "#{step} ok" } } }
    let(:fixed_inputs) { ->(**) { inputs } }

    def upgrade(*argv, clock: -> { Time.utc(2026, 12, 14, 12) }, env: {})
      NewsmastUpgrade::CLI.new(gem_root: @gem, out: out, err: err, runner: ->(step, _c) { outcomes[step] }, inputs: fixed_inputs, search: -> { },
                               clock: clock, env: env, tool: ->(_) { true }).run(argv)
    end

    def run_dir = Dir.glob(File.join(@gem, "tmp/upgrade/4.7.8/*")).first

    around do |example|
      Dir.mktmpdir do |gem|
        @gem = gem
        example.run
      end
    end

    it "keeps failures and stale results visible after resuming, and re-renders the same report" do
      upgrade("plan", "--from", "4.7.7", "--to", "4.7.8")
      upgrade("prepare", "--to", "4.7.8")
      outcomes["method-drift"] = { "status" => "failed", "detail" => "Account#foo changed upstream" }
      upgrade("analyze", "--to", "4.7.8", env: { "DB_PASS_UNUSED" => "x" })

      upgrade("report", "--to", "4.7.8")
      first = File.read(File.join(run_dir, "report.json"))
      upgrade("report", "--to", "4.7.8", clock: -> { Time.utc(2027, 1, 1) })
      expect(File.read(File.join(run_dir, "report.json"))).to eq(first)

      out.truncate(0)
      upgrade("status", "--to", "4.7.8")
      expect(out.string).to include("FAILED", "method-drift", "Account#foo changed upstream", "Blocker: method-drift failed",
                                    "Gate gem_release          not_ready")
      expect(Dir.children(run_dir)).to contain_exactly("state.json", "lock", "commands.jsonl", "report.json", "report.md")
    end

    it "records decisions with who and why, and redacts the note" do
      upgrade("plan", "--to", "4.7.8")
      expect(upgrade("decide", "--to", "4.7.8", "--gate", "staging_acceptance", "--decision", "approved", "--by", "@qa",
                     "--note", "smoke checks passed, see https://bot:t0ken@ci.example/run/1")).to eq(0)
      expect(upgrade("decide", "--to", "4.7.8", "--gate", "host_readiness", "--decision", "approved", "--by", "@qa",
                     "--note", "x")).to eq(2)
      expect(upgrade("decide", "--to", "4.7.8", "--gate", "staging_acceptance", "--decision", "approved")).to eq(2)
      decisions = JSON.parse(File.read(File.join(run_dir, "state.json")))["decisions"]
      expect(decisions).to eq([ { "gate" => "staging_acceptance", "decision" => "approved", "by" => "@qa",
                                  "note" => "smoke checks passed, see https://[REDACTED]@ci.example/run/1",
                                  "at" => "2026-12-14T12:00:00Z", "gem_commit" => "abc",
                                  "inputs_fingerprint" => described_class.decision_fingerprint(inputs, { "pristine" => nil, "host" => nil }) } ])
    end

    it "skips checks the policy marks not applicable and lets later steps run" do
      FileUtils.mkdir_p(File.join(@gem, "config"))
      File.write(File.join(@gem, "config/upgrade_policy.yml"),
                 "version: 1\nupgrade_steps:\n  not_applicable:\n    - step: override-drift\n      reason: no overrides\n")
      upgrade("plan", "--to", "4.7.8")
      upgrade("prepare", "--to", "4.7.8")
      expect(upgrade("analyze", "--to", "4.7.8")).to eq(0)
      expect(out.string).to include("N/A     override-drift  no overrides")
      expect(upgrade("verify", "--to", "4.7.8")).to eq(0)
    end
  end
end
