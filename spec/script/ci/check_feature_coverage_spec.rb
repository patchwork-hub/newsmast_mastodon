# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "stringio"
require "tmpdir"
require "yaml"
require_relative "../../../script/ci/check_feature_coverage"
require_relative "../../../script/ci/feature_report"

RSpec.describe CheckFeatureCoverage do
  let(:commit) { "a" * 40 }
  let(:env) { { "GITHUB_SHA" => commit, "GITHUB_RUN_ID" => "7", "EVENT_NAME" => "push" } }
  let(:report) do
    { "schema_version" => 1, "run" => { "id" => "7", "commit" => commit }, "findings" => [], "notices" => [], "results" => [ { "case" => "A-001.1", "status" => "passed" } ],
      "scenarios" => [ { "scenario" => "A-001", "status" => "passed" }, { "scenario" => "A-002", "status" => "gap" } ], "baseline" => nil }
  end

  def errors(event: "push") = described_class.errors(report, commit: commit, run_id: "7", event_name: event)

  it "accepts complete evidence, with known gaps" do
    expect(errors).to be_empty
  end

  it "rejects whatever the report found, and a scenario without full evidence" do
    report["findings"] << "x is missing"
    report["scenarios"].push({ "scenario" => "A-003", "status" => "incomplete" }, { "scenario" => "A-004", "status" => "odd" })
    report["scenarios"] << { "scenario" => "A-005", "status" => "incomplete" }
    expect(errors).to eq([ "x is missing", "2 scenarios are incomplete: A-003, A-005", "1 scenario is odd: A-004" ])
  end

  it "rejects a report that is no evidence for this run" do
    expect(described_class.errors(nil, commit: commit, run_id: "7", event_name: "push")).to contain_exactly(/no readable feature report/)
    report["run"] = { "id" => "6", "commit" => "b" * 40 }
    expect(errors).to contain_exactly(/is of commit b+, not a+/, /is of run 6, not 7/)
    report.merge!("run" => { "id" => "7", "commit" => commit }, "schema_version" => 2)
    expect(errors).to contain_exactly(/schema/)
    report.merge!("schema_version" => 1, "results" => [], "scenarios" => nil)
    expect(errors).to contain_exactly(/has no results/, /has no scenarios/)
  end

  it "rejects a pull request that wasn't compared with its base" do
    expect(errors(event: "pull_request")).to contain_exactly(/wasn't compared with the base/)
    report["baseline"] = { "commit" => "c", "changes" => nil, "note" => "the base has no registry" }
    expect(errors(event: "pull_request")).to be_empty
    report["baseline"] = { "commit" => "c", "changes" => [] }
    expect(errors(event: "pull_request")).to be_empty
  end

  # The plan's negative fixtures, with the real registry: complete evidence is
  # made up for all of its cases, and then one thing goes wrong.
  describe "with this repository's registry" do
    source = File.expand_path("../../..", __dir__)

    around { |example| Dir.mktmpdir { |dir| @dir = dir; example.run } }

    let(:root) { File.join(@dir, "repo") }
    let(:evidence) { File.join(@dir, "evidence") }
    let(:registry) { FeatureRegistry.new(FeatureReport.files(source)) }
    let(:jobs) { registry.suites.values.flat_map { |suite| suite["environments"] }.map { |entry| entry["job"] }.uniq.map { |name| { "name" => name, "conclusion" => "success", "run_attempt" => 1 } } }
    let(:out) { StringIO.new }

    def write(path, content)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, content.is_a?(String) ? content : JSON.generate(content))
    end

    def edit(path)
      data = JSON.parse(File.read(File.join(evidence, path)))
      yield data
      write(File.join(evidence, path), data)
    end

    def change(path, from, to = "")
      text = File.read(File.join(root, path), encoding: "UTF-8")
      expect(text).to include(from) if from.is_a?(String)
      File.write(File.join(root, path), text.sub(from, to))
    end

    def git(*args) = Open3.capture2e("git", "-c", "user.name=t", "-c", "user.email=t@example.test", "-c", "commit.gpgsign=false", "-C", root, *args).then { |output, status| status.success? ? output.strip : raise(output) }

    before do
      FileUtils.mkdir_p(root)
      %w[app lib config].each { |dir| FileUtils.cp_r(File.join(source, dir), root) }
      git("init", "-q")
      git("add", "config/features", *FeatureRegistry::FILES)
      git("commit", "-qm", "base")
      @base = git("rev-parse", "HEAD")
      registry.suites.each { |suite, config| config["environments"].each { |environment| produce(suite, config, environment) } }
      write(File.join(evidence, "spec-evidence-host/inventory.json"),
            "routes" => registry.covered("routes").keys.map { |name| { "name" => name } }, "modules" => registry.covered("modules").keys.map { |name| { "name" => name } },
            "declared" => registry.overrides.keys.grep(/ < /).map { |name| { "name" => name, "state" => "applied" } })
    end

    # What the suite's job would upload when everything passed.
    def produce(suite, config, environment)
      directory = File.join(evidence, environment["artifact"])
      names = registry.cases.select { |entry| entry["suite"] == suite }.map { |entry| entry.values_at("file", "name") }
      wanted = registry.overrides.values.flat_map { |override| FeatureRegistry.tests(override) }.select { |file, _| FeatureCoverage.host_suite(registry, file) == suite }
      names |= wanted.reject { |file, name| names.any? { |seen, full| seen == file && FeatureCoverage.named?(full, name) } }.map { |file, name| [ file, "Extra #{name == 'all' ? 'example' : name.gsub(/\#\{[^}]*\}/, 'x')}" ] }
      names = [ [ "spec/models/newsmast_mastodon/example_spec.rb", "Extra example" ] ] if names.empty?
      write(File.join(directory, environment["summary"]), "verdict" => "passed", "check" => "search", "errors" => []) if environment["summary"]
      write(File.join(directory, environment["identity"].delete("*").delete_prefix("/")), "gem_commit" => commit) if environment["identity"]
      report = File.join(directory, environment["report"].delete("*").delete_prefix("/"))
      case config["format"]
      when "rspec"
        examples = File.file?(report) ? JSON.parse(File.read(report))["examples"] : []
        write(report, "examples" => (examples + names.map { |file, name| { "file_path" => "./#{file}", "full_description" => name, "status" => "passed" } }).uniq)
      when "vitest" then write(report, "testResults" => names.group_by(&:first).map { |file, tests| { "name" => file, "assertionResults" => tests.map { |_, name| { "fullName" => name, "status" => "passed" } } } })
      when "node_test" then write(report, names.map { |_, name| "✔ #{name} (1.0ms)\n" }.join)
      when "smoke" then write(report, "verdict" => "passed", "revision" => { "features" => environment["features"] }, "checks" => names.map { |_, name| { "id" => name, "status" => "passed" } })
      end
    end

    def gate(event: "pull_request")
      write(File.join(@dir, "jobs.json"), jobs)
      base = event == "pull_request" ? [ "--base", @base ] : []
      code = FeatureReport.run([ "--root", root, "--evidence", evidence, "--jobs", File.join(@dir, "jobs.json"), "--output", File.join(@dir, "out"), "--today", "2026-12-23", *base ], env: env, out: StringIO.new)
      return code unless code.zero?

      described_class.run([ File.join(@dir, "out/feature-results.json") ], env: env.merge("EVENT_NAME" => event), out: out)
    end

    def host_example(name)
      edit("spec-evidence-host/results.json") { |data| yield data["examples"], data["examples"].find { |example| example["full_description"].end_with?(name) } }
    end

    it "passes with complete evidence, and mentions what is only tracked" do
      name = "User < NewsmastMastodon::Concerns::UserSettingExtend"
      change("config/override_tests.yml", "    module: NewsmastMastodon::Concerns::UserSettingExtend\n", "\\0    not_in_effect: { reason: Later., expires: 2027-03-31 }\n")
      change("config/feature_changes.yml", /\z/, "  - { id: \"#{name}\", change: gap, reason: Agreed. }\n")
      edit("spec-evidence-host/inventory.json") { |data| data["declared"].find { |entry| entry["name"] == name }["state"] = "not_applied" }
      expect(gate).to eq(0), out.string
      expect(out.string).to include("::warning::#{name} is declared, but not in effect")
      expect(gate(event: "push")).to eq(0), out.string
    end

    {
      "a case that was removed from the registry" => [ /DRAFT-001.3: removed changed without an explanation/, ->(*) { change("config/features/drafts.yml", /      - id: DRAFT-001.3\n(?:        .*\n){3}/) } ],
      "a test that was removed" => [ /DRAFT-001.1 .*is missing/, ->(*) { host_example("publishes the draft to a status") { |examples, example| examples.delete(example) } } ],
      "a skipped example" => [ /DRAFT-001.1 .*was skipped/, ->(*) { host_example("publishes the draft to a status") { |_, example| example["status"] = "pending" } } ],
      "a failed case" => [ /DRAFT-001.1 .*failed/, ->(*) { host_example("publishes the draft to a status") { |_, example| example["status"] = "failed" } } ],
      "an unregistered example that is skipped in every suite" => [ /spec\/x_spec.rb: X waits is skipped in every suite/, ->(*) { edit("spec-evidence-host/results.json") { |data| data["examples"] << { "file_path" => "spec/x_spec.rb", "full_description" => "X waits", "status" => "pending" } } } ],
      "no browser results" => [ /verification-host-core-part-gem-browser has no/, ->(*) { FileUtils.rm_rf(File.join(evidence, "verification-host-core-part-gem-browser")) } ],
      "one search backend less" => [ /verification-search-elasticsearch has no/, ->(*) { FileUtils.rm_rf(File.join(evidence, "verification-search-elasticsearch")) } ],
      "a search backend that isn't required any more" => [ /search_index: environments changed without an explanation/, ->(*) { change("config/feature_suites.yml", /      - \{ name: elasticsearch.*\n/) } ],
      "results of an older commit" => [ /spec-evidence-host is of b+, not of a+/, ->(*) { edit("spec-evidence-host/identity.json") { |data| data["gem_commit"] = "b" * 40 } } ],
      "a renamed feature flag" => [ /flags: no feature covers NEW_WELCOME_ENABLED/, ->(*) { change("lib/newsmast_mastodon.rb", /\z/, "\nENV[\"NEW_WELCOME_ENABLED\"]\n") } ],
      "a rehearsal with another feature flag" => [ /ran with search_server false, not true/, ->(*) { edit("staging-smoke-rehearsal/smoke.json") { |data| data["revision"]["features"]["search_server"] = false } } ],
      "a duplicate ID" => [ /DRAFT-001 is defined more than once/, ->(*) { change("config/features/drafts.yml", "- id: DRAFT-003", "- id: DRAFT-001") } ],
      "a new gap of a critical scenario" => [ /DRAFT-007: a critical scenario can't get a gap/, ->(*) { change("config/features/drafts.yml", /(  - id: DRAFT-007\n.*\n.*\n)/, "\\1    gaps: [{ suite: host_request, reason: Later., expires: 2027-01-31 }]\n") } ],
      "a change of Mastodon that stopped working, whatever gaps its scenarios have" => [ /ContextsControllerExtension is declared, but not in effect/, ->(*) { edit("spec-evidence-host/inventory.json") { |data| data["declared"].find { |entry| entry["name"].end_with?("ContextsControllerExtension") }["state"] = "not_applied" } } ],
      "a changed class that Mastodon renamed" => [ /ContextsControllerExtension is declared, but not in effect/, ->(*) { edit("spec-evidence-host/inventory.json") { |data| data["declared"].find { |entry| entry["name"].end_with?("ContextsControllerExtension") }["state"] = "no_class" } } ],
      "no list of the changes in effect" => [ /doesn't say which changes are in effect/, ->(*) { edit("spec-evidence-host/inventory.json") { |data| data.delete("declared") } } ],
      "an empty PostgreSQL report" => [ /spec-evidence-postgres-subset was not accepted as evidence \(no tests\)/, ->(*) { edit("spec-evidence-postgres-subset/results.json") { |data| data["examples"] = [] } } ],
      "a job that failed" => [ /host-integration ended with failure/, ->(*) { jobs.find { |job| job["name"] == "host-integration" }["conclusion"] = "failure" } ],
      "no list of jobs" => [ /list of the run's jobs is missing/, ->(*) { jobs.clear } ]
    }.each do |name, (message, spoil)|
      it "blocks #{name}" do
        instance_exec(&spoil)
        expect(gate).to eq(1)
        expect(out.string).to match(/::error::.*#{message}/)
      end
    end

    it "accepts a weaker requirement with a reason" do
      change("config/features/drafts.yml", /      - id: DRAFT-001.3\n(?:        .*\n){3}/)
      change("config/feature_changes.yml", /\z/, "  - { id: DRAFT-001.3, change: removed, reason: Agreed. }\n")
      expect(gate).to eq(0), out.string
    end

    it "shows a job that failed before it passed, and doesn't block" do
      jobs.push("name" => "host-integration", "conclusion" => "failure", "run_attempt" => 0, "html_url" => "https://example.test/1")
      expect(gate).to eq(0), out.string
      expect(out.string).to match(/::warning::host-integration didn't pass in attempt 0, but did in attempt 1/)
    end
  end

  it "fails without a report, and for a wrong call" do
    out = StringIO.new
    expect(described_class.run([ "/nowhere.json" ], env: env, out: out)).to eq(1)
    expect(described_class.run([], env: env, out: out)).to eq(2)
    expect(described_class.run([ "/nowhere.json" ], env: {}, out: out)).to eq(2)
  end
end
