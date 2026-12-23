# frozen_string_literal: true

require "json"
require "rbconfig"
require "stringio"
require "tmpdir"
require "yaml"
require_relative "../../../script/upstream/write_release_issues"

RSpec.describe WriteReleaseIssues do
  # The repository's issues, with numbers as GitHub gives them.
  class FakeIssues
    attr_accessor :labels, :failure
    attr_reader :all, :writes

    def initialize
      @all = []
      @labels = %w[bug mastodon-upgrade]
      @writes = 0
    end

    def issues = failure ? raise(CheckUpstreamReleases::ApiError, failure) : all.map(&:dup)

    def add(title:, body:, by: WriteReleaseIssues::BOT, state: "open", labels: [])
      all << { "number" => all.size + 1, "html_url" => "https://github.com/o/r/issues/#{all.size + 1}", "title" => title, "body" => body,
               "state" => state, "labels" => labels, "user" => { "login" => by } }
      all.last
    end

    def create(fields)
      @writes += 1
      add(**fields.transform_keys(&:to_sym))
    end

    def update(number, fields)
      @writes += 1
      all.find { |issue| issue["number"] == number }.merge!(fields)
    end
  end

  let(:github) { FakeIssues.new }
  let(:out) { StringIO.new }

  def report(*names, errors: [], snapshot: {})
    releases = names.map { |name| { "tag_name" => name, "body" => "notes", "html_url" => "https://github.com/mastodon/mastodon/releases/tag/#{name}" } }
    config = ReleaseMonitor.load_config("version" => 1, "repository" => "mastodon/mastodon", "tracked_lines" => [ "4.7" ])
    ReleaseMonitor.evaluate(releases: releases, tags: names.map { |name| { "name" => name, "commit" => { "sha" => Digest::SHA1.hexdigest(name) } } },
                            config: config, current: "4.7.7", errors: errors, snapshot: snapshot)
  end

  def write(report, *argv)
    Dir.mktmpdir do |dir|
      path = File.join(dir, "report.json")
      File.write(path, JSON.generate(report))
      return described_class.run([ "--report", path, *argv ], env: { "GH_REPO" => "o/r" }, out: out, client: github)
    end
  end

  def titles = github.all.map { |issue| issue["title"] }

  it "opens one issue per target, however often the same releases are read" do
    3.times { expect(write(report("v4.7.8"))).to eq(0) }

    expect(titles).to eq([ "Upgrade to Mastodon 4.7.8" ])
    expect(github.writes).to eq(1)
    expect(github.all.first).to include("labels" => [ "mastodon-upgrade" ], "body" => include("newsmast-mastodon-upgrade:v4.7.8", "## Notes"))
    expect(out.string).to include("(https://github.com/o/r/issues/1): opened", "(https://github.com/o/r/issues/1): up to date")
  end

  it "updates only the generated section, also after an edit on GitHub" do
    write(report("v4.7.8"))
    issue = github.all.first
    issue.merge!("title" => "4.7.8, this week", "body" => "#{issue['body']}\n@sam checks the notes.\n".gsub("\n", "\r\n"))
    expect(write(report("v4.7.8"))).to eq(0)
    expect(github.writes).to eq(1) # other line endings are not a change

    expect(write(report("v4.7.8", snapshot: { "v4.7.8" => "f" * 40 }))).to eq(0)
    expect(github.all.size).to eq(1)
    expect(issue).to include("title" => "4.7.8, this week", "state" => "open")
    expect(issue["body"]).to include("now points to", "@sam checks the notes.")
  end

  it "opens another issue for a newer target, and leaves the older one" do
    write(report("v4.7.8"))
    before = github.all.first.dup
    write(report("v4.7.8", "v4.7.9"))
    expect(titles).to eq([ "Upgrade to Mastodon 4.7.8", "Upgrade to Mastodon 4.7.9" ])
    expect(github.all.first).to eq(before)
  end

  it "doesn't open or change an issue that was closed" do
    write(report("v4.7.8"))
    github.all.first.merge!("state" => "closed", "body" => github.all.first["body"].sub("v4.7.8]", "old]"))
    expect(write(report("v4.7.8"))).to eq(0)
    expect(github.writes).to eq(1)
    expect(out.string).to include("closed, left as it is")
  end

  it "finds its issue by title when somebody removed the generated section" do
    write(report("v4.7.8"))
    github.all.first["body"] = "Only our notes."
    write(report("v4.7.8"))
    expect(github.all.size).to eq(1)
    expect(github.all.first["body"]).to start_with(ReleaseMonitor::BEGIN_MARK).and end_with("Only our notes.")
  end

  it "never uses an issue that somebody else wrote with the same key and title" do
    forged = github.add(title: "Upgrade to Mastodon 4.7.8", body: "<!-- newsmast-mastodon-upgrade:v4.7.8 -->", by: "visitor", state: "closed")
    before = forged.dup
    write(report("v4.7.8"))
    expect(forged).to eq(before)
    expect(github.all.size).to eq(2)
  end

  it "opens an issue to decide on a release line that isn't tracked" do
    2.times { write(report("v4.7.7", "v4.8.0", "v4.8.1")) }
    expect(titles).to eq([ "Decide whether to support Mastodon 4.8" ])
    expect(github.all.first["body"]).to include("newsmast-mastodon-upgrade:line-4.8", %(add `"4.8"` to `tracked_lines`), "It targets Mastodon 4.7.7")
    expect(github.writes).to eq(1)
  end

  it "writes nothing from an incomplete feed, or when there is nothing newer" do
    expect(write(report("v4.7.8", errors: [ "tags page 2 failed" ]))).to eq(0)
    expect(ReleaseMonitor.issues(report("v4.7.8", errors: [ "tags page 2 failed" ]))).to be_empty
    expect(write(report("v4.7.7"))).to eq(0)
    expect(github.writes).to eq(0)
  end

  it "writes nothing when the existing issues can't all be read" do
    github.failure = "issues: more than 100 pages; the feed was truncated"
    expect(write(report("v4.7.8"))).to eq(1)
    expect(github.writes).to eq(0)
  end

  it "uses the label only if the repository has it" do
    github.labels = %w[bug]
    write(report("v4.7.8"))
    expect(github.all.first["labels"]).to eq([])
  end

  it "says what it would write with --dry-run" do
    expect(write(report("v4.7.8"), "--dry-run")).to eq(0)
    expect(out.string).to include("Upgrade to Mastodon 4.7.8: would be opened")
    expect(github.writes).to eq(0)
  end

  it "rejects a wrong call" do
    expect(described_class.run([], env: { "GH_REPO" => "o/r" }, out: out, client: github)).to eq(2)
    expect(described_class.run(%w[--report /nonexistent], env: { "GH_REPO" => "o/r" }, out: out, client: github)).to eq(2)
    expect(write({ "status" => "action" })).to eq(2)
  end

  describe WriteReleaseIssues::GhClient do
    around do |example|
      Dir.mktmpdir do |dir|
        @dir = dir
        File.write(File.join(dir, "gh"), <<~RUBY)
          #!#{RbConfig.ruby}
          File.open(File.join(__dir__, "calls"), "a") { |f| f.puts(ARGV.join(" ")) }
          if ARGV.include?("--input")
            File.write(File.join(__dir__, "sent"), $stdin.read)
            abort "gh: Resource not accessible (HTTP 403)" if ARGV.include?("PATCH")
            puts '{"html_url":"u"}'
          else
            puts '[{"number":1},{"number":2,"pull_request":{}}]'
          end
        RUBY
        File.chmod(0o755, File.join(dir, "gh"))
        original = ENV.fetch("PATH")
        ENV["PATH"] = "#{dir}#{File::PATH_SEPARATOR}#{original}"
        example.run
      ensure
        ENV["PATH"] = original
      end
    end

    it "reads open and closed issues without pull requests, and reports a refused write" do
      client = described_class.new("o/r")
      expect(client.issues).to eq([ { "number" => 1 } ])
      expect(client.create("title" => "t")).to eq("html_url" => "u")
      expect(JSON.parse(File.read(File.join(@dir, "sent")))).to eq("title" => "t")
      expect { client.update(1, "body" => "b") }.to raise_error(WriteReleaseIssues::ApiError, /HTTP 403/)
      expect(File.readlines(File.join(@dir, "calls"), chomp: true)).to eq([
        "api -H Accept: application/vnd.github+json repos/o/r/issues?state=all&per_page=100&page=1",
        "api --method POST repos/o/r/issues --input -", "api --method PATCH repos/o/r/issues/1 --input -"
      ])
    end
  end

  it "runs in a job of its own, only on the default branch, after a complete report" do
    jobs = YAML.safe_load_file(File.expand_path("../../../.github/workflows/mastodon-release-monitor.yml", __dir__), aliases: true)["jobs"]

    expect(jobs["report"]).not_to have_key("permissions") # the workflow's: read only
    expect(jobs.dig("issues", "permissions")).to eq("contents" => "read", "actions" => "read", "issues" => "write")
    expect(jobs.dig("issues", "needs")).to eq("report")
    expect(jobs.dig("issues", "if").split.join(" ")).to eq(
      "${{ !cancelled() && (needs.report.outputs.status == 'action' || needs.report.outputs.status == 'review') " \
      "&& (github.event_name == 'schedule' || github.ref_name == github.event.repository.default_branch) " \
      "&& vars.MASTODON_RELEASE_ISSUES != 'off' }}"
    )
  end
end
