# frozen_string_literal: true

require "date"
require "fileutils"
require "json"
require "rbconfig"
require "stringio"
require "tmpdir"
require "yaml"
require_relative "../../../script/ci/check_coverage"
require_relative "../../../script/ci/run_host_core"

RSpec.describe "Upgrade coverage" do
  root = File.expand_path("../../..", __dir__)

  def example(file, status = "passed", description: "Thing works", message: nil)
    { "file_path" => "./#{file}", "full_description" => description, "line_number" => 3, "status" => status,
      "exception" => message && { "message" => message } }.compact
  end

  def report(*examples, outside: 0)
    { "examples" => examples, "summary" => { "example_count" => examples.size, "failure_count" => examples.count { |e| e["status"] == "failed" },
                                             "pending_count" => examples.count { |e| e["status"] == "pending" },
                                             "errors_outside_of_examples_count" => outside } }
  end

  def identity(suite, version = "4.7.7", **changes)
    { "mode" => CoverageCheck::MODES.fetch(suite), "engine_loaded" => true, "mastodon_version" => version,
      "gem_version" => "4.7.7.0" }.merge(changes.transform_keys(&:to_s))
  end

  describe CoverageTests do
    it "reads engine and upstream tests, and rejects anything else" do
      tests = described_class.parse([ "spec/a_spec.rb", { "suite" => "upstream", "file" => "spec/b/c_spec.rb", "description" => "C works" } ])
      expect(tests.map(&:label)).to eq([ "spec/a_spec.rb", "Mastodon's spec/b/c_spec.rb \"C works\"" ])

      [ "../a_spec.rb", "spec/../a_spec.rb", "spec/a.rb", "spec/$(id)_spec.rb", { "suite" => "other", "file" => "spec/a_spec.rb" },
        { "file" => "spec/a_spec.rb", "descripton" => "typo" }, { "file" => "spec/a_spec.rb", "previous" => { "fails_with" => "x" } },
        { "file" => "spec/a_spec.rb", "description" => "A", "previous" => {} }, 1 ].each do |entry|
        expect { described_class.parse([ entry ]) }.to raise_error(described_class::Error), entry.inspect
      end
    end

    it "covers sign-in, registration, posting, feeds, federation and moderation with specs that exist" do
      areas = described_class.load_areas(YAML.safe_load_file(File.join(root, "config/upgrade_coverage.yml")))
      expect(areas.keys).to contain_exactly("auth", "registration", "posting", "feeds", "federation", "moderation")
      areas.each do |name, area|
        expect(area["tests"].map(&:suite).uniq).to contain_exactly("engine", "upstream"), name
        area["tests"].select { |test| test.suite == "engine" }.each { |test| expect(File).to exist(File.join(root, test.file)) }
      end
    end

    it "ignores a reviewed failure in a whole file, but not in an example required by name" do
      excused = [ { "file" => "spec/b_spec.rb", "description" => "B differs" } ]
      reports = { "upstream" => report(example("spec/b_spec.rb"), example("spec/b_spec.rb", "failed", description: "B differs")) }
      evidence = described_class::Evidence.new(reports, excused)
      whole = { "suite" => "upstream", "file" => "spec/b_spec.rb" }

      expect(evidence.result(described_class.parse([ whole ]).first)).to eq("passed")
      expect(evidence.result(described_class.parse([ whole.merge("description" => "B differs") ]).first)).to eq("failed")
      expect(described_class::Evidence.new(reports).result(described_class.parse([ whole ]).first)).to eq("failed")
    end
  end

  describe CoverageCheck do
    def run_of(suite, *examples, version: "4.7.7", code: nil, **changes)
      described_class::Run.new(report: report(*examples), identity: identity(suite, version, **changes),
                               exit_code: code || (examples.any? { |e| e["status"] == "failed" } ? 1 : 0))
    end

    def problems(run, suite = "upstream")
      described_class.usable("Target", suite, run, mastodon_version: "4.7.7", gem_version: "4.7.7.0").map { |finding| [ finding.status, finding.message ] }
    end

    it "accepts only a complete run of the right suite, versions and engine" do
      passing = example("spec/a_spec.rb")
      expect(problems(run_of("upstream", passing))).to eq([])
      expect(problems(nil)).to match([ [ "blocked", /did not run/ ] ])
      {
        run_of("upstream", passing, version: "4.7.6") => /expected mastodon version 4.7.7, not "4.7.6"/,
        run_of("upstream", passing, engine_loaded: false) => /engine was not loaded/,
        run_of("engine", passing) => /expected the upstream suite, not "host"/,
        run_of("upstream", passing, code: 1) => /exited with status 1/,
        run_of("upstream") => /No examples ran/
      }.each { |run, message| expect(problems(run)).to include([ "failed", message ]) }
    end

    it "needs the regression to fail on the previous version, for the stated reason" do
      tests = CoverageTests.parse([ { "file" => "spec/a_spec.rb", "description" => "Thing works", "previous" => { "fails_with" => "expected: nil" } } ])
      check = ->(*examples) { described_class.previous(tests, { "engine" => described_class::Run.new(report: report(*examples)) }) }

      findings, outcomes = check.call(example("spec/a_spec.rb", "failed", message: "\nexpected: nil\n     got: 1"))
      expect([ findings, outcomes.first["outcome"] ]).to eq([ [], "failed as expected" ])
      expect(check.call(example("spec/a_spec.rb")).first.map(&:message)).to contain_exactly(/passed, so it doesn't detect the problem/)
      expect(check.call(example("spec/a_spec.rb", "failed", message: "connection refused")).first.map(&:message))
        .to contain_exactly(/failed for another reason than "expected: nil": connection refused/)
      expect(check.call(example("spec/b_spec.rb", "failed", message: "expected: nil")).first.map(&:message)).to contain_exactly(/did not run/)
    end

    it "reports every failure the policy doesn't list, and expired or unused entries" do
      entry = { "file" => "spec/a_spec.rb", "description" => "Thing works", "reason" => "r", "owner" => "@o", "expires" => Date.new(2027, 1, 1) }
      run = run_of("upstream", example("spec/a_spec.rb", "failed"), example("spec/a_spec.rb", "failed", description: "Other", message: "boom"))
      check = lambda do |known, today: Date.new(2026, 12, 15)|
        findings, notices, = described_class.failures("Target", "upstream", run, known: known, today: today, complete: true)
        [ findings.map(&:message), notices ]
      end

      expect(check.call([ entry ])).to match([ [ /spec\/a_spec.rb:3 "Other" failed: boom/ ], [] ])
      expect(check.call([ entry ], today: Date.new(2027, 1, 2)).first).to include(/expired on 2027-01-01/)
      expect(check.call([ entry, entry.merge("description" => "Gone") ]).last).to contain_exactly(/no longer fails.*Gone/)
      expect(described_class.failures("Target", "engine", run, known: [ entry ], today: Date.new(2026, 12, 15)).first.size).to eq(2)
    end

    it "accepts only complete, dated, unique known failures that no coverage row requires" do
      entry = { "file" => "spec/a_spec.rb", "description" => "Thing works", "reason" => "r", "owner" => "@o", "expires" => Date.new(2027, 1, 1) }
      load = ->(*entries) { described_class.load_policy("host_core" => { "known_failures" => entries }) }

      expect(load.call(entry)).to eq([ entry ])
      expect { load.call(entry.merge("reason" => " ")) }.to raise_error(described_class::PolicyError, /needs reason/)
      expect { load.call(entry.merge("expires" => "soon")) }.to raise_error(described_class::PolicyError, /must be a date/)
      expect { load.call(entry, entry) }.to raise_error(described_class::PolicyError, /duplicate/)
      expect { described_class.load_policy({}) }.to raise_error(described_class::PolicyError)
      required = CoverageTests.parse([ { "suite" => "upstream", "file" => "spec/a_spec.rb", "description" => "Thing works" } ])
      expect { described_class.check_exceptions([ entry ], required) }.to raise_error(described_class::PolicyError, /required coverage/)
    end
  end

  describe CheckCoverage do
    around { |example| Dir.mktmpdir { |dir| @dir = dir; example.run } }

    def write(path, content)
      path = File.join(@dir, path)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, content.is_a?(String) ? content : JSON.generate(content))
    end

    def run(*args, env: {})
      out = StringIO.new
      [ described_class.run([ *args, "--to", "4.7.7", "--today", "2026-12-15" ], env: env, out: out), out.string ]
    end

    def write_run(name, suite, *examples)
      write("#{name}/results.json", report(*examples))
      write("#{name}/identity.json", identity(suite))
      write("#{name}/exit-code", examples.any? { |e| e["status"] == "failed" } ? "1\n" : "0\n")
    end

    it "lists this release's tests, and those that show a regression" do
      expect(run("tests", "--suite", "engine").last.lines.map(&:chomp)).to include("spec/integration/upstream_security_spec.rb", "spec/requests/feeds_spec.rb")
      expect(run("tests", "--suite", "engine", "--previous").last).to eq("spec/integration/upstream_security_spec.rb\n")
    end

    it "passes the host suite when every process did, and lists the failures in an annotation" do
      write("workers.json", [ { "name" => "1", "files" => [ "spec/a_spec.rb" ] }, { "name" => "2", "files" => [ "spec/b_spec.rb" ] },
                              { "name" => "browser", "files" => [ "spec/b_spec.rb" ] },
                              { "name" => "gem-browser", "files" => [ "/gem/spec/browser/c_spec.rb" ] } ])
      write_run("1", "upstream", example("spec/a_spec.rb"))
      write_run("gem-browser", "upstream", example("/gem/spec/browser/c_spec.rb"))
      write_run("browser", "upstream", example("spec/b_spec.rb", description: "Clicks"))
      expect(run("host-core", "--dir", @dir, "--gem-version", "4.7.7.0")).to match([ 3, /blocked: Process 2: the upstream tests did not run/ ])

      write_run("2", "upstream", example("spec/b_spec.rb"))
      expect(run("host-core", "--dir", @dir, "--gem-version", "4.7.7.0", "--evidence-dir", "#{@dir}/out").first).to eq(0)
      expect(JSON.parse(File.read("#{@dir}/out/summary.json"))).to include(
        "verdict" => "passed", "processes" => 4, "spec_files" => 3, "identity" => { "mastodon_version" => "4.7.7", "gem_version" => "4.7.7.0" }
      )

      write_run("2", "upstream", example("spec/b_spec.rb", "failed", message: "100% wrong"), example("spec/b_spec.rb", "failed", description: "B"))
      code, output = run("host-core", "--dir", @dir, "--gem-version", "4.7.7.0")
      expect(code).to eq(1)
      expect(output.lines.grep(/::error::/)).to contain_exactly(/"Thing works" failed: 100%25 wrong%0Afailed: .*"B" failed/)
    end

    it "needs Mastodon's browser tests, with a result from each file" do
      write_run("1", "upstream", example("spec/a_spec.rb"))
      check = -> { run("host-core", "--dir", @dir, "--gem-version", "4.7.7.0") }
      write("workers.json", [ { "name" => "1", "files" => [ "spec/a_spec.rb" ] } ])
      expect(check.call).to match([ 3, /blocked: Mastodon's browser tests did not run/ ])

      expect(check.call.last).to match(/blocked: The gem's browser tests did not run/)

      write("workers.json", [ { "name" => "1", "files" => [ "spec/a_spec.rb" ] }, { "name" => "browser", "files" => %w[spec/b_spec.rb spec/c_spec.rb] },
                              { "name" => "gem-browser", "files" => [ "/gem/spec/browser/d_spec.rb" ] } ])
      write_run("gem-browser", "upstream", example("/gem/spec/browser/d_spec.rb"))
      write_run("browser", "upstream", example("spec/b_spec.rb"), example("spec/c_spec.rb", "pending"))
      expect(check.call).to match([ 3, /blocked: No browser test ran in spec\/c_spec.rb$/ ])

      write_run("browser", "upstream", example("spec/b_spec.rb"), example("spec/c_spec.rb", "failed", message: "no button"))
      expect(check.call).to match([ 1, /spec\/c_spec.rb:3 "Thing works" failed: no button/ ])

      write_run("browser", "upstream", example("spec/b_spec.rb"), example("spec/c_spec.rb"))
      expect(check.call.first).to eq(0)

      # Of the gem's own, not even one may be left out.
      write_run("gem-browser", "upstream", example("/gem/spec/browser/d_spec.rb"), example("/gem/spec/browser/d_spec.rb", "pending", description: "Posts"))
      expect(check.call).to match([ 3, /blocked: The browser test "Posts" was skipped/ ])
    end

    it "spreads many failures over annotations that GitHub keeps whole" do
      texts = described_class.annotations(Array.new(80) { |number| "failed: #{number} #{'x' * 300}" })

      expect(texts.size).to be <= 9
      expect(texts.map(&:bytesize).max).to be < 4096
      expect(texts.join("\n").lines.size).to be > 80 * 9 / 10
      expect(described_class.annotations([])).to eq([])
    end

    it "is blocked when nothing ran, and rejects a wrong call or a release without reviewed coverage" do
      expect(run("host-core", "--dir", @dir, "--gem-version", "4.7.7.0").first).to eq(3)
      expect(run("regressions", "--dir", @dir, "--upstream", @dir, "--from", "4.7.6", "--gem-version", "4.7.7.0").first).to eq(3)
      expect(run("other").first).to eq(2)
      expect(run("host-core", "--dir", @dir).first).to eq(2)
      out = StringIO.new
      expect(described_class.run(%w[tests --suite engine --to 9.9.9], out: out)).to eq(2)
      expect(out.string).to include("impact-9.9.9.yml is missing")
    end

    it "does not accept a row that was decided by hand without tests" do
      row = { "id" => "callback:Account", "verdict" => "compatible", "evidence" => "x", "decision" => "@reviewer: fine" }
      messages = ->(*rows) { described_class.matrix_findings({ "rows" => rows }).map(&:message) }
      expect(messages.call(row)).to contain_exactly(/decided by hand without tests/)
      expect(messages.call(row.merge("tested" => true), row.except("decision"))).to be_empty
      expect(messages.call(row.merge("verdict" => "unknown"))).to contain_exactly(/Unresolved coverage row callback:Account/)
    end
  end

  describe RunHostCore do
    it "gives every spec file to one process, with its own number, and keeps the results" do
      Dir.mktmpdir do |dir|
        %w[a b c].each { |name| FileUtils.mkdir_p("#{dir}/host/spec") && File.write("#{dir}/host/spec/#{name}_spec.rb", "x" * name.ord) }
        fake = [ RbConfig.ruby, "-e", "puts ENV.fetch('TEST_ENV_NUMBER'); File.write(ARGV[ARGV.index('--out') + 1], '{}'); exit(ENV['TEST_ENV_NUMBER'] == '2' ? 1 : 0)", "--" ]
        out = StringIO.new
        code = Dir.chdir("#{dir}/host") { described_class.run([ "--dir", "#{dir}/out", "--processes", "2" ], env: {}, out: out, command: fake) }

        expect(code).to eq(0), out.string
        workers = JSON.parse(File.read("#{dir}/out/workers.json"))
        expect(workers.flat_map { |worker| worker["files"] }).to contain_exactly("spec/a_spec.rb", "spec/b_spec.rb", "spec/c_spec.rb")
        expect(%w[1 2].map { |name| File.read("#{dir}/out/#{name}/exit-code") }).to eq(%w[0 1])
        expect(File.read("#{dir}/out/2/console.log")).to eq("2\n")
      end
    end

    it "runs only the browser and streaming tests when asked, and keeps the earlier processes" do
      Dir.mktmpdir do |dir|
        FileUtils.mkdir_p("#{dir}/host/spec")
        { "a" => "RSpec.describe 'A', :js, :streaming do", "b" => "  it 'b', js: true do", "c" => "visit 'x' # :json, js", "d" => "RSpec.describe 'D', :inline_jobs, :streaming do" }
          .each { |name, text| File.write("#{dir}/host/spec/#{name}_spec.rb", text) }
        fake = [ RbConfig.ruby, "-e", "puts ENV.fetch('TEST_ENV_NUMBER'), ARGV.join(' ')", "--" ]
        run = ->(*args) { Dir.chdir("#{dir}/host") { described_class.run([ "--dir", "#{dir}/out", *args ], env: {}, out: StringIO.new, command: fake) } }

        expect(run.call("--processes", "1")).to eq(0)
        2.times { expect(run.call("--browser", "5")).to eq(0) }
        workers = JSON.parse(File.read("#{dir}/out/workers.json"))
        expect(workers.map { |worker| worker.values_at("name", "number") }).to eq([ %w[1 1], %w[browser 5] ])
        expect(workers.last["files"]).to eq(%w[spec/a_spec.rb spec/b_spec.rb spec/d_spec.rb])
        expect(File.read("#{dir}/out/browser/console.log")).to match(/\A5\n--tag js --tag streaming .*spec\/d_spec.rb$/)
        expect(File.read("#{dir}/out/1/console.log")).not_to include("--tag")

        expect(run.call("--gem-browser", "5")).to eq(0)
        own = JSON.parse(File.read("#{dir}/out/workers.json")).last
        expect(own).to include("name" => "gem-browser", "files" => include(end_with("/spec/browser/composer_spec.rb")).and(all(include("/spec/browser/"))))

        %w[a b d].each { |name| File.delete("#{dir}/host/spec/#{name}_spec.rb") }
        expect(run.call("--browser", "5")).to eq(2)
        expect(run.call("--browser", "0")).to eq(2)
      end
    end

    it "runs the spec that deletes the other processes' uploads after they are done" do
      Dir.mktmpdir do |dir|
        media = "spec/lib/mastodon/cli/media_spec.rb"
        [ media, "spec/a_spec.rb", "spec/b_spec.rb" ].each { |file| FileUtils.mkdir_p(File.dirname("#{dir}/host/#{file}")) && File.write("#{dir}/host/#{file}", "x") }
        fake = [ RbConfig.ruby, "-e", "sleep 0.3 unless ARGV.include?('#{media}'); puts ENV.fetch('TEST_ENV_NUMBER'), Dir['#{dir}/out/*/exit-code'].size", "--" ]
        code = Dir.chdir("#{dir}/host") { described_class.run([ "--dir", "#{dir}/out", "--processes", "2" ], env: {}, out: StringIO.new, command: fake) }

        expect(code).to eq(0)
        expect(JSON.parse(File.read("#{dir}/out/workers.json")).last).to eq("name" => "alone", "number" => "1", "files" => [ media ])
        expect(File.read("#{dir}/out/alone/console.log")).to eq("1\n2\n")
      end
    end

    it "refuses a shared Redis database and a directory without specs" do
      out = StringIO.new
      expect(described_class.run([ "--dir", "x" ], env: { "REDIS_URL" => "redis://localhost" }, out: out)).to eq(2)
      Dir.mktmpdir { |dir| Dir.chdir(dir) { expect(described_class.run([ "--dir", "x" ], env: {}, out: out)).to eq(2) } }
    end
  end
end
