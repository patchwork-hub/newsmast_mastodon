# frozen_string_literal: true

require "json"
require "yaml"
require_relative "../../../script/upstream/release_monitor"

RSpec.describe ReleaseMonitor do
  let(:config) do
    described_class.load_config("version" => 1, "repository" => "mastodon/mastodon", "tracked_lines" => [ "4.7" ],
                                "maintenance_lines" => [ "4.6" ])
  end

  def sha(tag) = Digest::SHA1.hexdigest(tag)

  def tag(name, commit = sha(name)) = { "name" => name, "commit" => { "sha" => commit } }

  def release(name, body: "## Changelog\n- fixes", prerelease: false, draft: false)
    { "tag_name" => name, "body" => body, "prerelease" => prerelease, "draft" => draft,
      "html_url" => "https://github.com/mastodon/mastodon/releases/tag/#{name}", "published_at" => "2026-12-01T00:00:00Z" }
  end

  def evaluate(releases:, tags: releases.map { |r| tag(r["tag_name"]) }, **options)
    described_class.evaluate(releases: releases, tags: tags, config: config, current: "4.7.7", **options)
  end

  it "is up to date when nothing newer is on the tracked lines" do
    report = evaluate(releases: [ release("v4.7.6"), release("v4.7.7") ])
    expect(report).to include("status" => "up_to_date", "target" => nil, "intermediate" => [], "flags" => [], "issue_key" => nil)
    expect(described_class.markdown(report)).to include("No newer stable release")
  end

  it "picks the newest release as the target and lists every intermediate one" do
    report = evaluate(releases: %w[v4.7.7 v4.7.8 v4.7.9 v4.7.10].map { |t| release(t) })
    expect(report["target"]).to include("tag" => "v4.7.10", "commit" => sha("v4.7.10"), "notes" => true)
    expect(report["intermediate"].map { |e| e["tag"] }).to eq(%w[v4.7.8 v4.7.9])
    expect(report).to include("status" => "action", "issue_key" => "newsmast-mastodon-upgrade:v4.7.10")
  end

  it "ignores prereleases and drafts, and reports them apart" do
    releases = [ release("v4.7.7"), release("v4.8.0-beta.1", prerelease: true), release("v4.7.8", draft: true) ]
    report = evaluate(releases: releases, tags: [ tag("v4.7.7"), tag("v4.8.0-beta.1") ])
    expect(report).to include("target" => nil, "prereleases" => [ "v4.8.0-beta.1" ], "status" => "up_to_date")
  end

  it "reports maintenance-line backports separately, never as targets" do
    report = evaluate(releases: [ release("v4.6.12", body: "Fixes CVE-2026-12345"), release("v4.7.7") ])
    expect(report["target"]).to be_nil
    expect(report["maintenance"]).to match([ { "line" => "4.6", "latest" => "v4.6.12",
                                               "release" => include("tag" => "v4.6.12", "security" => true) } ])
    expect(described_class.markdown(report)).to include("Maintenance lines (not upgrade targets)", "mentions security fixes")
  end

  it "flags missing notes, tags without releases and stable versions marked prerelease" do
    releases = [ release("v4.7.8", body: " "), release("v4.7.10", prerelease: true) ]
    report = evaluate(releases: releases, tags: [ tag("v4.7.8"), tag("v4.7.9"), tag("v4.7.10") ])
    expect(report["flags"].map { |f| [ f["kind"], f["tag"] ] })
      .to contain_exactly([ "missing_notes", "v4.7.8" ], [ "missing_release", "v4.7.9" ], [ "prerelease_marked", "v4.7.10" ])
    expect(report["target"]["tag"]).to eq("v4.7.10")
  end

  it "flags a tag whose target moved since the recorded snapshot, and asks for review" do
    report = evaluate(releases: [ release("v4.7.8") ], tags: [ tag("v4.7.8", "f" * 40) ], snapshot: { "v4.7.8" => sha("v4.7.8") })
    expect(report["status"]).to eq("review")
    expect(report["flags"]).to include(include("kind" => "tag_moved", "tag" => "v4.7.8"))
  end

  it "flags a newer release line that is not tracked" do
    report = evaluate(releases: [ release("v4.7.7"), release("v4.8.0") ])
    expect(report["target"]).to be_nil
    expect(report["flags"]).to include(include("kind" => "untracked_line", "tag" => "v4.8"))
    expect(report["status"]).to eq("action")
  end

  it "never reports an incomplete feed as up to date" do
    report = evaluate(releases: [ release("v4.7.7") ], errors: [ "tags page 3 failed" ])
    expect(report["status"]).to eq("incomplete")
    expect(described_class.markdown(report)).to include("not an all-clear", "unknown until the feed can be read")
    expect(described_class.evaluate(releases: nil, tags: [], config: config, current: "4.7.7")["status"]).to eq("incomplete")
  end

  it "gives a replayed feed the same report, issue key and issue body, keeping human notes" do
    releases = %w[v4.7.8 v4.7.9].map { |t| release(t) }
    first = evaluate(releases: releases)
    replay = evaluate(releases: releases.reverse)
    expect(JSON.generate(replay)).to eq(JSON.generate(first))

    body = described_class.issue_body(first)
    edited = "#{body}\nChecked the 4.7.9 notes. -- @maintainer\n"
    expect(described_class.issue_body(replay, edited)).to eq(edited)

    newer = evaluate(releases: releases + [ release("v4.7.10") ])
    updated = described_class.issue_body(newer, edited)
    expect(updated).to include("v4.7.10", "Checked the 4.7.9 notes. -- @maintainer")
    expect(updated.scan(described_class::BEGIN_MARK).size).to eq(1)
  end

  it "rejects a config without tracked lines, with bad lines or with a bad repository" do
    expect { described_class.load_config("version" => 1, "repository" => "mastodon/mastodon") }.to raise_error(ReleaseMonitor::ConfigError, /tracked_lines/)
    expect { described_class.load_config("version" => 1, "repository" => "x", "tracked_lines" => [ "4.7" ]) }.to raise_error(ReleaseMonitor::ConfigError, /repository/)
    expect { described_class.load_config("version" => 1, "repository" => "a/b", "tracked_lines" => [ "4.7.7" ]) }.to raise_error(ReleaseMonitor::ConfigError, /MAJOR.MINOR/)
    expect { described_class.load_config("version" => 1, "repository" => "a/b", "tracked_lines" => [ "4.7" ], "maintenance_lines" => [ "4.7" ]) }
      .to raise_error(ReleaseMonitor::ConfigError, /both/)
  end

  it "loads the repository's own config" do
    config = described_class.load_config(YAML.safe_load_file(File.expand_path("../../../config/upstream_releases.yml", __dir__)))
    expect(config["repository"]).to eq("mastodon/mastodon")
  end
end
