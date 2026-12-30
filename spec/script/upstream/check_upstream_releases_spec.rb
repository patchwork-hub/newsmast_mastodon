# frozen_string_literal: true

require "fileutils"
require "digest"
require "json"
require "rbconfig"
require "stringio"
require "tmpdir"
require_relative "../../../script/upstream/check_upstream_releases"

# Runs the real GhClient against a fake `gh` on PATH: the exact API paths,
# pagination, retries and truncation, without network access.
RSpec.describe CheckUpstreamReleases do
  let(:out) { StringIO.new }
  let(:err) { StringIO.new }

  def page(resource, number, items)
    FileUtils.mkdir_p(File.join(@dir, "api"))
    File.write(File.join(@dir, "api", "#{resource}-#{number}.json"), JSON.generate(items))
  end

  def tags(names) = names.map { |n| { "name" => n, "commit" => { "sha" => Digest::SHA1.hexdigest(n) } } }

  def releases(names) = names.map { |n| { "tag_name" => n, "body" => "notes", "prerelease" => false, "html_url" => "u" } }

  def calls = File.read(File.join(@dir, "calls")).lines.map(&:strip)

  around do |example|
    Dir.mktmpdir do |dir|
      @dir = dir
      bin = File.join(dir, "bin")
      FileUtils.mkdir_p(bin)
      File.write(File.join(bin, "gh"), <<~RUBY)
        #!#{RbConfig.ruby}
        dir = ENV.fetch("FAKE_GH_DIR")
        File.open(File.join(dir, "calls"), "a") { |f| f.puts(ARGV.join(" ")) }
        path = ARGV.last
        resource = path[%r{\\Arepos/mastodon/mastodon/(\\w+)\\?}, 1] or abort("unexpected path \#{path}")
        number = path[/[?&]page=(\\d+)/, 1]
        flaky = File.join(dir, "flaky-\#{resource}-\#{number}")
        if File.exist?(flaky) && File.read(flaky).to_i.positive?
          File.write(flaky, (File.read(flaky).to_i - 1).to_s)
          abort("gh: HTTP 502 Bad Gateway")
        end
        file = File.join(dir, "api", "\#{resource}-\#{number}.json")
        abort("gh: Not Found (HTTP 404)") unless File.file?(file)
        print File.read(file)
      RUBY
      File.chmod(0o755, File.join(bin, "gh"))
      path = ENV.fetch("PATH")
      ENV["PATH"] = "#{bin}#{File::PATH_SEPARATOR}#{path}"
      ENV["FAKE_GH_DIR"] = dir
      example.run
    ensure
      ENV["PATH"] = path
      ENV.delete("FAKE_GH_DIR")
    end
  end

  def run_check(*argv, **client_options)
    client = CheckUpstreamReleases::GhClient.new("mastodon/mastodon", sleeper: ->(_) { }, **client_options)
    described_class.run([ "--current", "4.7.7", *argv ], out: out, err: err, client: client)
  end

  it "reads every page, and reports the target and intermediate releases" do
    names = (8..107).map { |n| "v4.7.#{n}" }
    page("tags", 1, tags(names.first(100)))
    page("tags", 2, tags(names.drop(100)))
    page("releases", 1, releases(names.first(100)))
    page("releases", 2, releases(names.drop(100)))
    expect(run_check("--json", File.join(@dir, "report.json"))).to eq(0)
    report = JSON.parse(File.read(File.join(@dir, "report.json")))
    expect(report["target"]["tag"]).to eq("v4.7.107")
    expect(report["intermediate"].size).to eq(99)
    expect(calls).to include("api -H Accept: application/vnd.github+json repos/mastodon/mastodon/tags?per_page=100&page=2")
  end

  it "retries a transient failure" do
    page("tags", 1, tags(%w[v4.7.8]))
    page("releases", 1, releases(%w[v4.7.8]))
    File.write(File.join(@dir, "flaky-tags-1"), "2")
    expect(run_check).to eq(0)
    expect(out.string).to include("Upgrade target: [v4.7.8]")
  end

  it "never gives an all-clear when a read keeps failing or the feed is truncated" do
    page("releases", 1, releases(%w[v4.7.7]))
    File.write(File.join(@dir, "flaky-tags-1"), "9")
    page("tags", 1, tags(%w[v4.7.7]))
    expect(run_check("--write-snapshot", File.join(@dir, "snapshot.json"))).to eq(3)
    expect(out.string).to include("not an all-clear", "HTTP 502")
    expect(File).not_to exist(File.join(@dir, "snapshot.json"))

    FileUtils.rm_f(File.join(@dir, "flaky-tags-1"))
    page("tags", 1, tags((1..100).map { |n| "v1.0.#{n}" }))
    out.truncate(0)
    expect(run_check(max_pages: 1)).to eq(3)
    expect(out.string).to include("more than 1 pages; the feed was truncated")
  end

  it "records tag targets and asks for review when one moves" do
    page("tags", 1, tags(%w[v4.7.8]))
    page("releases", 1, releases(%w[v4.7.8]))
    snapshot = File.join(@dir, "snapshot.json")
    expect(run_check("--write-snapshot", snapshot)).to eq(0)
    expect(JSON.parse(File.read(snapshot))).to eq("v4.7.8" => Digest::SHA1.hexdigest("v4.7.8"))

    page("tags", 1, [ { "name" => "v4.7.8", "commit" => { "sha" => "f" * 40 } } ])
    expect(run_check("--snapshot", snapshot)).to eq(1)
    expect(out.string).to include("v4.7.8 now points to #{'f' * 40}")
  end

  it "previews the issue that the monitor would open, and writes nothing" do
    page("tags", 1, tags(%w[v4.7.8]))
    page("releases", 1, releases(%w[v4.7.8]))
    preview = File.join(@dir, "issue.md")
    expect(run_check("--issue-preview", preview)).to eq(0)
    expect(File.read(preview)).to include("preview only, nothing was written", "Key: newsmast-mastodon-upgrade:v4.7.8",
                                  "Title: Upgrade to Mastodon 4.7.8", ReleaseMonitor::BEGIN_MARK)
    expect(calls).to all(start_with("api -H Accept: application/vnd.github+json repos/mastodon/mastodon/"))
  end

  it "rejects invalid arguments" do
    expect(described_class.run([ "--current", "4.7" ], out: out, err: err)).to eq(2)
    expect(described_class.run([ "extra" ], out: out, err: err)).to eq(2)
  end
end
