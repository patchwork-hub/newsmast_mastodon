# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "stringio"
require "tmpdir"
require "yaml"
require_relative "../../../script/ci/check_verification"
require_relative "../../../script/ci/record_step"

RSpec.describe "Frontend and search verification" do
  root = File.expand_path("../../..", __dir__)
  let(:today) { Date.new(2026, 12, 15) }

  def passed_steps(checker) = checker::STEPS.keys.to_h { |name| [ name, { "exit_code" => 0 } ] }
  def messages_of(result) = result.findings.map(&:message)

  describe RecordStep do
    around { |example| Dir.mktmpdir { |dir| @dir = dir; example.run } }

    def record(*command) = described_class.run([ "--dir", @dir, "--name", "build", "--", *command ], out: StringIO.new)
    def recorded = JSON.parse(File.read(File.join(@dir, "build.step.json")))

    it "keeps the output and the exit status, options of the command included" do
      expect(record("sh", "-c", "echo out; echo err >&2; exit 7")).to eq(7)
      expect(recorded).to include("exit_code" => 7, "command" => [ "sh", "-c", "echo out; echo err >&2; exit 7" ])
      expect(File.read(File.join(@dir, "build.log")).lines.map(&:chomp)).to contain_exactly("out", "err")
    end

    it "records a missing command and a killed one as failures" do
      expect(record("no-such-command-here")).to eq(127)
      expect(record("sh", "-c", "kill -9 $$")).to eq(137)
      expect(recorded["exit_code"]).to eq(137)
    end

    it "rejects a call without a command or with a name that is not a file name" do
      expect(described_class.run([ "--dir", @dir, "--name", "build" ], out: StringIO.new)).to eq(2)
      expect(described_class.run([ "--dir", @dir, "--name", "../x", "--", "true" ], out: StringIO.new)).to eq(2)
    end
  end

  describe FrontendCheck do
    let(:installed) { %w[app/javascript/mastodon/actions/compose.js app/javascript/mastodon/reducers/compose.js] }
    let(:steps) { passed_steps(described_class) }
    let(:messages) { { "before" => { "a" => "A", "b" => "B" }, "after" => { "a" => "A", "b" => "B", "gem.new" => "New" } } }
    let(:bundled) { installed + [ "app/javascript/mastodon/api.ts" ] }
    let(:logs) { { "build" => "\e[33m(!) An upstream warning\e[0m\npublic/packs/warning-abc.js 1 kB\n✓ built\n", "i18n-extract" => "" } }
    let(:known) { [ { "contains" => "An upstream warning", "reason" => "r", "owner" => "o", "expires" => Date.new(2027, 1, 1) } ] }
    let(:policy) { { "added_messages" => { "gem.new" => "New" }, "known_warnings" => known } }
    let(:tests) do
      { "success" => true, "numTotalTests" => 2, "numFailedTests" => 0,
        "testResults" => [ { "name" => "/host/#{described_class::GEM_TEST}", "assertionResults" => [ { "status" => "passed", "fullName" => "posts" } ] } ] }
    end

    def check
      described_class.check(steps: steps, messages: messages, installed: installed, bundled: bundled, logs: logs, tests: tests, policy: policy, today: today)
    end

    it "passes a clean build and reports what it saw" do
      result = check

      expect([ result.verdict, messages_of(result), result.notices ]).to eq([ "passed", [], [] ])
      expect(result.summary).to include("added_messages" => { "gem.new" => "New" }, "gem_files_in_bundle" => 2)
      expect(result.summary["warnings"]).to eq([ { "log" => "build", "line" => "(!) An upstream warning", "known" => true } ])
    end

    it "fails a broken build, even when later steps never ran" do
      steps["build"] = { "exit_code" => 1 }
      steps["host-javascript-tests"] = nil

      expect(check.verdict).to eq("failed")
      expect(messages_of(check)).to contain_exactly(/build failed with exit status 1/, "host-javascript-tests did not run")
    end

    it "is blocked, not passed, when packages can't be installed or a step is missing" do
      steps["yarn-install"] = { "exit_code" => 1 }
      expect(check.verdict).to eq("blocked")

      steps["yarn-install"] = { "exit_code" => 0 }
      steps["typecheck"] = nil
      expect(check.verdict).to eq("blocked")
    end

    {
      "a message the gem no longer declares" => [ ->(after) { after.delete("b") }, /b is no longer extracted/ ],
      "a changed upstream text" => [ ->(after) { after["a"] = "Other" }, /a changed its text/ ],
      "an unreviewed message" => [ ->(after) { after["gem.other"] = "Other" }, /gem.other is new/ ],
      "a missing gem message" => [ ->(after) { after.delete("gem.new") }, /gem.new is in added_messages/ ],
      "a gem message with another text" => [ ->(after) { after["gem.new"] = "Old" }, /"Old", not "New"/ ]
    }.each do |name, (change, message)|
      it "fails on translation drift: #{name}" do
        change.call(messages["after"])

        expect(check.verdict).to eq("failed")
        expect(messages_of(check)).to contain_exactly(message)
      end
    end

    it "fails when an installed file is not in the bundle, or the bundle can't be read" do
      bundled.delete(installed.first)
      expect(messages_of(check)).to contain_exactly(/actions\/compose.js is installed but not in the production build/)

      bundled.clear
      expect(messages_of(check)).to contain_exactly(/no source maps/)
    end

    it "fails on a new or expired warning and only mentions one that is gone" do
      logs["i18n-extract"] = "[@formatjs/cli] [WARN] Duplicate message id\n"
      known << known.first.merge("contains" => "A warning that went away")
      expect(messages_of(check)).to contain_exactly(/New warning in i18n-extract: .*Duplicate message id/)
      expect(check.notices).to contain_exactly(/"A warning that went away" did not appear/)

      logs["i18n-extract"] = ""
      known.first["expires"] = Date.new(2026, 1, 1)
      expect(messages_of(check)).to contain_exactly(/expired on 2026-01-01/)
    end

    it "fails when the gem's test was skipped, did not run, or another test failed" do
      own = tests["testResults"].first
      own["assertionResults"] = [ { "status" => "skipped", "fullName" => "posts" } ]
      expect(messages_of(check)).to contain_exactly(/posts skipped/)

      own["name"] = "/host/other-test.jsx"
      expect(messages_of(check)).to contain_exactly(/did not run in the host/)

      own.merge!("name" => "/host/#{described_class::GEM_TEST}", "assertionResults" => [ { "status" => "passed" } ])
      tests.merge!("success" => false, "numFailedTests" => 3)
      expect(messages_of(check)).to contain_exactly("3 host JavaScript tests failed")
    end

    it "accepts only complete, dated and specific warning entries" do
      entry = known.first
      load = ->(changed) { described_class.load_policy("frontend" => { "known_warnings" => [ entry.merge(changed) ] }) }

      expect(load.call({})).to eq("added_messages" => {}, "known_warnings" => [ entry ])
      expect { load.call("reason" => " ") }.to raise_error(described_class::PolicyError, /needs a reason/)
      expect { load.call("expires" => "soon") }.to raise_error(described_class::PolicyError, /expires date/)
      expect { load.call("contains" => "warn") }.to raise_error(described_class::PolicyError, /too short/)
      expect { described_class.load_policy({}) }.to raise_error(described_class::PolicyError)
    end
  end

  describe SearchCheck do
    let(:steps) { passed_steps(described_class) }
    # Built through JSON, so no example changes the expectations themselves.
    let(:facts) do
      stages = described_class::EXPECTED.transform_values do |expected|
        { "index" => expected["index"].transform_values { |rule| rule["with"] + [ "other:-99" ] }, "results" => expected["results"] }
      end
      JSON.parse(JSON.generate("service" => { "distribution" => "opensearch", "version" => "2.19.0" },
                               "index_definitions" => described_class::INDEXES.to_h { |name| [ name, true ] }, "stages" => stages,
                               "hashtag_limit" => { "characters" => 512, "longer_one_refused" => true },
                               "queue" => { "error" => nil, "left" => 0 }, "rebuilt_indexes" => described_class::INDEXES))
    end

    def check = described_class.check(steps: steps, facts: facts)

    it "passes the expected records and reports the server's version" do
      expect([ check.verdict, messages_of(check) ]).to eq([ "passed", [] ])
      expect(check.summary["service"]).to eq("distribution" => "opensearch", "version" => "2.19.0")
    end

    it "is blocked when no search server is available, and failed when the deployment fails" do
      steps["search-service"] = { "exit_code" => 1 }
      steps.except("search-service").each_key { |name| steps[name] = nil }
      expect(described_class.check(steps: steps, facts: nil).verdict).to eq("blocked")

      steps.replace(passed_steps(described_class))
      steps["search-deploy"] = { "exit_code" => 1 }
      steps["search-query"] = nil
      expect(described_class.check(steps: steps, facts: nil).verdict).to eq("failed")
    end

    it "fails on a banned record in an index or a result" do
      facts["stages"]["deployed"]["index"]["public_statuses"] << "banned_text"
      facts["stages"]["deployed"]["results"]["hashtags for viewer"] << "banned_tag"
      facts["stages"]["updated"]["results"]["statuses for viewer"] << "late_banned"

      expect(messages_of(check)).to contain_exactly(
        "deployed: banned_text must not be in the public_statuses index",
        "deployed: hashtags for viewer must not return banned_tag", "updated: statuses for viewer must not return late_banned"
      )
    end

    it "fails on a missing record, so an empty index can't pass" do
      facts["stages"]["deployed"]["index"]["accounts"] = []
      facts["stages"]["deployed"]["results"]["hashtags for viewer"] = []

      expect(messages_of(check)).to include("deployed: author is missing from the accounts index", "deployed: hashtags for viewer did not return allowed_tag")
    end

    it "fails when a malformed old record takes valid ones with it" do
      %w[statuses public_statuses].each { |index| facts["stages"]["queued"]["index"][index].delete("queued_allowed") }
      facts["stages"]["queued"]["results"]["statuses for viewer"].delete("queued_allowed")
      facts["stages"]["rebuilt"]["index"]["statuses"].delete("old_immense")
      facts["queue"] = { "error" => "Chewy::ImportFailed: immense term", "left" => 5 }

      expect(messages_of(check)).to contain_exactly(
        "queued: queued_allowed is missing from the statuses index", "queued: queued_allowed is missing from the public_statuses index",
        "queued: statuses for viewer did not return queued_allowed", "rebuilt: old_immense is missing from the statuses index",
        "The scheduler could not index the waiting changes: Chewy::ImportFailed: immense term", "5 changes still wait to be indexed"
      )
    end

    it "fails without a limit for hashtags, and when it doesn't work" do
      facts["hashtag_limit"] = { "characters" => nil, "longer_one_refused" => false }
      expect(messages_of(check)).to contain_exactly("Mastodon has no limit for the length of a hashtag", "A hashtag longer than the limit was accepted")

      facts.delete("hashtag_limit")
      expect(messages_of(check).size).to eq(2)
    end

    it "fails when an index was not made again, or the queue was not read" do
      facts["rebuilt_indexes"].delete("tags")
      facts.delete("queue")
      expect(messages_of(check)).to contain_exactly("The tags index was not built again", "The scheduler's queue was not read")
    end

    it "fails when a search in one language finds nothing" do
      facts["stages"]["deployed"]["results"]["statuses tagged in arabic"] = []
      expect(messages_of(check)).to eq([ "deployed: statuses tagged in arabic did not return arabic" ])
    end

    it "fails on an outdated index definition, a missing stage and missing results" do
      facts["index_definitions"]["tags"] = false
      facts["stages"].delete("updated")
      expect(messages_of(check)).to contain_exactly(/tags index was not created with the installed definition/, "No results for the updated stage")

      expect(messages_of(described_class.check(steps: steps, facts: nil))).to eq([ "The search step left no results" ])
    end
  end

  describe CheckVerification do
    around { |example| Dir.mktmpdir { |dir| @dir = dir; example.run } }

    def write(path, content)
      path = File.join(@dir, path)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, content.is_a?(String) ? content : JSON.generate(content))
    end

    def run(*args, env: {})
      out = StringIO.new
      [ described_class.run(args + [ "--today", "2026-12-15" ], env: env, out: out), out.string ]
    end

    # A host with one commit of upstream's en.json, then the gem's files.
    def build_host(sources)
      locale = described_class::LOCALE
      write("host/#{locale}", { "a" => "A" })
      git = ->(*args) { Open3.capture2e("git", "-C", File.join(@dir, "host"), "-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false", *args).last.success? or raise }
      git.call("init", "-q")
      git.call("add", ".")
      git.call("commit", "-qm", "upstream")
      added = YAML.safe_load_file(File.expand_path("../../../config/upgrade_policy.yml", __dir__), permitted_classes: [ Date ]).dig("frontend", "added_messages")
      write("host/#{locale}", { "a" => "A" }.merge(added))
      write("host/public/packs/app.js.map", { "sources" => sources.map { |source| "../../#{source}" } })
      FrontendCheck::STEPS.each_key { |name| write("facts/#{name}.step.json", { "exit_code" => 0 }) }
      write("facts/build.log", "token: hunter2-secret\n")
      write("facts/versions.log", "node v24\n")
      write("facts/vitest.json", { "success" => true, "numFailedTests" => 0, "testResults" => [ { "name" => FrontendCheck::GEM_TEST, "assertionResults" => [ { "status" => "passed" } ] } ] })
    end

    it "collects a host's facts and writes redacted evidence" do
      build_host(NewsmastMastodon::InstallManifest.entries([]).map(&:target))
      code, output = run("frontend", "--dir", "#{@dir}/facts", "--host", "#{@dir}/host", "--evidence-dir", "#{@dir}/out", env: { "API_TOKEN" => "hunter2-secret" })

      expect([ code, output ]).to match([ 0, /Frontend verification: passed/ ])
      expect(File.read("#{@dir}/out/build.log")).to eq("token: [REDACTED]\n")
      expect(JSON.parse(File.read("#{@dir}/out/summary.json"))).to include("verdict" => "passed", "versions" => [ "node v24" ])
    end

    it "fails with status 1 when the build leaves out a gem file" do
      build_host([ "app/javascript/mastodon/api.ts" ])

      expect(run("frontend", "--dir", "#{@dir}/facts", "--host", "#{@dir}/host").first).to eq(1)
    end

    it "exits 3 when nothing ran, and 2 on a wrong call" do
      FileUtils.mkdir_p("#{@dir}/facts")

      expect(run("search", "--dir", "#{@dir}/facts")).to match([ 3, /blocked: search-service did not run/ ])
      expect(run("other", "--dir", @dir).first).to eq(2)
      expect(run("frontend", "--dir", @dir).first).to eq(2)
    end
  end

  # The checker can only notice a step that is missing from the workflow if
  # both use the same names, in the same order.
  { "frontend" => FrontendCheck, "search" => SearchCheck }.each do |job, checker|
    it "records every #{job} step in the workflow" do
      workflow = YAML.safe_load_file(File.join(root, ".github/workflows/upgrade-verification.yml"), aliases: true)
      recorded = workflow.dig("jobs", job, "steps").flat_map { |step| step["run"].to_s.scan(/\$RECORD --name ([a-z0-9-]+)/).flatten }

      expect(recorded - [ "versions" ]).to eq(checker::STEPS.keys)
    end
  end

  it "reviews exactly the translations the gem's files declare beyond Mastodon's" do
    policy = FrontendCheck.load_policy(YAML.safe_load_file(File.join(root, "config/upgrade_policy.yml"), permitted_classes: [ Date ]))
    source = File.read(File.join(root, "app/javascript/newsmast_mastodon/mastodon/features/compose/components/federated_dropdown.jsx"))

    expect(source.scan(/id: '([^']+)', defaultMessage: '([^']+)'/).to_h).to eq(policy["added_messages"])
  end
end
