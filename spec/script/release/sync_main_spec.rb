# frozen_string_literal: true

require "fileutils"
require "rbconfig"
require "stringio"
require "tmpdir"
require_relative "../../../script/release/sync_main"

RSpec.describe SyncMain do
  # GitHub with a ruleset on main: `refusals` merges fail before one succeeds.
  class FakeGitHub
    attr_accessor :tags, :compare, :branch, :pull, :refusals, :checks, :denied
    attr_reader :writes

    def initialize(sha)
      @sha = sha
      @tags = %w[v4.7.6.0 v4.7.7.0 v4.7.7.1 v4.6.3]
      @compare = "diverged"
      @refusals = 0
      @checks = []
      @writes = []
    end

    def open_pull(**change)
      { "number" => 7, "html_url" => "https://github.com/o/r/pull/7", "state" => "open", "merged" => false, "mergeable" => nil,
        "head" => { "sha" => @sha } }.merge(change.transform_keys(&:to_s))
    end

    def request(method, path, fields = {})
      @writes << [ method, path, fields ] unless method == "GET"
      return failure(403, "Resource not accessible by personal access token") if denied == path

      case [ method, path.sub(/\?.*/, "") ]
      in [ "GET", %r{\Acompare/main\.\.\.} ] then success("status" => compare)
      in [ "POST", "git/refs" ] then branch ? failure(422, "Reference already exists") : success(self.branch = fields["sha"])
      in [ "GET", %r{\Agit/ref/heads/} ] then branch ? success("object" => { "sha" => branch }) : failure(404, "Not Found")
      in [ "GET", "pulls" ] then success([ pull ].compact)
      in [ "POST", "pulls" ] then success(self.pull = open_pull)
      in [ "GET", "pulls/7" ] then success(pull)
      in [ "PUT", "pulls/7/merge" ] then merge
      in [ "GET", %r{\Acommits/.*/check-runs} ] then success("check_runs" => checks)
      in [ "DELETE", _ ] then success(nil)
      end
    end

    private

    def merge
      return success("merged" => true) if refusals.zero?

      self.refusals -= 1
      failure(405, "Required status check ci-ok is expected")
    end

    def success(body) = SyncMain::Response.new(body, 200)

    def failure(status, message) = SyncMain::Response.new(nil, status, "gh: #{message} (HTTP #{status})")
  end

  let(:sha) { "a" * 40 }
  let(:github) { FakeGitHub.new(sha) }
  let(:out) { StringIO.new }
  let(:waits) { [] }

  def sync(tag: "v4.7.7.1", wait: 120)
    described_class.run([ "--tag", tag, "--sha", sha, "--wait", wait.to_s ], env: { "GH_REPO" => "o/r" }, out: out, client: github,
                        sleeper: ->(seconds) { waits << seconds }, clock: -> { waits.sum })
  end

  def written = github.writes.map { |method, path, _fields| "#{method} #{path}" }

  it "opens a pull request with exactly the release and merges it with a merge commit" do
    expect(sync).to eq(0), out.string
    expect(written).to eq([ "POST git/refs", "POST pulls", "PUT pulls/7/merge", "DELETE git/refs/heads/release-sync/v4.7.7.1" ])
    expect(github.writes[0].last).to eq("ref" => "refs/heads/release-sync/v4.7.7.1", "sha" => sha)
    expect(github.writes[1].last).to include("base" => "main", "head" => "release-sync/v4.7.7.1")
    expect(github.writes[2].last).to include("merge_method" => "merge", "sha" => sha)
  end

  it "writes nothing for an older line, or when main has the release" do
    expect(sync(tag: "v4.7.6.0")).to eq(0)
    expect(out.string).to include("v4.7.6.0 is not the newest release (v4.7.7.1)")
    %w[identical behind].each do |status|
      github.compare = status
      expect(sync).to eq(0)
    end
    expect(github.writes).to be_empty
  end

  it "compares versions as numbers" do
    github.tags << "v4.7.7.10"
    expect(sync).to eq(0)
    expect(out.string).to include("not the newest release (v4.7.7.10)")
  end

  it "waits until GitHub allows the merge" do
    github.refusals = 3
    expect(sync).to eq(0)
    expect(waits).to eq([ 30, 30, 30 ])
  end

  it "continues with the branch and pull request of an earlier run" do
    github.branch = sha
    github.pull = github.open_pull
    expect(sync).to eq(0)
    expect(written).not_to include("POST pulls")
  end

  it "accepts that a maintainer merged it meanwhile" do
    github.refusals = 1
    github.pull = github.open_pull(state: "closed", merged: true)
    expect(sync).to eq(0)
  end

  describe "leaves the pull request to a maintainer" do
    {
      "a conflict" => [ { mergeable: false }, "it conflicts with main" ],
      "a closed pull request" => [ { state: "closed" }, "it was closed" ],
      "a branch that moved" => [ { head: { "sha" => "b" * 40 } }, "no longer at the released commit" ]
    }.each do |name, (change, message)|
      it "on #{name}, without waiting" do
        github.refusals = 99
        github.pull = github.open_pull(**change)
        expect(sync).to eq(1)
        expect(out.string).to include("https://github.com/o/r/pull/7 was not merged: ", message, "release.md")
        expect(waits).to be_empty
        expect(written).not_to include(a_string_starting_with("DELETE"))
      end
    end

    it "on a failed ci-ok, but waits for a running one" do
      github.refusals = 99
      github.checks = [ { "status" => "completed", "conclusion" => "failure" } ]
      expect(sync).to eq(1)
      expect(out.string).to include("ci-ok concluded failure")

      github.checks = [ { "status" => "in_progress", "conclusion" => nil } ]
      expect(sync(wait: 60)).to eq(1)
      expect(out.string).to include("could not be merged in time", "Merge it by hand with a merge commit")
      expect(waits).to eq([ 30, 30 ])
    end
  end

  it "refuses a branch of that name at another commit" do
    github.branch = "b" * 40
    expect(sync).to eq(1)
    expect(out.string).to include("release-sync/v4.7.7.1 exists but isn't at the released commit")
    expect(written).to eq([ "POST git/refs" ])
  end

  it "says which permission the token lacks" do
    github.denied = "pulls"
    expect(sync).to eq(2)
    expect(out.string).to include("MAIN_SYNC_TOKEN needs Pull requests write")
  end

  it "rejects a wrong call" do
    expect(sync(tag: "v4.7.7")).to eq(2)
    expect(described_class.run(%w[--tag v4.7.7.1 --sha abc], env: { "GH_REPO" => "o/r" }, out: out, client: github)).to eq(2)
    expect(described_class.run([ "--tag", "v4.7.7.1", "--sha", sha ], env: {}, out: out, client: github)).to eq(2)
    expect(github.writes).to be_empty
  end

  describe SyncMain::GhClient do
    around do |example|
      Dir.mktmpdir do |dir|
        @dir = dir
        File.write(File.join(dir, "gh"), <<~RUBY)
          #!#{RbConfig.ruby}
          File.write(File.join(__dir__, "call"), ARGV.join("\\n"))
          if ARGV.include?("PUT")
            puts '{"message":"not yet"}'
            abort "gh: not yet (HTTP 405)"
          end
          puts ARGV.include?("--paginate") ? "v1\\nv2" : '{"number":7}'
        RUBY
        File.chmod(0o755, File.join(dir, "gh"))
        original = ENV.fetch("PATH")
        ENV["PATH"] = "#{dir}#{File::PATH_SEPARATOR}#{original}"
        example.run
      ensure
        ENV["PATH"] = original
      end
    end

    it "passes fields to gh, and returns a refusal instead of raising" do
      client = described_class.new("o/r")
      expect(client.request("POST", "pulls", "base" => "main")).to have_attributes(ok?: true, body: { "number" => 7 })
      expect(File.read(File.join(@dir, "call")).split("\n")).to eq(%w[api --method POST repos/o/r/pulls -f base=main])
      expect(client.request("PUT", "pulls/7/merge")).to have_attributes(ok?: false, status: 405, error: "gh: not yet (HTTP 405)")
      expect(client.tags).to eq(%w[v1 v2])
    end
  end
end
