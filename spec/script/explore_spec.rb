# frozen_string_literal: true

require "open3"
require "rbconfig"
require "tmpdir"
require "yaml"

require_relative "../../script/explore/exploration"

RSpec.describe Exploration do
  root = File.expand_path("../..", __dir__)

  around { |example| Dir.mktmpdir { |dir| @dir = dir and example.run } }

  let(:report) do
    missions = described_class::MISSIONS.map do |mission|
      { "id" => mission["id"], "verdict" => "passed", "tried" => "All of it", "not_tried" => "", "screenshots" => [ "page.jpg" ] }
    end
    { "mastodon" => "4.7.9", "explored_on" => "2026-12-16", "explored_by" => "An assistant", "findings" => [],
      "known_log_problems" => [], "missions" => missions }
  end
  let(:script) { File.join(root, "script/explore/exploration.rb") }
  let(:finding) { { "title" => "A reply is lost", "mission" => "composer", "cause" => "gem", "status" => "fixed", "test" => "a_spec.rb" } }
  let(:composer) { report["missions"].first }

  before do
    File.write(File.join(@dir, "page.jpg"), "picture")
    log("web.1 | Completed 200 OK in 5ms", "web.1 | rescue_from handled ActionController::RoutingError (No route matches x) - a.rb")
  end

  def log(*lines) = File.write(File.join(@dir, "server.log"), lines.join("\n"))
  def gaps = described_class.new(report, dir: @dir).gaps

  def run(*arguments)
    output, status = Open3.capture2e(RbConfig.ruby, script, *arguments)
    [ output, status.exitstatus ]
  end

  it "accepts a complete report" do
    expect(gaps).to eq([])
  end

  it "wants every mission once, and no other" do
    report["missions"].shift
    report["missions"] << report["missions"].first << { "id" => "other" }
    expect(gaps).to eq([ "other: no such mission", "composer: missing", "local-only: there more than once" ])
  end

  it "wants a verdict, what was tried, and a screenshot that exists" do
    composer["verdict"] = "fine"
    expect(gaps).to eq([ "composer: the verdict must be one of passed, problem, not_explored" ])
    composer.merge!("verdict" => "passed", "tried" => " ", "screenshots" => [])
    expect(gaps).to eq([ "composer: say in tried what you did and saw", "composer: no screenshot" ])
    composer.merge!("tried" => "All", "screenshots" => [ "other.jpg", "../page.jpg" ])
    expect(gaps).to eq([ "composer: no screenshot other.jpg in #{@dir}", "composer: no screenshot ../page.jpg in #{@dir}" ])
  end

  it "wants a reason for a mission that was left out, and a finding for a problem" do
    composer.merge!("verdict" => "not_explored", "screenshots" => [])
    expect(gaps).to eq([ "composer: say in not_tried why it was not explored" ])
    composer["not_tried"] = "No time"
    expect(gaps).to eq([])
    composer.merge!("verdict" => "problem", "screenshots" => [ "page.jpg" ])
    expect(gaps).to eq([ "composer: a problem needs a finding" ])
    report["findings"] << finding
    expect(gaps).to eq([])
  end

  it "wants a test for a fix, and a person for what is accepted" do
    report["findings"] << finding.except("test") << finding.merge("status" => "accepted", "cause" => "weather")
    expect(gaps).to eq([ "finding 1 (A reply is lost): a fix needs a test",
                         "finding 2 (A reply is lost): the cause must be one of gem, mastodon, tools",
                         "finding 2 (A reply is lost): say in accepted_by who accepted it" ])
  end

  it "wants an explanation for each server error, failed job and exception in the log" do
    log("\e[36mweb.1 | Completed 500 Internal Server Error in 12ms (Views: 1ms)", "web.1 | Completed 500 Internal Server Error in 9ms",
        "web.1 | NoMethodError - undefined method 'x' for nil:", "sidekiq.1 | INFO class=DistributionWorker elapsed=0.1: fail")
    expect(gaps).to eq([ "server.log: Completed 500 Internal Server Error (2 times)",
                         "server.log: NoMethodError - undefined method 'x' for nil: (1 times)",
                         "server.log: class=DistributionWorker elapsed=0.1: fail (1 times)" ])
    report["known_log_problems"] = [ { "pattern" => "Completed 500", "reason" => "Mastodon's" }, { "pattern" => "undefined method 'x'", "reason" => "" },
                                     { "pattern" => "DistributionWorker", "reason" => "Stopped the server" } ]
    expect(gaps).to eq([ "server.log: NoMethodError - undefined method 'x' for nil: (1 times)" ])
    File.delete(File.join(@dir, "server.log"))
    expect(gaps).to eq([ "no server.log in #{@dir}" ])
  end

  it "writes a form that is not complete until it is filled in, and never overwrites one" do
    expect(run("form", "--to", "v4.7.9", "--out", @dir)).to match([ /Fill in/, 0 ])
    path = File.join(@dir, "exploration.yml")
    form = YAML.safe_load_file(path)
    expect(form["mastodon"]).to eq("4.7.9")
    expect(form["missions"].map { |mission| mission["id"] }).to eq(described_class::MISSIONS.map { |mission| mission["id"] })
    expect(run("check", "--out", @dir)).to match([ /MISSING  composer: .*not complete/m, 1 ])

    File.write(path, report.to_yaml)
    expect(run("form", "--to", "4.7.9", "--out", @dir)).to match([ /Kept/, 0 ])
    expect(run("check", "--out", @dir)).to eq([ "The exploration is complete.\n", 0 ])
    File.write(path, report.merge("findings" => [ finding.merge("status" => "open") ]).to_yaml)
    expect(run("check", "--out", @dir)).to eq([ "DECIDE   A reply is lost\nThe exploration is not complete.\n", 1 ])
  end

  it "refuses bad usage and a report that it can't read" do
    expect(run("form", "--out", @dir).last).to eq(2)
    expect(run("check").last).to eq(2)
    expect(run("check", "--out", @dir, "--other").last).to eq(2)
    expect(run("check", "--out", File.join(@dir, "none"))).to match([ /Cannot read the report/, 1 ])
  end

  it "keeps complete reports of past explorations, with tests that exist" do
    paths = Dir[File.join(root, "docs/internal/mastodon-upgrade/reports/exploration-*.yml")]
    expect(paths).to_not be_empty
    paths.each do |path|
      kept = YAML.safe_load_file(path)
      expect(described_class.new(kept).gaps).to(eq([]), path)
      kept["findings"].filter_map { |entry| entry["test"] }.each { |test| expect(File).to exist(File.join(root, test)) }
    end
  end
end
