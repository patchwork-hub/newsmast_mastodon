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
        path = ARGV.last.sub(%r{\\Arepos/[^/]+/[^/]+/}, "").sub(/\\?.*/, "")
        file = File.join(dir, "api", path.tr("/", "_") + ".json")
        abort("gh: Not Found (HTTP 404)") unless File.file?(file)
        print File.read(File.join(file))
      elsif ARGV[0..1] == %w[run download]
        abort("no valid artifacts found to download") unless Dir.exist?(File.join(dir, "artifacts"))
        target = ARGV[ARGV.index("--dir") + 1]
        Dir.children(File.join(dir, "artifacts")).each { |name| FileUtils.cp_r(File.join(dir, "artifacts", name), target) }
      else
        abort("unexpected gh call: \#{ARGV.join(' ')}")
      end
    RUBY
  end

  def api(path, body)
    FileUtils.mkdir_p(File.join(@dir, "api"))
    File.write(File.join(@dir, "api", "#{path.tr('/', '_')}.json"), JSON.generate(body))
  end

  def artifact(name, summary)
    FileUtils.mkdir_p(File.join(@dir, "artifacts", name))
    File.write(File.join(@dir, "artifacts", name, "summary.json"), summary.is_a?(String) ? summary : JSON.generate(summary))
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

  it "downloads only evidence artifacts and reads each summary, tolerating a broken one" do
    artifact("spec-evidence-host", { "suite" => "host", "verdict" => "passed" })
    artifact("spec-evidence-standalone-ruby-3.4", "{not json")
    expect(client.evidence_summaries(42)).to eq("spec-evidence-host" => { "suite" => "host", "verdict" => "passed" },
                                                "spec-evidence-standalone-ruby-3.4" => nil)
    expect(calls.first).to match(%r{\Arun download 42 --repo #{repo} --pattern spec-evidence-\* --pattern verification-\* --dir \S+\z})
  end

  it "returns no summaries when the run has no evidence artifacts" do
    expect(client.evidence_summaries(42)).to eq({})
  end

  it "passes a release end to end through gh" do
    api("git/ref/tags/v4.7.7.1", { "object" => { "type" => "commit", "sha" => sha } })
    run = { "id" => 10, "name" => "CI", "path" => ".github/workflows/ci.yml", "event" => "push", "head_branch" => "mastodon-4.7.7",
            "head_sha" => sha, "run_number" => 5, "run_attempt" => 1, "status" => "completed", "conclusion" => "success",
            "html_url" => "https://github.com/#{repo}/actions/runs/10", "repository" => { "full_name" => repo },
            "head_repository" => { "full_name" => repo } }
    api("actions/runs", { "workflow_runs" => [ run ] })
    names = CiEvidence::REQUIRED_JOBS.flat_map { |job| job == "test" ? [ "test (3.4)" ] : [ job ] }
    api("actions/runs/10/jobs", { "jobs" => names.map { |name| { "name" => name, "conclusion" => "success" } } })
    identity = ->(mode) { { "mode" => mode, "gem_version" => "4.7.7.1", "mastodon_version" => mode == "host" ? "4.7.7" : nil } }
    artifact("spec-evidence-host", { "suite" => "host", "verdict" => "passed", "errors" => [], "identity" => identity.call("host") })
    artifact("spec-evidence-standalone-ruby-3.4",
             { "suite" => "standalone", "verdict" => "passed", "errors" => [], "identity" => identity.call("standalone") })

    %w[database-upgrade frontend search regressions host-core-part host-core].each { |job| artifact("verification-#{job}", { "verdict" => "passed" }) }

    out = StringIO.new
    status = CheckCiEvidence.run([ "--repo", repo, "--tag", "v4.7.7.1" ], env: {}, out: out)
    expect(status).to eq(0), out.string
    expect(calls.map { |c| c.split.values_at(0, 1).join(" ") }).to eq([ "api -H", "api -H", "api -H", "run download" ])
    expect(calls[1]).to end_with("repos/#{repo}/actions/runs?head_sha=#{sha}&per_page=100")
    expect(calls[2]).to end_with("repos/#{repo}/actions/runs/10/jobs?filter=latest&per_page=100")
  end
end
