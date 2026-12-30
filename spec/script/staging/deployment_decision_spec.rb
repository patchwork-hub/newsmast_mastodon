# frozen_string_literal: true

require "json"
require "stringio"
require "tmpdir"
require "yaml"
require_relative "../../../script/staging/deployment_decision"
require_relative "../../../script/staging/run_smoke_checks"

RSpec.describe StagingSmoke::DeploymentDecision do
  around { |example| Dir.mktmpdir { |dir| @dir = File.realpath(dir); example.run } }

  let(:out) { StringIO.new }
  let(:now) { Time.utc(2026, 12, 17, 12) }
  let(:gem_source) { { "type" => "git", "tag" => "v4.7.7.1", "revision" => "a" * 40 } }
  let(:revision) do
    { "schema_version" => 1, "recorded_at" => "2026-12-16T11:00:00Z", "web_domain" => "staging.example.com", "mastodon_version" => "4.7.7",
      "host_revision" => "c" * 40, "gem_version" => "4.7.7.1", "gem_source" => gem_source, "files_installed" => true, "pending_migrations" => 0 }
  end
  let(:smoke) do
    { "schema_version" => 1, "kind" => "staging", "verdict" => "passed", "checked_at" => "2026-12-16T12:00:00Z", "mismatches" => [], "revision" => revision,
      "deployment" => { "environment" => "staging", "url" => "https://staging.example.com", "mastodon_version" => "4.7.7", "gem_tag" => "v4.7.7.1",
                        "host_revision" => "c" * 40, "approved_by" => "@operator", "approved_at" => "2026-12-16T10:00:00Z" },
      "checks" => [ { "id" => "post", "title" => "A post is published", "status" => "passed" }, { "id" => "app", "title" => "App sign-in", "status" => "not_applicable" } ],
      "manual" => StagingSmoke::MANUAL }
  end
  let(:production_revision) { revision.merge("recorded_at" => "2026-12-17T09:10:00Z", "web_domain" => "example.com", "host_revision" => "d" * 40) }
  let(:health) do
    [ sample("2026-12-17T08:00:00Z", processed: 1000, failed: 20), sample("2026-12-17T08:30:00Z", processed: 2000, failed: 40),
      sample("2026-12-17T09:10:00Z", processed: 2500, failed: 50), sample("2026-12-17T09:45:00Z", processed: 4500, failed: 90) ]
  end
  # Filled in completely, up to a confirmed production deployment.
  let(:record) do
    start
    done = ->(at) { { "result" => "passed", "note" => "Seen", "by" => "@tester", "at" => at } }
    data = YAML.safe_load_file(path("record.yml"))
    data["manual_checks"].each { |entry| entry.merge!(done.call("2026-12-16T13:00:00Z")) }
    data["after_deployment"]["checks"].each { |entry| entry.merge!(done.call("2026-12-17T09:50:00Z")) }
    data["after_deployment"].merge!("deployed_at" => "2026-12-17T09:00:00Z", "web_errors" => done.call("2026-12-17T09:50:00Z"),
                                    "outcome" => { "decision" => "keep", "by" => "@operator", "at" => "2026-12-17T10:00:00Z" })
    data.merge(
      "staging_decision" => { "decision" => "go", "by" => "@operator", "at" => "2026-12-16T14:00:00Z" },
      "restore_rehearsal" => done.call("2026-12-16T15:00:00Z"), "production_backup" => done.call("2026-12-17T08:00:00Z"),
      "production" => { "url" => "https://example.com", "host_revision" => "d" * 40 },
      "rollback" => { "owner" => "@oncall", "gem_tag" => "v4.7.6.3", "host_revision" => "e" * 40, "steps" => [ "Restore the backup", "Deploy the old image" ] },
      "restart_steps" => [ "Restart web, Sidekiq and streaming" ],
      "production_decision" => { "decision" => "go", "by" => "@operator", "at" => "2026-12-17T08:30:00Z" }
    )
  end

  def sample(at, processed:, failed:, latency: 1, **changes)
    { "schema_version" => 1, "recorded_at" => at, "web_domain" => "example.com", "mastodon_version" => "4.7.7", "web_health" => 200, "pending_migrations" => 0, "search" => "green",
      "sidekiq" => { "processes" => 1, "missing_queues" => [], "processed" => processed, "failed" => failed, "queues" => { "default" => { "size" => 1, "latency" => latency } } } }.merge(changes.transform_keys(&:to_s))
  end

  def path(name) = File.join(@dir, name)

  def start(report = smoke)
    File.write(path("smoke.json"), JSON.generate(report))
    described_class.run([ "start", "--smoke", path("smoke.json"), "--record", path("record.yml") ], out: out, now: now)
  end

  def check(stage, data = record, production: production_revision, samples: health)
    File.write(path("record.yml"), data.is_a?(String) ? data : YAML.dump(data))
    File.write(path("production.json"), JSON.generate(production))
    File.write(path("health.jsonl"), samples.map { |one| "#{JSON.generate(one)}\n" }.join)
    files = stage == "deployed" ? [ "--revision", path("production.json"), "--health", path("health.jsonl") ] : []
    described_class.run([ "check", "--stage", stage, "--smoke", path("smoke.json"), "--record", path("record.yml"), "--out", path("decision.md"), *files ], out: out, now: now)
  end

  def errors = out.string.lines(chomp: true).grep(/\A::error::/).map { |line| line.delete_prefix("::error::") }

  # A copy of the record with one value changed, or removed with :remove.
  def with(keys, value)
    copy = JSON.parse(JSON.generate(record))
    target = keys[0..-2].reduce(copy) { |part, key| part[key] }
    value == :remove ? target.delete(keys.last) : target[keys.last] = value
    copy
  end

  describe "start" do
    it "writes a record with the checks to do by hand and nothing filled in" do
      expect(start).to eq(0), out.string

      text = File.read(path("record.yml"))
      data = YAML.safe_load(text)
      expect(text).not_to match(/[&*]\d/)
      expect(data["manual_checks"].map { |entry| entry["check"] }).to eq(StagingSmoke::MANUAL)
      expect(data["deployment"]).to include("gem_tag" => "v4.7.7.1", "host_revision" => "c" * 40)
      %w[staging production deployed].each { |stage| expect(check(stage, text, samples: [])).to eq(1) }
    end

    it "never overwrites a record" do
      File.write(path("record.yml"), "mine")
      expect(start).to eq(2)
      expect(File.read(path("record.yml"))).to eq("mine")
    end

    {
      "a rehearsal" => [ { "kind" => "rehearsal" }, "rehearsal on a local host" ],
      "a mismatched deployment" => [ { "verdict" => "failed", "mismatches" => [ "The engine is 4.7.7.0" ] }, "The deployment didn't match: The engine is 4.7.7.0" ],
      "a failed check" => [ { "verdict" => "failed", "checks" => [ { "title" => "Search", "status" => "failed" } ] }, "Search: failed" ],
      "a failed check in a report that says passed" => [ { "checks" => [ { "title" => "Search", "status" => "failed" } ] }, "Search: failed" ],
      "a report without checks" => [ { "checks" => [] }, "Its verdict is" ],
      "a deployment nobody approved" => [ { "deployment" => { "environment" => "staging" } }, "approved_by is missing" ]
    }.each do |name, (change, message)|
      it "refuses #{name}" do
        expect(start(smoke.merge(change))).to eq(2)
        expect(out.string).to include(message)
        expect(File).not_to exist(path("record.yml"))
      end
    end
  end

  it "completes every stage of a full record" do
    %w[staging production deployed].each { |stage| expect(check(stage)).to eq(0), out.string }

    expect(out.string).to include("bin/upgrade decide --to 4.7.7 --gate staging_acceptance", "--gate production_approval", "::warning::Production will run the host commit")
    expect(File.read(path("decision.md"))).to include("# Go/no-go for v4.7.7.1: deployed complete", "| Production | go | @operator | 2026-12-17T08:30:00Z |", "@oncall goes back to v4.7.6.3", "1. Restore the backup")
  end

  it "reads unquoted times" do
    expect(check("staging", YAML.dump(record).gsub(/at: '([^']+)'/, 'at: \1'))).to eq(0), out.string
  end

  it "accepts staging before anything about production is filled in, and never the other way round" do
    later = %w[restore_rehearsal production production_backup rollback restart_steps production_decision after_deployment].reduce(record) { |data, key| data.except(key) }
    expect(check("staging", later)).to eq(0), out.string
    expect(check("production", later)).to eq(1)
    expect(check("production", with(%w[staging_decision decision], ""))).to eq(1)
    expect(errors.last).to eq("Staging decision: staging_decision: no decision yet")
  end

  it "doesn't count a record for another report" do
    record
    File.write(path("smoke.json"), JSON.generate(smoke.merge("checked_at" => "2026-12-16T12:30:00Z")))
    expect(check("staging")).to eq(1)
    expect(errors).to eq([ "Smoke checks: The report isn't the one this record was started for. Start a new record" ])
  end

  describe "what blocks" do
    {
      "a manual check that isn't done" => [ "staging", [ "manual_checks", 0, "result" ], "", "not done yet" ],
      "a failed manual check" => [ "staging", [ "manual_checks", 0, "result" ], "failed", "failed: Seen" ],
      "an unknown result" => [ "staging", [ "manual_checks", 0, "result" ], "ok", "the result must be" ],
      "a check without a note" => [ "staging", [ "manual_checks", 0, "note" ], "", "the note must say what was checked" ],
      "a check by nobody" => [ "staging", [ "manual_checks", 0, "by" ], "", "must name a person" ],
      "a removed check" => [ "staging", [ "manual_checks", 0 ], :remove_entry, "no longer lists" ],
      "a check from before the deployment" => [ "staging", [ "manual_checks", 0, "at" ], "2026-12-16T09:00:00Z", "is before what it depends on" ],
      "a no-go" => [ "staging", %w[staging_decision decision], "no-go", "staging_decision: no-go by @operator" ],
      "a staging decision from before the last check" => [ "staging", %w[staging_decision at], "2026-12-16T12:30:00Z", "is before what it depends on" ],
      "a decision in the future" => [ "staging", %w[staging_decision at], "2026-12-18T12:00:00Z", "is in the future" ],
      "no restore rehearsal" => [ "production", %w[restore_rehearsal result], "", "restore_rehearsal: not done yet" ],
      "a restore rehearsal that doesn't apply" => [ "production", %w[restore_rehearsal result], "not_applicable", "restore_rehearsal: not applicable" ],
      "no backup" => [ "production", %w[production_backup], :remove, "production_backup is missing" ],
      "an old backup" => [ "production", %w[production_backup at], "2026-12-16T08:00:00Z", "more than a day before" ],
      "no rollback owner" => [ "production", %w[rollback owner], "", "rollback.owner must name a person" ],
      "a rollback to the same release" => [ "production", %w[rollback gem_tag], "v4.7.7.1", "is the release being deployed" ],
      "no rollback steps" => [ "production", %w[rollback steps], [], "rollback.steps must list" ],
      "no restart steps" => [ "production", %w[restart_steps], [ "" ], "restart_steps must list" ],
      "staging as the production host" => [ "production", %w[production url], "https://staging.example.com/", "production.url is the staging host" ],
      "no production decision" => [ "production", %w[production_decision decision], "", "production_decision: no decision yet" ],
      "a production decision from before the staging one" => [ "production", %w[production_decision at], "2026-12-16T13:30:00Z", "is before what it depends on" ],
      "a deployment from before the go" => [ "deployed", %w[after_deployment deployed_at], "2026-12-17T08:20:00Z", "is before what it depends on" ],
      "more web errors" => [ "deployed", %w[after_deployment web_errors result], "failed", "web_errors: failed" ],
      "a failed check after the deployment" => [ "deployed", [ "after_deployment", "checks", 0, "result" ], "failed", "failed: Seen" ],
      "a decision to roll back" => [ "deployed", %w[after_deployment outcome decision], "roll back", "after_deployment.outcome: roll back by @operator" ]
    }.each do |name, (stage, keys, value, message)|
      it "blocks #{stage} on #{name}" do
        data = value == :remove_entry ? record.merge("manual_checks" => record["manual_checks"].drop(1)) : with(keys, value)
        expect(check(stage, data)).to eq(1)
        expect(errors.join("\n")).to include(message)
        expect(File.read(path("decision.md"))).to include("#{stage} blocked")
      end
    end
  end

  describe "the production host" do
    {
      "another engine" => [ { "gem_version" => "4.7.7.0" }, "Production's engine is" ],
      "a moved tag" => [ { "gem_source" => { "type" => "git", "tag" => "v4.7.7.1", "revision" => "b" * 40 } }, "Production's engine source is" ],
      "another host commit" => [ { "host_revision" => "c" * 40 }, "Production's host commit is" ],
      "pending migrations" => [ { "pending_migrations" => 1 }, "Production's pending migrations is 1" ],
      "a record from before the deployment" => [ { "recorded_at" => "2026-12-17T08:50:00Z" }, "is before what it depends on" ]
    }.each do |name, (change, message)|
      it "blocks on #{name}, and names the rollback owner" do
        expect(check("deployed", production: production_revision.merge(change))).to eq(1)
        expect(errors.join("\n")).to include(message)
        expect(out.string).to include("Not confirmed. Tell @oncall")
      end
    end

    it "blocks without the files from production" do
      File.write(path("record.yml"), YAML.dump(record))
      expect(described_class.run([ "check", "--stage", "deployed", "--smoke", path("smoke.json"), "--record", path("record.yml") ], out: out, now: now)).to eq(1)
      expect(errors.join("\n")).to include("The revision file from production is missing", "0 samples since the deployment")
    end
  end

  describe "health" do
    def last(**changes) = [ *health[0..2], sample("2026-12-17T09:45:00Z", processed: 4500, failed: 90, **changes) ]

    it "blocks on a host that isn't healthy" do
      sidekiq = { "processes" => 0, "missing_queues" => [ "push" ], "processed" => 4500, "failed" => 90, "queues" => {} }
      expect(check("deployed", samples: last(web_health: "Errno::ECONNREFUSED", pending_migrations: 1, search: "red", mastodon_version: "4.7.6", sidekiq: sidekiq))).to eq(1)
      expect(errors.size).to eq(6), errors.join("\n")
    end

    it "blocks when more jobs fail than before, or a queue falls behind" do
      expect(check("deployed", samples: last(failed: 450, latency: 300))).to eq(1)
      expect(errors).to eq([ "Health, errors and queues: 20.0% of the jobs failed since the deployment; before it was 2.0%",
                             "Health, errors and queues: The default queue is 300 seconds behind; before the deployment it was at most 1" ])
    end

    it "accepts a host that was already like that" do
      samples = health.map.with_index { |one, index| sample(one["recorded_at"], processed: 1000 * (index + 1), failed: 200 * (index + 1), latency: 300) }
      expect(check("deployed", samples: samples)).to eq(0), out.string
    end

    it "blocks when no job finished, or the counters were reset" do
      expect(check("deployed", samples: last(processed: 10, failed: 0))).to eq(1)
      expect(errors.join).to include("finished no jobs since the deployment")
    end

    it "needs samples from both sides, long enough after the deployment and from the same host" do
      expect(check("deployed", samples: health[1..2])).to eq(1)
      expect(errors.grep(/Health: 1 samples/).size).to eq(2)
      expect(errors.join).to include("at least 30 minutes after")

      expect(check("deployed", samples: [ *health, health.last.merge("web_domain" => "staging.example.com") ])).to eq(1)
      expect(errors.last).to include("samples come from staging.example.com, not from example.com")
    end
  end

  describe "files" do
    it "says how to fix a name without quotes" do
      record
      expect(check("staging", "schema_version: 1\nstaging_decision:\n  by: @operator\n")).to eq(2)
      expect(out.string).to include("need quotes")
    end

    it "refuses a record that it didn't start, and an unknown command" do
      record
      expect(check("staging", "- 1")).to eq(2)
      expect(described_class.run([ "approve" ], out: out)).to eq(2)
      expect(described_class.run([ "check", "--stage", "staging" ], out: out)).to eq(2)
      expect(out.string).to include("Use `start` or `check`", "--smoke, --record")
    end

    it "keeps a note inside its table cell" do
      expect(check("staging", with([ "manual_checks", 0, "note" ], "a|b\n\\c"))).to eq(0)
      expect(File.read(path("decision.md"))).to include('| a\|b \\\\c |')
    end
  end
end
