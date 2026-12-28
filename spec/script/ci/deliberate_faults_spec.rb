# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "stringio"
require "tmpdir"
require_relative "../../../script/ci/deliberate_faults"

RSpec.describe DeliberateFaults do
  root = File.expand_path("../../..", __dir__)

  describe "config/deliberate_faults.yml" do
    faults = described_class.load(root)

    it "has faults that can be applied, and names registered tests that run in Mastodon" do
      expect(described_class.problems(faults, root)).to eq([])
    end

    it "covers the features that the check was made for" do
      features = faults.flat_map { |fault| fault["cases"] }.map { |id| id[/\A[A-Z]+/] }.uniq
      expect(features).to include("LOCAL", "BRAND", "FILTER", "DRAFT")
    end
  end

  around { |example| Dir.mktmpdir { |dir| @dir = File.realpath(dir); example.run } }

  def write(path, text)
    path = File.join(@dir, path)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, text)
  end

  # A gem with one feature and one fault.
  def build(fault = {}, cases: [ { "id" => "DEMO-001.1", "suite" => "host_spec", "file" => "spec/demo_spec.rb", "name" => "Demo hides it" } ])
    entry = { "id" => "demo", "change" => "It is shown.", "file" => "app/demo.rb", "from" => "true", "to" => "false", "cases" => [ "DEMO-001.1" ] }.merge(fault)
    write("app/demo.rb", "def hidden? = true\n")
    write("config/features/demo.yml", { "scenarios" => [ { "id" => "DEMO-001", "cases" => cases } ] }.to_yaml)
    write("config/deliberate_faults.yml", { "faults" => [ entry ] }.to_yaml)
    [ [ "init", "-q" ], [ "add", "." ], [ "-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false", "commit", "-qm", "demo" ] ].each do |args|
      out, status = Open3.capture2e("git", "-C", @dir, *args)
      raise out unless status.success?
    end
  end

  def problems = described_class.problems(described_class.load(@dir), @dir)

  describe ".problems" do
    it "accepts a complete fault" do
      build
      expect(problems).to eq([])
    end

    {
      "a condition that is gone" => [ { "from" => "nil" }, "demo: app/demo.rb has its `from` 0 times instead of once" ],
      "a condition that is there twice" => [ { "from" => "e" }, "demo: app/demo.rb has its `from` 3 times instead of once" ],
      "a change that is none" => [ { "to" => "true" }, "demo: it changes nothing" ],
      "a change that doesn't parse" => [ { "to" => "(" }, "demo: app/demo.rb doesn't parse with it" ],
      "a file that isn't there" => [ { "file" => "app/gone.rb" }, "demo: app/gone.rb is not a Ruby file under app or lib" ],
      "a file outside the gem's code" => [ { "file" => "spec/demo_spec.rb" }, "demo: spec/demo_spec.rb is not a Ruby file under app or lib" ],
      "an installed file" => [ { "file" => "app/chewy/demo.rb" }, "demo: app/chewy/demo.rb is copied into Mastodon, so changing it here has no effect" ],
      "an unknown test" => [ { "cases" => [ "DEMO-009.1" ] }, "demo: DEMO-009.1 is not a registered case that runs in Mastodon's RSpec" ],
      "no test" => [ { "cases" => [] }, "demo: it names no case" ],
      "a missing field" => [ { "change" => nil }, "demo: it needs id, change, file, from, to, cases and nothing else" ]
    }.each do |name, (fault, message)|
      it "reports #{name}" do
        build(fault)
        expect(problems).to eq([ message ])
      end
    end

    it "reports a test of another suite" do
      build({}, cases: [ { "id" => "DEMO-001.1", "suite" => "host_browser", "file" => "spec/demo_spec.rb", "name" => "Demo hides it" } ])
      expect(problems).to eq([ "demo: DEMO-001.1 is not a registered case that runs in Mastodon's RSpec" ])
    end
  end

  describe ".judge" do
    let(:cases) { [ { "id" => "DEMO-001.1", "file" => "spec/demo_spec.rb", "name" => "Demo hides it" } ] }

    def example(status, error: nil, name: "Demo hides it")
      { "file_path" => "./spec/demo_spec.rb", "full_description" => name, "status" => status }.merge(error ? { "exception" => { "class" => error, "message" => "expected\nmore" } } : {})
    end

    def judge(*examples, outside: 0, timed_out: false)
      results = { "examples" => examples, "summary" => { "errors_outside_of_examples_count" => outside } }
      described_class.judge(cases, described_class::Run.new(timed_out, timed_out ? nil : results)).to_a
    end

    it "counts a failed expectation as a detected fault" do
      expect(judge(example("failed", error: "RSpec::Expectations::ExpectationNotMetError"))).to eq([ "detected", [] ])
    end

    it "says which test missed a fault, also when another one noticed it" do
      cases << { "id" => "DEMO-001.2", "file" => "spec/demo_spec.rb", "name" => "Demo hides more" }
      noticed = example("failed", error: "RSpec::Expectations::ExpectationNotMetError")

      expect(judge(noticed, example("passed", name: "Demo hides more"))).to eq([ "survived", [ "DEMO-001.2 passed: Demo hides more" ] ])
    end

    it "keeps a time-out and errors apart from detected faults" do
      expect(judge(timed_out: true)).to eq([ "timeout", [ "the tests did not finish" ] ])
      expect(judge(example("failed", error: "PG::ConnectionBad"))).to eq([ "error", [ "DEMO-001.1 stopped with PG::ConnectionBad: expected" ] ])
      expect(judge(example("pending"))).to eq([ "error", [ "DEMO-001.1 did not run (pending)" ] ])
      expect(judge).to eq([ "error", [ "DEMO-001.1 did not run (missing)" ] ])
      expect(judge(example("passed"), outside: 1)).to eq([ "error", [ "RSpec could not load the tests" ] ])
      expect(described_class.judge(cases, described_class::Run.new(false, nil)).to_a).to eq([ "error", [ "RSpec left no results" ] ])
    end
  end

  describe ".run" do
    # Stands in for RSpec: reads the code, so that a fault has a real effect.
    def run(*argv, &rspec)
      out = StringIO.new
      rspec ||= ->(_cases) { File.read(File.join(@dir, "app/demo.rb")).include?("true") ? "passed" : "failed" }
      runner = lambda do |cases, *|
        examples = cases.map do |entry|
          { "file_path" => "./#{entry['file']}", "full_description" => entry["name"], "status" => rspec.call(cases), "exception" => { "class" => "RSpec::Expectations::ExpectationNotMetError", "message" => "" } }
        end
        described_class::Run.new(false, { "examples" => examples, "summary" => { "errors_outside_of_examples_count" => 0 } })
      end
      code = described_class.run([ "--gem", @dir, "--out", File.join(@dir, "out"), *argv ], out: out, runner: runner)
      [ code, out.string ]
    end

    def report = JSON.parse(File.read(File.join(@dir, "out/faults.json")))

    it "detects the fault, restores the file and writes the result" do
      build
      expect(run).to match([ 0, /1 of 1 deliberate faults detected/ ])
      expect(File.read(File.join(@dir, "app/demo.rb"))).to eq("def hidden? = true\n")
      expect(report).to include("verdict" => "passed", "counts" => { "detected" => 1, "survived" => 0, "timeout" => 0, "error" => 0 })
      expect(File.read(File.join(@dir, "out/faults.md"))).to include("| demo | It is shown. | DEMO-001.1 | detected |")
    end

    it "fails when a fault survives" do
      build
      expect(run { "passed" }).to match([ 1, /demo survived: DEMO-001.1 passed: Demo hides it/ ])
      expect(report["verdict"]).to eq("failed")
    end

    it "keeps the table whole when a text has a pipe or a backslash" do
      build({ "change" => 'It shows a|b and a\\|b.' })
      run
      expect(File.read(File.join(@dir, "out/faults.md"))).to include('| demo | It shows a\\|b and a\\\\\\|b. | DEMO-001.1 |')
    end

    it "is blocked when the tests fail without a fault, before it changes anything" do
      build
      expect(run { "failed" }).to match([ 3, /The tests don't pass without a fault/ ])
      expect(report).to include("verdict" => "blocked", "faults" => [])
    end

    # A fault can leave something in Redis that makes every later test fail.
    it "is blocked when the tests no longer pass after the last fault" do
      build
      calls = 0
      expect(run { (calls += 1) == 1 ? "passed" : "failed" }).to match([ 3, /The tests don't pass anymore/ ])
    end

    it "refuses a checkout with changes, an invalid list and an unknown fault" do
      build
      expect(run("--only", "other")).to match([ 2, /There is no fault other/ ])
      write("app/demo.rb", "def hidden? = true # mine\n")
      expect(run).to match([ 2, %r{app/demo.rb has changes that aren't committed} ])
      expect(File.read(File.join(@dir, "app/demo.rb"))).to include("mine")

      build({ "from" => "gone" })
      expect(run).to match([ 2, /0 times instead of once/ ])
    end

    it "restores the file when it is stopped" do
      build
      calls = 0
      expect { run { (calls += 1) == 1 ? "passed" : raise(Interrupt) } }.to raise_error(Interrupt)
      expect(File.read(File.join(@dir, "app/demo.rb"))).to eq("def hidden? = true\n")
    end
  end

  describe ".execute" do
    it "stops a command that takes too long, with its children" do
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      expect(described_class.execute([ "sh", "-c", "sleep 30 & wait" ], dir: @dir, log: File.join(@dir, "log"), timeout: 0.3)).to be(true)
      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 10
      expect(described_class.execute([ "true" ], dir: @dir, log: File.join(@dir, "log"), timeout: 10)).to be(false)
    end
  end
end
