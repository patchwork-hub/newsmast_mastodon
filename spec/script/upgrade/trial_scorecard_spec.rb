# frozen_string_literal: true

require "fileutils"
require "json"
require "stringio"
require "tmpdir"
require "yaml"
require_relative "../../../script/upgrade/trial_scorecard"

RSpec.describe NewsmastUpgrade::TrialScorecard do
  root = File.expand_path("../../..", __dir__)

  describe "the records in this repository" do
    it "are valid, and the scorecard shows them" do
      dir = File.join(root, described_class::DIRECTORY)
      records = described_class.load(dir)
      expect(records.flat_map(&:errors)).to eq([])
      expect(File.read(File.join(dir, "scorecard.md"))).to eq(described_class.markdown(records, described_class.decision(dir))), "run `ruby script/upgrade/trial_scorecard.rb scorecard`"
    end
  end

  around { |example| Dir.mktmpdir { |dir| @dir = File.realpath(dir); example.run } }

  let(:commit) { "a" * 40 }

  def trial(*argv)
    out = StringIO.new
    [ described_class.run([ *argv, "--dir", File.join(@dir, "trial") ], out: out), out.string ]
  end

  # What bin/upgrade leaves behind.
  def run_dir(to = "4.7.8", id: "20270104T090000Z-abc123", verdict: "passed", dirty: false, commands: nil)
    dir = File.join(@dir, "run", to, id)
    FileUtils.mkdir_p(File.join(dir, "work"))
    commands ||= [ [ "plan", 0 ], [ "prepare", 1 ], [ "prepare", 0 ], [ "analyze", nil ], [ "analyze", 0 ], [ "verify", 0 ], [ "report", 0 ] ]
    log = commands.each_with_index.map do |(command, code), index|
      { "command" => command, "started_at" => "2027-01-04T09:%02d:00Z" % (index * 2), "finished_at" => "2027-01-04T09:%02d:00Z" % (index * 2 + 1), "exit_code" => code }
    end
    File.write(File.join(dir, "commands.jsonl"), log.map { |entry| "#{JSON.generate(entry)}\n" }.join)
    checks = [ { "id" => "fetch", "status" => "passed" }, { "id" => "host-specs", "status" => verdict == "passed" ? "passed" : "failed", "detail" => "/Users/someone/secret" } ]
    report = { "schema_version" => 1, "run_id" => id, "from" => "4.7.7", "target" => to, "verdict" => verdict, "publishable" => verdict == "passed" && !dirty,
               "checks" => checks, "inputs" => { "gem" => { "commit" => commit, "dirty" => dirty } } }
    File.write(File.join(dir, "report.json"), JSON.generate(report))
    dir
  end

  def path(to = "4.7.8") = File.join(@dir, "trial", "#{to}.yml")
  def record(to = "4.7.8") = YAML.safe_load_file(path(to))

  def edit(to = "4.7.8")
    data = record(to)
    yield data
    File.write(path(to), YAML.dump(data))
  end

  def link(name) = "https://github.com/example/gem/actions/runs/#{name}"

  # A record as an operator completes it.
  def complete(to = "4.7.8", **run)
    expect(trial("add", "--run-dir", run_dir(to, **run)).first).to eq(0)
    edit(to) do |data|
      data.merge!("operator" => "@operator", "date" => "2027-01-05", "hands_on_minutes" => 45, "interventions" => [], "untested" => [ "LDAP sign-in" ], "findings" => [])
      data["deployed"] = { "mastodon_version" => "4.7.7", "host_commit" => commit, "gem_tag" => "v4.7.7.0", "gem_commit" => commit }
      data["target_commit"] = commit
      %w[as_documented reproducible].each { |key| data[key] = { "answer" => "yes", "note" => "" } }
      %w[resume_check stale_check].each { |key| data[key] = { "result" => "passed", "note" => "Stopped verify, then ran it again" } }
      data["evidence"].each_key { |key| data["evidence"][key] = { "result" => "passed", "link" => link(1) } }
      data["staging"] = { "kind" => "real", "result" => "passed", "link" => link(2), "note" => "", "outstanding" => [] }
      yield data if block_given?
    end
  end

  def finding(...) = self.class.finding(...)

  def self.finding(**values)
    { "kind" => "false_pass", "summary" => "Search was empty", "same_inputs" => true, "root_cause" => "No index", "issue" => "https://github.com/example/gem/issues/1",
      "owner" => "@owner", "resolution" => "Fixed in v4.7.8.1", "reached_staging" => true, "material_fix" => false }.merge(values.transform_keys(&:to_s))
  end

  describe "add" do
    it "takes from the run what the CLI knows, and leaves the rest open" do
      expect(trial("add", "--run-dir", run_dir)).to match([ 0, /4\.7\.8\.yml/ ])

      expect(record).to include("release" => { "from" => "4.7.7", "to" => "4.7.8" }, "operator" => nil, "findings" => nil)
      expect(record["runs"]).to eq([ {
        "run_id" => "20270104T090000Z-abc123", "cli_commit" => commit, "uncommitted_changes" => false, "verdict" => "passed", "publishable" => true,
        "commands" => [ "plan: 0", "prepare: 1", "prepare: 0", "analyze: interrupted", "analyze: 0", "verify: 0", "report: 0" ],
        "minutes" => 7, "repeated" => %w[prepare analyze], "not_passed" => []
      } ])
      # Paths and other details of someone's computer stay out of the repository.
      expect(File.read(path)).not_to include("someone")
    end

    it "adds another run of the same release to its record, and keeps what people filled in" do
      complete
      trial("add", "--run-dir", run_dir(id: "20270105T090000Z-def456", verdict: "failed"))
      trial("add", "--run-dir", run_dir(id: "20270105T090000Z-def456"))

      expect(Dir.children(File.join(@dir, "trial"))).to eq([ "4.7.8.yml" ])
      expect(record["runs"].map { |run| run.values_at("run_id", "verdict") }).to eq([ %w[20270104T090000Z-abc123 passed], %w[20270105T090000Z-def456 passed] ])
      expect(record["hands_on_minutes"]).to eq(45)
    end

    it "refuses a run without a report or with one it can't read" do
      dir = run_dir
      File.write(File.join(dir, "report.json"), JSON.generate("schema_version" => 9))
      expect(trial("add", "--run-dir", dir)).to match([ 2, /schema_version 1/ ])
      FileUtils.rm(File.join(dir, "report.json"))
      expect(trial("add", "--run-dir", dir)).to match([ 2, /bin\/upgrade report/ ])
      expect(File).not_to exist(path)
    end
  end

  describe "check" do
    it "passes for a complete record" do
      complete
      expect(trial("check")).to eq([ 0, "4.7.8: complete\n" ])
    end

    it "names everything that is still open in a new record" do
      trial("add", "--run-dir", run_dir)
      code, text = trial("check")
      expect(code).to eq(1)
      expect(text).to include("operator", "date", "hands_on_minutes", "deployed.gem_commit", "target_commit", "resume_check.result", "evidence.merged_ci.result", "staging.kind", "untested", "findings")
    end

    {
      "the previous version isn't the deployed one" => [ ->(data) { data["deployed"]["mastodon_version"] = "4.7.6" }, "The host ran 4.7.6, but the run started from 4.7.7" ],
      "the gem tag is for another version" => [ ->(data) { data["deployed"]["gem_tag"] = "v4.7.6.0" }, "deployed.gem_tag v4.7.6.0 isn't a release for Mastodon 4.7.7" ],
      "the last run had changes that weren't committed" => [ ->(data) { data["runs"].last["uncommitted_changes"] = true }, "The last run had uncommitted changes" ],
      "the CLI passed what CI didn't" => [ ->(data) { data["evidence"]["merged_ci"]["result"] = "failed" }, "bin/upgrade passed, but merged_ci failed: add a finding" ],
      "the CLI passed what staging didn't" => [ ->(data) { data["staging"]["result"] = "failed" }, "bin/upgrade passed, but staging failed: add a finding" ],
      "the CLI blocked what everything else passed" => [ ->(data) { data["runs"].last["verdict"] = "failed" }, "bin/upgrade ended with failed, but everything else passed: add a finding" ],
      "a note is missing for a no" => [ ->(data) { data["as_documented"]["answer"] = "no" }, "as_documented.note: say why not" ]
    }.each do |name, (change, message)|
      it "is incomplete when #{name}" do
        complete(&change)
        code, text = trial("check")
        expect([ code, text ]).to match([ 1, /#{Regexp.escape(message)}/ ])
      end
    end

    it "accepts a contradiction that a finding explains, and needs every false pass investigated" do
      failed = ->(data) { data["evidence"]["merged_ci"]["result"] = "failed" }
      complete { |data| failed.call(data); data["findings"] = [ finding ] }
      expect(trial("check").first).to eq(0)

      edit { |data| data["findings"] = [ finding(root_cause: nil, owner: nil) ] }
      expect(trial("check")).to match([ 1, /findings 1: root_cause.*findings 1: owner/m ])
    end

    {
      "a version that isn't newer" => [ ->(data) { data["release"]["from"] = "4.7.8" }, "release.from must be older than release.to" ],
      "an unknown field" => [ ->(data) { data["notes"] = "x" }, "unknown field notes" ],
      "a missing field" => [ ->(data) { data.delete("staging") }, "staging is missing" ],
      "an unknown result" => [ ->(data) { data["resume_check"]["result"] = "ok" }, "resume_check.result must be passed, failed or not_performed" ],
      "a rehearsal as staging evidence" => [ ->(data) { data["staging"]["kind"] = "local" }, "staging.kind must be real, rehearsal or none" ],
      "a false pass on other inputs" => [ ->(data) { data["findings"] = [ finding(same_inputs: false) ] }, "findings 1: other inputs make it a scope_difference, not a false_pass" ],
      "a link to another place" => [ ->(data) { data["staging"]["link"] = "https://staging.example.org/x" }, "staging.link must be a link to github.com" ],
      "an address in a note" => [ ->(data) { data["staging"]["note"] = "see https://staging.example.org" }, "staging.note has an address of a server" ],
      "a password in a note" => [ ->(data) { data["interventions"] = [ "ran it with --password hunter22" ] }, "interventions.0 has what looks like a password or a token" ],
      "an email address" => [ ->(data) { data["operator"] = "jane@example.com" }, "operator must be a GitHub login" ],
      "a path of somebody's computer" => [ ->(data) { data["untested"] = [ "/Users/jane/host" ] }, "untested.0 has a path of somebody's computer" ]
    }.each do |name, (change, message)|
      it "refuses #{name}" do
        complete(&change)
        code, text = trial("check")
        expect([ code, text ]).to match([ 2, /#{Regexp.escape(message)}/ ])
        expect(trial("scorecard").first).to eq(2)
      end
    end

    it "refuses a record under another version's name" do
      complete
      FileUtils.mv(path, path("4.7.9"))
      expect(trial("check")).to match([ 2, /4\.7\.9: the file must be named 4\.7\.8\.yml/ ])
    end
  end

  describe "scorecard" do
    def scorecard
      expect(trial("scorecard").first).to eq(0)
      File.read(File.join(@dir, "trial/scorecard.md"))
    end

    it "has open rows before the first release" do
      expect(scorecard).to include("| 1 | | | | | | |", "| 4, if needed | | | | | | |", "0 of 3 releases are complete")
    end

    it "sorts releases by version and doesn't count an incomplete one" do
      complete("4.7.10")
      trial("add", "--run-dir", run_dir("4.7.9"))
      text = scorecard
      expect(text).to include("1 of 3 releases are complete", "| 1 | [4.7.7 to 4.7.9](4.7.9.yml) | passed |", "incomplete")
      expect(text).to include("| 2 | [4.7.7 to 4.7.10](4.7.10.yml) | passed | CI passed, staging passed | 45 min | none | complete |")
    end

    it "asks for the review after the third release" do
      %w[4.7.8 4.7.9 4.8.0].each { |to| complete(to) }
      expect(scorecard).to include("3 of 3 releases are complete", "The review is due", "Nothing recorded asks for a fourth release")
    end

    {
      "a false pass" => [ ->(data) { data["findings"] = [ finding ] }, "4.7.10 has a false pass" ],
      "a fix that needs proof" => [ ->(data) { data["findings"] = [ finding(kind: "cli_defect", material_fix: true) ] }, "4.7.10 led to a fix that no later release has tried" ],
      "no real staging" => [ ->(data) { data["staging"].merge!("kind" => "rehearsal", "note" => "The server was down") }, "4.7.10 has no result from the real staging" ]
    }.each do |name, (change, reason)|
      it "gives #{name} as a reason for a fourth release" do
        %w[4.7.8 4.7.9].each { |to| complete(to) }
        complete("4.7.10", &change)
        expect(scorecard).to include("Reasons for a fourth release", reason)
      end
    end

    it "asks whether upgrades were too similar, and for an interruption that nobody tried" do
      %w[4.7.8 4.7.9 4.7.10].each { |to| complete(to) { |data| data["resume_check"]["result"] = "not_performed" } }
      expect(scorecard).to include("All upgrades are within Mastodon 4.7", "No release has a passed resume_check")
    end

    it "shows the team's decision, and refuses one before the third release" do
      decide = -> { File.write(File.join(@dir, "trial/decision.yml"), { "decision" => "Keep running it by hand", "by" => "@team-lead", "on" => "2027-03-01", "note" => "" }.to_yaml) }
      %w[4.7.8 4.7.9].each { |to| complete(to) }
      decide.call
      expect(trial("scorecard")).to match([ 2, /decision.yml: 2 of 3 releases are complete/ ])
      complete("4.8.0")
      expect(scorecard).to include("**Keep running it by hand** (@team-lead, 2027-03-01)")
    end
  end
end
