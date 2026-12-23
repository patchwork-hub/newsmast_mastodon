# frozen_string_literal: true

require "fileutils"
require "json"
require "rbconfig"
require "stringio"
require "tmpdir"
require_relative "../../../script/release/ci_evidence"
require_relative "../../../script/release/check_ci_evidence"

# Runs the real GhClient (and the whole readiness check) against a fake `gh`
# on PATH. It checks the exact `gh` commands, the API paths, and how
# downloaded artifacts are read, without network access.
RSpec.describe CheckCiEvidence::GhClient do
  let(:repo) { "patchwork-hub/newsmast_mastodon" }
  let(:sha) { "a" * 40 }
  let(:client) { described_class.new(repo) }

  let(:fake_gh) do
    <<~RUBY
      require "fileutils"
      dir = ENV.fetch("FAKE_GH_DIR")
      File.open(File.join(dir, "calls"), "a") { |f| f.puts(ARGV.join(" ")) }
      if ARGV[0] == "api"
        path, query = ARGV.last.sub(%r{\\Arepos/[^/]+/[^/]+/}, "").split("?")
        if path.end_with?("/zip")
          $stdout.binmode
          print File.binread(File.join(dir, "zips", path.split("/")[-2] + ".zip"))
          exit
        end
        page = query.to_s[/\\bpage=(\\d+)/, 1].to_i
        file = File.join(dir, "api", path.tr("/", "_") + (page > 1 ? "-" + page.to_s : "") + ".json")
        abort("gh: Not Found (HTTP 404)") unless File.file?(file)
        print File.read(File.join(file))
      else
        abort("unexpected gh call: \#{ARGV.join(' ')}")
      end
    RUBY
  end

  def api(path, body)
    FileUtils.mkdir_p(File.join(@dir, "api"))
    File.write(File.join(@dir, "api", "#{path.tr('/', '_')}.json"), JSON.generate(body))
  end

  # files: { path in the archive => content }.
  def archive(id, files)
    source = File.join(@dir, "source-#{id}")
    files.each do |path, content|
      FileUtils.mkdir_p(File.dirname(File.join(source, path)))
      File.write(File.join(source, path), content.is_a?(String) ? content : JSON.generate(content))
    end
    FileUtils.mkdir_p(File.join(@dir, "zips"))
    system("zip", "-qr", File.join(@dir, "zips", "#{id}.zip"), ".", chdir: source, exception: true)
  end

  def calls = File.readlines(File.join(@dir, "calls"), chomp: true)

  around do |example|
    Dir.mktmpdir do |dir|
      @dir = dir
      bin = File.join(dir, "bin")
      FileUtils.mkdir_p(bin)
      File.write(File.join(bin, "gh"), "#!#{RbConfig.ruby}\n#{fake_gh}")
      File.chmod(0o755, File.join(bin, "gh"))
      original = ENV.to_h.slice("PATH", "FAKE_GH_DIR")
      ENV["PATH"] = "#{bin}#{File::PATH_SEPARATOR}#{ENV.fetch('PATH')}"
      ENV["FAKE_GH_DIR"] = dir
      example.run
    ensure
      ENV.update(original)
      ENV.delete("FAKE_GH_DIR") unless original.key?("FAKE_GH_DIR")
    end
  end

  it "calls the GitHub API for the repository with the JSON media type" do
    api("git/ref/tags/v4.7.7.1", { "object" => { "type" => "commit", "sha" => sha } })
    expect(client.get("git/ref/tags/v4.7.7.1")).to eq("object" => { "type" => "commit", "sha" => sha })
    expect(calls).to eq([ "api -H Accept: application/vnd.github+json repos/#{repo}/git/ref/tags/v4.7.7.1" ])
  end

  it "raises an ApiError naming the path when gh fails" do
    expect { client.get("git/ref/tags/v9.9.9.9") }
      .to raise_error(CheckCiEvidence::ApiError, %r{gh api repos/#{repo}/git/ref/tags/v9.9.9.9 failed: gh: Not Found \(HTTP 404\)})
  end

  it "reads a list page by page" do
    api("actions/runs/1/jobs", { "total_count" => 3, "jobs" => [ 1, 2 ] })
    api("actions/runs/1/jobs-2", { "total_count" => 3, "jobs" => [ 3 ] })
    expect(client.list("actions/runs/1/jobs?filter=all", "jobs")).to eq([ 1, 2, 3 ])
    expect(calls.map { |call| call.split("jobs?").last }).to eq(%w[filter=all&per_page=100&page=1 filter=all&per_page=100&page=2])
  end

  it "downloads an artifact by its ID and reads the results nearest to the top" do
    archive(7, "summary.json" => { "verdict" => "passed" }, "provenance.json" => { "run_id" => 1 }, "part/summary.json" => { "verdict" => "failed" }, "part/provenance.json" => {})
    expect(client.evidence("id" => 7, "name" => "x")).to eq("summary" => { "verdict" => "passed" }, "provenance" => { "run_id" => 1 })
    expect(calls).to eq([ "api repos/#{repo}/actions/artifacts/7/zip" ])
  end

  it "has nothing for a file that is missing, broken or there twice" do
    archive(8, "summary.json" => "{not json", "a/provenance.json" => {}, "b/provenance.json" => {})
    expect(client.evidence("id" => 8, "name" => "x")).to eq("summary" => nil, "provenance" => nil)
    archive(9, "other.json" => {})
    expect(client.evidence("id" => 9, "name" => "x")).to eq("summary" => nil, "provenance" => nil)
  end

  it "fails when an artifact can't be downloaded or isn't an archive" do
    expect { client.evidence("id" => 1, "name" => "x") }.to raise_error(CheckCiEvidence::ApiError)
    FileUtils.mkdir_p(File.join(@dir, "zips"))
    File.write(File.join(@dir, "zips", "2.zip"), "<html>")
    expect { client.evidence("id" => 2, "name" => "x") }.to raise_error(CheckCiEvidence::ApiError, /x is not a readable archive/)
  end
end
