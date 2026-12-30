# frozen_string_literal: true

require "fileutils"
require "open3"
require "stringio"
require "tmpdir"
require_relative "../../../script/upgrade/cli"

RSpec.describe NewsmastUpgrade::CLI do
  let(:out) { StringIO.new }
  let(:err) { StringIO.new }
  let(:outcomes) { Hash.new { |_h, step| { "status" => "passed", "detail" => "#{step} ok" } } }
  let(:runner) { ->(step, _context) { outcomes[step] } }
  let(:clock) { -> { Time.utc(2026, 12, 14, 12, 0, 0) } }

  def git(repo, *args)
    output, error, status = Open3.capture3("git", "-C", repo, "-c", "user.name=spec", "-c", "user.email=spec@example.test",
                                           "-c", "commit.gpgsign=false", *args)
    raise "git #{args.join(' ')} failed: #{error}" unless status.success?

    output
  end

  def cli(**options)
    described_class.new(gem_root: @gem, out: out, err: err, runner: runner, clock: clock, env: {}, tool: ->(_) { true }, search: -> { }, **options)
  end

  def upgrade(*argv, **options) = cli(**options).run(argv)

  def run_id = Dir.children(File.join(@gem, "tmp/upgrade/4.7.8")).first

  def state = JSON.parse(File.read(File.join(@gem, "tmp/upgrade/4.7.8", run_id, "state.json")))

  def report = JSON.parse(File.read(File.join(@gem, "tmp/upgrade/4.7.8", run_id, "report.json")))

  def write_gemspec(target)
    File.write(File.join(@gem, "newsmast_mastodon.gemspec"), <<~RUBY)
      Gem::Specification.new do |s|
        s.name = "newsmast_mastodon"
        s.version = "#{target}.0"
        s.summary = "spec"
        s.authors = [ "spec" ]
        s.metadata["mastodon_version_requirement"] = "#{target}"
      end
    RUBY
  end

  def pass_everything
    expect(upgrade("prepare", "--to", "4.7.8")).to eq(0)
    expect(upgrade("analyze", "--to", "4.7.8")).to eq(0)
    expect(upgrade("verify", "--to", "4.7.8")).to eq(0)
  end

  around do |example|
    Dir.mktmpdir do |gem|
      @gem = gem
      git(gem, "init", "-q")
      File.write(File.join(gem, ".gitignore"), "/tmp/\n")
      write_gemspec("4.7.8")
      FileUtils.mkdir_p(File.join(gem, "config"))
      File.write(File.join(gem, "config/upgrade_policy.yml"), "version: 1\n")
      git(gem, "add", "-A")
      git(gem, "commit", "-qm", "gem")
      git(gem, "tag", "v4.7.7.0")
      git(gem, "tag", "v4.7.7.1")
      git(gem, "switch", "-qc", "akp/upgrade-4.7.8")
      example.run
    end
  end

  describe "parsing" do
    it "rejects unknown commands, invalid versions, a backwards range and unknown steps" do
      expect(upgrade("deploy", "--to", "4.7.8")).to eq(2)
      expect(upgrade("plan", "--to", "4.7")).to eq(2)
      expect(err.string).to include("--to 4.7 is not a Mastodon version")
      expect(upgrade("plan", "--from", "4.7.8", "--to", "4.7.7")).to eq(2)
      expect(upgrade("plan")).to eq(2)
      expect(upgrade("analyze", "--to", "4.7.8", "--only", "host-specs")).to eq(2)
      expect(err.string).to include("analyze has no step host-specs")
      expect(upgrade("status", "--to", "4.7.8", "extra")).to eq(2)
    end

    it "accepts a leading v" do
      expect(upgrade("plan", "--from", "v4.7.7", "--to", "v4.7.8")).to eq(0)
      expect(state).to include("from" => "4.7.7", "target" => "4.7.8")
    end
  end

  describe "plan" do
    it "records inputs without credentials, and proposes the next command" do
      write_gemspec("4.7.7")
      git(@gem, "commit", "-qam", "old target")
      ENV["DB_HOST"] = "db.internal"
      ENV["REDIS_URL"] = "redis://user:hunter2@cache.internal:6380/1"
      expect(upgrade("plan", "--from", "4.7.7", "--to", "4.7.8")).to eq(0)
      raw = File.read(File.join(@gem, "tmp/upgrade/4.7.8", run_id, "state.json"))
      expect(raw).not_to include("hunter2")
      expect(state.dig("inputs", "services")).to eq("postgres" => "db.internal:5432", "redis" => "cache.internal:6380")
      expect(state.dig("inputs", "gem")).to include("commit" => git(@gem, "rev-parse", "HEAD").strip, "dirty" => false)
      expect(state.dig("inputs", "policy_sha256", "config/upgrade_policy.yml")).to match(/\A\h{64}\z/)
      expect(state["schema_version"]).to eq(1)
      expect(out.string).to include("ACTION: The gemspec targets Mastodon 4.7.7", "Next: bin/upgrade prepare --to 4.7.8 --run #{run_id}")
    ensure
      ENV.delete("DB_HOST")
      ENV.delete("REDIS_URL")
    end

    it "reports the gem branch and the latest release on --from's line" do
      expect(upgrade("plan", "--from", "4.7.7", "--to", "4.7.8")).to eq(0)
      expect(out.string).to include("INFO: The gem checkout is on akp/upgrade-4.7.8.",
                                    "INFO: The latest gem release for Mastodon 4.7.7 here is v4.7.7.1.")
    end

    it "finds tools on PATH without a shell" do
      Dir.mktmpdir do |bin|
        File.write(File.join(bin, "redis-server"), "#!/bin/sh\n")
        File.chmod(0o755, File.join(bin, "redis-server"))
        File.write(File.join(bin, "psql"), "not executable")
        tool = described_class.new(gem_root: @gem, env: { "PATH" => bin }).method(:on_path?)
        expect(tool.call("redis-server")).to be(true)
        expect(tool.call("psql")).to be(false)
        expect(tool.call("x; touch #{bin}/pwned")).to be(false)
        expect(File).not_to exist(File.join(bin, "pwned"))
      end
    end

    it "blocks on a search engine that can't run, unless the policy says search doesn't apply" do
      broken = -> { "elasticsearch doesn't run here: no java" }
      expect(upgrade("plan", "--to", "4.7.8", search: broken)).to eq(3)
      expect(out.string).to include("BLOCKER: elasticsearch doesn't run here: no java. verify needs")

      File.write(File.join(@gem, "config/upgrade_policy.yml"), "upgrade_steps:\n  not_applicable:\n    - step: search\n      reason: none here\n")
      expect(upgrade("plan", "--to", "4.7.8", search: broken)).to eq(0)
    end

    it "flags work on the release line itself" do
      git(@gem, "switch", "-qc", "mastodon-4.7.8")
      upgrade("plan", "--to", "4.7.8")
      expect(out.string).to include("ACTION: The gem checkout is on the release line mastodon-4.7.8.")
    end

    it "blocks when the previous release is unknown or service tools are missing" do
      expect(upgrade("plan", "--from", "4.7.6", "--to", "4.7.8", tool: ->(name) { name != "redis-server" })).to eq(3)
      expect(out.string).to include("BLOCKER: No v4.7.6.N tag in this checkout", "BLOCKER: redis-server not on PATH")
    end

    it "leaves the gem and host trees unchanged, and blocks on a host at another version" do
      Dir.mktmpdir do |host|
        git(host, "init", "-q")
        FileUtils.mkdir_p(File.join(host, "lib/mastodon"))
        File.write(File.join(host, "lib/mastodon/version.rb"), "def major\n  4\nend\ndef minor\n  7\nend\ndef patch\n  6\nend\n")
        File.write(File.join(host, "Gemfile"), %(gem "newsmast_mastodon", git: "x", tag: "v4.7.6.1"\n))
        git(host, "add", "-A")
        git(host, "commit", "-qm", "host")
        before = [ git(@gem, "status", "--porcelain"), git(host, "status", "--porcelain") ]

        expect(upgrade("plan", "--from", "4.7.7", "--to", "4.7.8", "--host", host)).to eq(3)
        expect(out.string).to include("BLOCKER: The host runs Mastodon 4.7.6, not --from 4.7.7",
                                      "Gemfile must pin")
        expect([ git(@gem, "status", "--porcelain"), git(host, "status", "--porcelain") ]).to eq(before)
        expect(state.dig("inputs", "host", "commit")).to eq(git(host, "rev-parse", "HEAD").strip)
      end
    end
  end

  describe "tenant baseline" do
    let(:repo) { "https://github.com/patchwork-hub/newsmast_mastodon.git" }
    let(:revision) { git(@gem, "rev-parse", "HEAD").strip }

    def plan_host
      upgrade("plan", "--from", "4.7.7", "--to", "4.7.8", "--host", @host)
    end

    before do
      @host = File.join(@gem, "tmp/tenant")
      FileUtils.mkdir_p(File.join(@host, "lib/mastodon"))
      git(@host, "init", "-q")
      File.write(File.join(@host, "lib/mastodon/version.rb"), "def major\n4\nend\ndef minor\n7\nend\ndef patch\n7\nend\n")
      File.write(File.join(@host, "Gemfile"), %(gem "newsmast_mastodon",\n  git: "#{repo}", tag: "v4.7.7.1"\n))
      File.write(File.join(@host, "Gemfile.lock"), <<~LOCK)
        GIT
          remote: #{repo}
          revision: #{revision}
          tag: v4.7.7.1
          specs:
            newsmast_mastodon (4.7.7.1)
      LOCK
      git(@host, "add", "-A")
      git(@host, "commit", "-qm", "host")
    end

    it "checks a multiline declaration and records the resolved pin" do
      expect(plan_host).to eq(0)
      expect(state.fetch("host_pin")).to include("version" => "4.7.7.1", "revision" => revision, "repository" => repo)
      File.delete(File.join(@host, "Gemfile.lock"))
      upgrade("report", "--to", "4.7.8")
      expect(report.fetch("blockers").join).to include("Gemfile.lock")
    end

    it "blocks missing locks and branch pins" do
      File.delete(File.join(@host, "Gemfile.lock"))
      expect(plan_host).to eq(3)
      File.write(File.join(@host, "Gemfile"), %(gem "newsmast_mastodon", git: "#{repo}", branch: "main"))
      expect(plan_host).to eq(3)
      expect(out.string).to include("Gemfile must pin")
    end

    it "rejects stale revisions, mismatched versions and other forks without logging their URLs" do
      path = File.join(@host, "Gemfile.lock")
      original = File.read(path)
      { revision => "a" * 40, "(4.7.7.1)" => "(4.7.7.0)", repo => "https://example.org/private-source" }.each do |from, to|
        File.write(path, original.sub(from, to))
        expect(plan_host).to eq(3)
      end
      expect(out.string).not_to include("private-source")
    end
  end

  describe "strict candidate report" do
    before do
      %w[compat-specs gem-specs host-specs].each do |step|
        outcomes[step] = { "status" => "passed", "counts" => { "examples" => 2, "failures" => 0, "pending" => 1 } }
      end
    end

    it "rejects a pending-only host suite even if a runner reports success" do
      upgrade("plan", "--from", "4.7.7", "--to", "4.7.8")
      outcomes["host-specs"]["counts"]["pending"] = 2
      pass_everything
      sha = git(@gem, "rev-parse", "HEAD").strip
      expect(upgrade("report", "--to", "4.7.8", "--run", run_id, "--require-publishable", sha)).to eq(3)
      expect(report.fetch("candidate_check")).to include("passed" => false, "problem" => /host-specs/)
    end

    it "requires a named run and the verified candidate, preserving normal report generation" do
      upgrade("plan", "--from", "4.7.7", "--to", "4.7.8")
      sha = git(@gem, "rev-parse", "HEAD").strip
      args = [ "report", "--to", "4.7.8", "--require-publishable", sha ]
      expect(upgrade(*args)).to eq(2)
      args += [ "--run", run_id ]
      expect(upgrade(*args)).to eq(3)
      expect(report.fetch("publishable")).to be(false)
      pass_everything
      expect(upgrade(*args)).to eq(0)
      expect(upgrade(*args.map { |arg| arg == sha ? "a" * 40 : arg })).to eq(3)
      git(@gem, "commit", "--allow-empty", "-qm", "new candidate")
      pass_everything
      expect(upgrade(*args.map { |arg| arg == sha ? git(@gem, "rev-parse", "HEAD").strip : arg })).to eq(3)
    end
  end

  describe "runs" do
    it "refuses to resume when there is no run, or more than one without --run" do
      expect(upgrade("status", "--to", "4.7.8")).to eq(3)
      upgrade("plan", "--to", "4.7.8")
      upgrade("plan", "--to", "4.7.8", clock: -> { Time.utc(2026, 12, 14, 13) })
      expect(upgrade("status", "--to", "4.7.8")).to eq(2)
      expect(err.string).to include("2 runs exist")
      ids = Dir.children(File.join(@gem, "tmp/upgrade/4.7.8")).sort
      expect(upgrade("status", "--to", "4.7.8", "--run", ids.last)).to eq(0)
      expect(upgrade("status", "--to", "4.7.8", "--run", "../4.7.7")).to eq(2)
    end

    it "fails fast when another command holds the run" do
      upgrade("plan", "--to", "4.7.8")
      store = NewsmastUpgrade::RunStore.new(@gem, "4.7.8")
      store.select(nil).locked do
        expect(upgrade("prepare", "--to", "4.7.8")).to eq(3)
        expect(err.string).to include("is in use by another bin/upgrade command")
      end
      expect(upgrade("prepare", "--to", "4.7.8")).to eq(0)
    end

    it "keeps the previous state when a write is interrupted" do
      upgrade("plan", "--to", "4.7.8")
      run = NewsmastUpgrade::RunStore.new(@gem, "4.7.8").select(nil)
      before = File.read(run.state_path)
      allow(File).to receive(:rename).and_raise(Errno::ENOSPC)
      expect { run.write_state(state.merge("results" => { "x" => 1 })) }.to raise_error(Errno::ENOSPC)
      expect(File.read(run.state_path)).to eq(before)
      expect(Dir.children(run.dir)).to contain_exactly("state.json", "lock", "commands.jsonl")
    end

    it "keeps the steps that finished when a phase is interrupted, and resumes from the rest" do
      upgrade("plan", "--to", "4.7.8")
      out.truncate(0)
      upgrade("status", "--to", "4.7.8")
      expect(out.string).to include("Next: bin/upgrade prepare --to 4.7.8 --run #{run_id}")
      upgrade("prepare", "--to", "4.7.8")
      upgrade("analyze", "--to", "4.7.8")

      calls = 0
      interrupting = lambda do |step, _context|
        raise Interrupt if (calls += 1) == 3

        { "status" => "passed", "detail" => step }
      end
      expect { upgrade("verify", "--to", "4.7.8", runner: interrupting) }.to raise_error(Interrupt)
      expect(state["results"].keys).to include("gem-specs", "services")
      expect(state["results"]).not_to have_key("search")

      out.truncate(0)
      upgrade("status", "--to", "4.7.8")
      expect(out.string).to include("--only services,search,host-bundle,host-install,host-diff,host-db,host-boot,host-specs")
      expect(upgrade("verify", "--to", "4.7.8", "--only", "services,search,host-bundle,host-install,host-diff,host-db,host-boot,host-specs")).to eq(0)
    end

    it "rejects state written by another schema version" do
      upgrade("plan", "--to", "4.7.8")
      run = NewsmastUpgrade::RunStore.new(@gem, "4.7.8").select(nil)
      run.write_state(state.merge("schema_version" => 99))
      expect(upgrade("status", "--to", "4.7.8")).to eq(2)
      expect(err.string).to include("state schema 99")
    end
  end

  describe "results" do
    before { upgrade("plan", "--from", "4.7.7", "--to", "4.7.8") }

    it "exits 1 on a failed check and 3 when a step was blocked" do
      upgrade("prepare", "--to", "4.7.8")
      upgrade("analyze", "--to", "4.7.8")
      outcomes["host-boot"] = { "status" => "failed", "detail" => "boot error" }
      expect(upgrade("verify", "--to", "4.7.8")).to eq(1)
      outcomes.delete("host-boot")
      outcomes["intake"] = { "status" => "blocked", "detail" => "needs fetch" }
      expect(upgrade("analyze", "--to", "4.7.8")).to eq(3)
    end

    it "runs nothing on the host until both pristine drift checks pass, and no migration before the host diff" do
      upgrade("prepare", "--to", "4.7.8")
      outcomes["override-drift"] = { "status" => "failed", "detail" => "drift" }
      upgrade("analyze", "--to", "4.7.8")
      ran = []
      recording = ->(step, _context) { ran << step && outcomes[step] }
      expect(upgrade("verify", "--to", "4.7.8", runner: recording)).to eq(3)
      expect(ran).to eq(%w[gem-specs services search])
      expect(state.dig("results", "host-bundle")).to include("status" => "blocked", "detail" => "needs override-drift (failed)")

      outcomes.delete("override-drift")
      upgrade("analyze", "--to", "4.7.8", "--only", "override-drift")
      outcomes["host-diff"] = { "status" => "failed", "detail" => "extra file" }
      ran.clear
      upgrade("verify", "--to", "4.7.8", runner: recording)
      expect(ran).not_to include("host-db", "host-boot", "host-specs")
      expect(state.dig("results", "host-db", "detail")).to eq("needs host-diff (failed)")
    end

    it "blocks a step whose prerequisite is stale" do
      pass_everything
      File.write(File.join(@gem, "lib.rb"), "# new\n")
      git(@gem, "add", "lib.rb")
      git(@gem, "commit", "-qm", "change")
      expect(upgrade("verify", "--to", "4.7.8", "--only", "host-install")).to eq(3)
      expect(state.dig("results", "host-install", "detail")).to eq("needs host-bundle (stale)")
    end

    # script/upgrade/trial_scorecard.rb counts them.
    it "logs each command that used the run, with its exit status, also when it was interrupted" do
      outcomes["fetch"] = { "status" => "failed", "detail" => "no network" }
      upgrade("prepare", "--to", "4.7.8")
      upgrade("prepare", "--to", "4.7.8", "--only", "fetch", env: { "DB_HOST" => "db.internal" })
      upgrade("prepare", "--to", "4.7.8", "--dry-run")
      upgrade("status", "--to", "4.7.8")
      expect { upgrade("analyze", "--to", "4.7.8", runner: ->(*) { raise Interrupt }) }.to raise_error(Interrupt)
      upgrade("report", "--to", "4.7.8")

      log = File.readlines(File.join(@gem, "tmp/upgrade/4.7.8", run_id, "commands.jsonl")).map { |line| JSON.parse(line) }
      expect(log.map { |entry| entry.values_at("command", "only", "exit_code") }).to eq([
        [ "plan", nil, 0 ], [ "prepare", nil, 1 ], [ "prepare", %w[fetch], 3 ], [ "analyze", nil, nil ], [ "report", nil, 0 ]
      ])
      expect(log).to all(include("started_at" => "2026-12-14T12:00:00Z", "finished_at" => "2026-12-14T12:00:00Z"))
      expect(log.to_s).not_to include("db.internal")
    end

    it "refuses inherited service endpoints" do
      expect(upgrade("prepare", "--to", "4.7.8", env: { "DATABASE_URL" => "postgres://shared/prod", "REDIS_URL" => "x" })).to eq(3)
      expect(err.string).to include("DATABASE_URL, REDIS_URL are set")
      expect(err.string).not_to include("shared/prod")
    end

    it "reports a complete clean run as publishable, without rerunning checks" do
      pass_everything
      calls = []
      expect(upgrade("report", "--to", "4.7.8", runner: ->(step, _c) { calls << step })).to eq(0)
      expect(calls).to be_empty
      report = JSON.parse(File.read(File.join(@gem, "tmp/upgrade/4.7.8", run_id, "report.json")))
      expect(report).to include("verdict" => "passed", "publishable" => true, "next" => "bin/upgrade report --to 4.7.8 --run #{run_id}")
      expect(File.read(File.join(@gem, "tmp/upgrade/4.7.8", run_id, "report.md"))).to include("Verdict: **passed**; publishable: **yes**")
    end

    it "prepares twice without losing what passed since" do
      pass_everything
      expect(upgrade("prepare", "--to", "4.7.8", "--only", "preflight,services")).to eq(0)
      expect(Dir.children(File.join(@gem, "tmp/upgrade/4.7.8"))).to eq([ run_id ])
      expect(state["results"].values).to all(include("status" => "passed"))
      expect(state["results"].values.filter_map { |result| result["invalidated_by"] }).to be_empty
    end

    it "keeps a missing service and everything behind it visible, with the evidence, after resuming" do
      outcomes["services"] = { "status" => "blocked", "detail" => "initdb is not installed", "evidence" => "work/logs/services.log" }
      expect(upgrade("prepare", "--to", "4.7.8")).to eq(3)
      expect(upgrade("analyze", "--to", "4.7.8")).to eq(0)
      expect(upgrade("verify", "--to", "4.7.8")).to eq(3)
      upgrade("report", "--to", "4.7.8")

      checks = report["checks"].to_h { |check| [ check["id"], check ] }
      expect(report).to include("verdict" => "incomplete", "publishable" => false)
      expect(checks["services"]).to include("status" => "blocked", "detail" => "initdb is not installed", "evidence" => "work/logs/services.log")
      expect(checks.values_at("host-bundle", "host-db", "host-specs").map { |check| check["status"] }).to eq(%w[blocked blocked blocked])
    end

    it "ignores edits to a written report" do
      upgrade("prepare", "--to", "4.7.8")
      outcomes["method-drift"] = { "status" => "failed", "detail" => "Account#foo changed upstream" }
      upgrade("analyze", "--to", "4.7.8")
      upgrade("report", "--to", "4.7.8")
      original = report
      path = File.join(@gem, "tmp/upgrade/4.7.8", run_id, "report.json")
      File.write(path, JSON.generate(original.merge("verdict" => "passed", "publishable" => true, "blockers" => [])))

      out.truncate(0)
      upgrade("status", "--to", "4.7.8")
      expect(out.string).to include("verdict FAILED", "Blocker: method-drift failed")
      upgrade("report", "--to", "4.7.8")
      expect(report).to eq(original)
    end

    it "leaves the gem, its branches and tags, and the reports of earlier upgrades alone" do
      reports = File.join(@gem, "docs/internal/mastodon-upgrade/reports")
      FileUtils.mkdir_p(reports)
      File.write(File.join(reports, "report-4.7.8.md"), "As it was.\n")
      git(@gem, "add", "-A")
      git(@gem, "commit", "-qm", "report")
      before = git(@gem, "for-each-ref")

      pass_everything
      upgrade("report", "--to", "4.7.8")
      expect(git(@gem, "status", "--porcelain")).to eq("")
      expect(git(@gem, "for-each-ref")).to eq(before)
    end

    it "has no command that publishes, deploys or deletes a branch or tag" do
      expect(described_class::COMMANDS.keys).to eq(%w[plan prepare analyze verify status report decide])

      root = File.expand_path("../../..", __dir__)
      code = [ File.join(root, "bin/upgrade"), *Dir[File.join(root, "script/upgrade/*")] ].flat_map do |path|
        File.readlines(path).reject { |line| line.strip.start_with?("#") }.map { |line| "#{File.basename(path)}: #{line.strip}" }
      end
      remote = /\bgit\b.*\bpush\b|["']push["']|\bgem push\b|\brake release\b|\bgh (?:api|pr|release|workflow)\b|["']gh["']/
      deletion = /\b(?:branch|tag) (?:-d|-D|--delete)\b|["'](?:branch|tag)["'], ["'](?:-d|-D|--delete)["']|\bupdate-ref\b/
      expect(code.grep(Regexp.union(remote, deletion))).to be_empty
    end

    it "marks every result stale when an input changes" do
      pass_everything
      File.write(File.join(@gem, "config/upgrade_policy.yml"), "version: 1\n# changed\n")
      git(@gem, "commit", "-qam", "policy")
      upgrade("report", "--to", "4.7.8")
      report = JSON.parse(File.read(File.join(@gem, "tmp/upgrade/4.7.8", run_id, "report.json")))
      expect(report).to include("verdict" => "incomplete", "publishable" => false)
      expect(report["checks"]).to all(include("status" => "stale", "recorded_status" => "passed"))
      expect(report["checks"].first["stale_inputs"]).to include("gem.commit", "policy_sha256.config/upgrade_policy.yml")
      expect(report["next"]).to eq("bin/upgrade prepare --to 4.7.8 --run #{run_id}")
    end

    it "never lets a result from a dirty tree authorize publication" do
      File.write(File.join(@gem, "scratch.rb"), "# work in progress\n")
      pass_everything
      upgrade("report", "--to", "4.7.8")
      report = JSON.parse(File.read(File.join(@gem, "tmp/upgrade/4.7.8", run_id, "report.json")))
      expect(report).to include("verdict" => "passed", "publishable" => false)
      expect(report["checks"]).to all(include("dirty" => true))
    end
  end

  describe "review hardening" do
    let(:trees) { { "pristine" => { "commit" => "p1" }, "host" => { "commit" => "h1" } } }
    let(:work_trees) { ->(_work) { Marshal.load(Marshal.dump(trees)) } }

    def report_json = JSON.parse(File.read(File.join(@gem, "tmp/upgrade/4.7.8", run_id, "report.json")))

    def check(id) = report_json["checks"].find { |c| c["id"] == id }

    it "refuses and strips the cache and Sidekiq Redis endpoints" do
      upgrade("plan", "--to", "4.7.8")
      %w[CACHE_REDIS_URL SIDEKIQ_REDIS_URL CACHE_REDIS_HOST SIDEKIQ_REDIS_PORT REDIS_NAMESPACE CACHE_REDIS_NAMESPACE].each do |name|
        expect(upgrade("prepare", "--to", "4.7.8", env: { name => "redis://shared:6379" })).to eq(3)
        expect(err.string).to include("#{name} is set")
        expect(NewsmastUpgrade::CLEAN_ENV).to include(name => nil)
      end
    end

    it "redacts credentials in plan findings" do
      Dir.mktmpdir do |host|
        git(host, "init", "-q")
        File.write(File.join(host, "Gemfile"), %(gem "newsmast_mastodon", git: "https://bot:ghp_s3cret@github.com/x/y.git"\n))
        git(host, "add", "-A")
        git(host, "commit", "-qm", "host")
        upgrade("plan", "--to", "4.7.8", "--host", host)
        expect(out.string).to include("Gemfile must pin")
        expect(out.string + File.read(File.join(@gem, "tmp/upgrade/4.7.8", run_id, "state.json"))).not_to include("ghp_s3cret")
      end
    end

    it "treats results as stale when a work tree changes outside bin/upgrade" do
      upgrade("plan", "--to", "4.7.8")
      %w[prepare analyze verify].each { |phase| expect(upgrade(phase, "--to", "4.7.8", work_trees: work_trees)).to eq(0) }
      trees["host"] = { "commit" => "h1", "tree_sha256" => "edited" }

      upgrade("report", "--to", "4.7.8", work_trees: work_trees)
      expect(report_json).to include("verdict" => "incomplete", "publishable" => false)
      expect(check("host-diff")).to include("status" => "stale", "stale_inputs" => [ "work/host" ])
      expect(check("method-drift")["status"]).to eq("passed")

      expect(upgrade("verify", "--to", "4.7.8", "--only", "host-db", work_trees: work_trees)).to eq(3)
      expect(state.dig("results", "host-db", "detail")).to match(/needs host-\w+ \(stale: work\/host changed outside bin\/upgrade\)/)
    end

    it "invalidates dependents when a prerequisite reruns, and checks the whole chain" do
      upgrade("plan", "--to", "4.7.8")
      pass_everything
      outcomes["override-drift"] = { "status" => "failed", "detail" => "drift" }
      upgrade("analyze", "--to", "4.7.8", "--only", "override-drift")
      ran = []
      expect(upgrade("verify", "--to", "4.7.8", "--only", "host-install", runner: ->(step, _c) { ran << step && outcomes[step] })).to eq(3)
      expect(ran).to be_empty
      expect(state.dig("results", "host-install", "detail")).to start_with("needs host-bundle (stale: override-drift reran)")

      outcomes.delete("override-drift")
      pass_everything
      upgrade("prepare", "--to", "4.7.8", "--only", "fetch")
      upgrade("report", "--to", "4.7.8")
      expect(check("host-specs")).to include("status" => "stale", "stale_inputs" => [ "fetch reran" ])
      expect(check("services")["status"]).to eq("passed")
    end

    it "keeps no old pass when a rerun that rewrites the database is interrupted" do
      upgrade("plan", "--to", "4.7.8")
      pass_everything
      expect { upgrade("verify", "--to", "4.7.8", "--only", "host-db", runner: ->(*) { raise Interrupt }) }.to raise_error(Interrupt)

      upgrade("report", "--to", "4.7.8")
      expect(report_json).to include("verdict" => "incomplete", "publishable" => false)
      expect(check("host-db")).to include("status" => "pending", "detail" => "started but did not finish; run it again")
      expect(check("host-specs")).to include("status" => "stale", "stale_inputs" => [ "host-db reran" ])
      expect(check("host-diff")["status"]).to eq("passed")
      expect(upgrade("verify", "--to", "4.7.8", "--only", "host-specs")).to eq(3)
    end

    it "never publishes a gem whose gemspec targets another Mastodon version" do
      write_gemspec("4.7.7")
      git(@gem, "commit", "-qam", "old target")
      expect(upgrade("plan", "--to", "4.7.8")).to eq(0)
      pass_everything
      upgrade("report", "--to", "4.7.8")
      expect(report_json).to include("verdict" => "failed", "publishable" => false,
                                     "blockers" => [ "The gemspec targets Mastodon 4.7.7, not 4.7.8." ])
    end

    it "does not invalidate dependents when services restart" do
      upgrade("plan", "--to", "4.7.8")
      pass_everything
      upgrade("verify", "--to", "4.7.8", "--only", "services")
      upgrade("report", "--to", "4.7.8")
      expect(report_json["verdict"]).to eq("passed")
    end

    it "counts a decision only for the inputs it was made on" do
      upgrade("plan", "--to", "4.7.8")
      pass_everything
      upgrade("decide", "--to", "4.7.8", "--gate", "staging_acceptance", "--decision", "approved", "--by", "@qa", "--note", "ok")
      upgrade("report", "--to", "4.7.8")
      expect(report_json["gates"].find { |g| g["id"] == "staging_acceptance" }["status"]).to eq("approved")

      File.write(File.join(@gem, "lib.rb"), "# new\n")
      git(@gem, "add", "lib.rb")
      git(@gem, "commit", "-qm", "change")
      pass_everything
      upgrade("report", "--to", "4.7.8")
      gate = report_json["gates"].find { |g| g["id"] == "staging_acceptance" }
      expect(gate).to include("status" => "pending")
      expect(gate["detail"]).to include("decide again")
    end

    it "suggests restarting services and search with a retry of steps that need them" do
      upgrade("plan", "--to", "4.7.8")
      upgrade("prepare", "--to", "4.7.8")
      upgrade("analyze", "--to", "4.7.8")
      outcomes["host-specs"] = { "status" => "failed", "detail" => "1 failure" }
      upgrade("verify", "--to", "4.7.8")
      out.truncate(0)
      upgrade("status", "--to", "4.7.8")
      expect(out.string).to include("Next: bin/upgrade verify --to 4.7.8 --run #{run_id} --only services,search,host-specs")
    end

    it "reads a policy with dates" do
      File.write(File.join(@gem, "config/upgrade_policy.yml"), "version: 1\nsuites:\n  host:\n    pending_exceptions:\n" \
                                                              "      - file: a_spec.rb\n        expires: 2027-06-30\n")
      git(@gem, "commit", "-qam", "policy")
      upgrade("plan", "--to", "4.7.8")
      expect(upgrade("prepare", "--to", "4.7.8")).to eq(0)
      expect(upgrade("status", "--to", "4.7.8")).to eq(0)
    end

    it "checks planning blockers again when reporting, and keeps the originals as history" do
      expect(upgrade("plan", "--to", "4.7.8", tool: ->(name) { name != "redis-server" })).to eq(3)
      pass_everything
      upgrade("report", "--to", "4.7.8")
      expect(report_json).to include("verdict" => "passed", "blockers" => [])
      expect(report_json["plan_history"]).to include(include("level" => "blocker", "message" => /redis-server not on PATH/))

      upgrade("report", "--to", "4.7.8", tool: ->(name) { name != "redis-server" })
      expect(report_json["verdict"]).to eq("failed")
    end
  end

  it "prepare --dry-run describes the writes and changes nothing" do
    upgrade("plan", "--to", "4.7.8")
    before = Dir.glob(File.join(@gem, "**/*"), File::FNM_DOTMATCH).sort
    expect(upgrade("prepare", "--to", "4.7.8", "--dry-run", runner: ->(*) { raise "ran a step" })).to eq(0)
    expect(out.string).to include("clone upstream v4.7.8", "network: github.com", "It changes nothing in #{@gem}")
    expect(Dir.glob(File.join(@gem, "**/*"), File::FNM_DOTMATCH).sort).to eq(before)
  end
end
