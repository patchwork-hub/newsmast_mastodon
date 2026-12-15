# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "stringio"
require "tmpdir"
require "yaml"
require_relative "../../../script/release/prepare_host_pin"

RSpec.describe PrepareHostPin do
  let(:repo) { "patchwork-hub/newsmast_mastodon" }
  let(:tag) { "v4.7.7.1" }
  let(:out) { StringIO.new }

  around { |example| Dir.mktmpdir { |dir| @dir = File.realpath(dir); example.run } }

  def git(repo, *args)
    text, err, status = Open3.capture3("git", "-C", repo, "-c", "user.name=spec", "-c", "user.email=spec@example.test",
                                       "-c", "commit.gpgsign=false", "-c", "tag.gpgsign=false", *args)
    raise "git #{args.join(' ')} failed: #{err}" unless status.success?

    text.strip
  end

  def write(root, path, content)
    FileUtils.mkdir_p(File.dirname(File.join(root, path)))
    File.binwrite(File.join(root, path), content)
  end

  # Serves the API paths the script reads.
  def client(responses)
    Class.new do
      define_method(:get) { |path| responses.fetch(path.sub(/\?.*/, "")) { raise CheckCiEvidence::ApiError, "404 #{path}" } }
      define_method(:evidence_summaries) { |_run| {} }
    end.new
  end

  def tag_responses(commit: "a" * 40, object: "b" * 40, type: "tag", verified: true)
    { "git/ref/tags/#{tag}" => { "object" => { "type" => type, "sha" => object } },
      "git/tags/#{object}" => { "verification" => { "verified" => verified, "reason" => "unsigned" }, "object" => { "type" => "commit", "sha" => commit } } }
  end

  describe "verify" do
    let(:run) do
      { "path" => ".github/workflows/release.yml", "event" => "push", "head_branch" => tag, "head_sha" => "a" * 40, "run_number" => 3,
        "status" => "completed", "conclusion" => "success", "html_url" => "https://github.com/run/3", "repository" => { "full_name" => repo } }
    end
    let(:ci_run) { run.merge("path" => ".github/workflows/ci.yml", "head_branch" => "mastodon-4.7.7", "head_repository" => { "full_name" => repo }, "html_url" => "https://github.com/run/2") }
    let(:responses) do
      tag_responses.merge("actions/workflows/release.yml/runs" => { "workflow_runs" => [ run ] }, "releases/tags/#{tag}" => { "draft" => false },
                          "actions/runs" => { "workflow_runs" => [ ci_run ] })
    end
    let(:path) { File.join(@dir, "evidence/release.json") }

    def verify(responses) = described_class.run([ "verify", "--repo", repo, "--tag", tag, "--out", path ], env: {}, out: out, client: client(responses))

    it "records the tag, its commit and the runs that prove the release" do
      allow(CheckCiEvidence).to receive(:run).and_return(0)

      expect(verify(responses)).to eq(0)
      expect(JSON.parse(File.read(path))).to eq("tag" => tag, "tag_object" => "b" * 40, "commit" => "a" * 40, "repo" => repo,
                                                "release_run" => "https://github.com/run/3", "ci_run" => "https://github.com/run/2")
    end

    it "stops when CI evidence for the commit is not valid" do
      allow(CheckCiEvidence).to receive(:run).and_return(1)

      expect(verify(responses)).to eq(1)
      expect(File).not_to exist(path)
    end

    it "stops on a failed, unfinished or missing release run, and on a run for another commit" do
      { { "conclusion" => "failure" } => "concluded", { "status" => "in_progress" } => "still in_progress",
        { "head_sha" => "c" * 40 } => "no run for", { "event" => "workflow_dispatch" } => "no run for" }.each do |change, message|
        out.truncate(0)
        expect(verify(responses.merge("actions/workflows/release.yml/runs" => { "workflow_runs" => [ run.merge(change) ] }))).to eq(1)
        expect(out.string).to include(message)
      end
    end

    it "uses the newest attempt, not an older green one" do
      runs = [ run, run.merge("run_number" => 4, "conclusion" => "failure") ]

      expect(verify(responses.merge("actions/workflows/release.yml/runs" => { "workflow_runs" => runs }))).to eq(1)
    end

    it "stops on a lightweight or unverified tag, and without a GitHub Release" do
      expect(verify(responses.merge(tag_responses(type: "commit")))).to eq(1)
      expect(verify(responses.merge(tag_responses(verified: false)))).to eq(1)
      expect(verify(responses.except("releases/tags/#{tag}"))).to eq(2)
    end
  end

  describe "handoff" do
    let(:manifest) { NewsmastMastodon::InstallManifest }
    let(:gem_root) { File.join(@dir, "gem") }
    let(:host) { File.join(@dir, "host") }
    let(:reference) { File.join(@dir, "reference") }
    let(:object) { git(gem_root, "rev-parse", "refs/tags/#{tag}") }
    let(:commit) { git(gem_root, "rev-parse", "#{tag}^{commit}") }
    let(:upstream) { git(host, "rev-parse", "v4.7.7^{commit}") }
    let(:handoff_dir) { File.join(@dir, "handoff") }
    let(:annotation) { "# == Schema Information\n#\n#  id :bigint\n#\n\n" }

    before do
      [ gem_root, host ].each { |root| FileUtils.mkdir_p(root) && git(root, "init", "-q") }
      manifest.entries(%w[accounts_index.rb]).each { |entry| write(gem_root, entry.source, "class NewsmastMastodon::AccountsIndex < Chewy::Index\nend\n") }
      commit_all(gem_root, "gem")
      git(gem_root, "tag", "-a", tag, "-m", "release")

      write(host, "Gemfile", %(source "https://rubygems.org"\n))
      write(host, "Gemfile.lock", "GEM\n")
      write(host, "db/schema.rb", "upstream\n")
      write(host, "config/database.yml", "default\n")
      write(host, "app/models/account.rb", "#{annotation}class Account\nend\n")
      commit_all(host, "upstream")
      git(host, "tag", "v4.7.7")
      FileUtils.cp_r(host, reference)
      [ host, reference ].each { |root| generate(root) }
      write(@dir, "release.json", JSON.dump("tag" => tag, "tag_object" => object, "commit" => commit, "repo" => repo,
                                            "release_run" => "https://github.com/run/3", "ci_run" => "https://github.com/run/2"))
      specs
    end

    def commit_all(root, message) = git(root, "add", "-A") && git(root, "commit", "-q", "-m", message)

    def generate(root)
      manifest.entries(%w[accounts_index.rb]).each do |entry|
        write(root, entry.target, manifest.installed_content(entry, File.read(File.join(gem_root, entry.source))))
      end
      write(root, manifest::MARKER, manifest.marker_content(root))
      write(root, "Gemfile", %(source "https://rubygems.org"\n\n#{NewsmastMastodon::InstallInstructions.gemfile_pin('4.7.7.1')}\n))
      write(root, "Gemfile.lock", "GIT\n  remote: #{NewsmastMastodon::InstallInstructions::REPOSITORY}\n  revision: #{object}\n  tag: #{tag}\n" \
                                  "  specs:\n    newsmast_mastodon (4.7.7.1)\n\nGEM\n")
      write(root, "db/schema.rb", "upstream and gem\n")
    end

    def specs(**changes)
      summary = { "suite" => "host", "verdict" => "passed", "identity" => { "gem_version" => "4.7.7.1", "mastodon_version" => "4.7.7" } }
      write(@dir, "summary.json", JSON.dump(summary.merge(changes.transform_keys(&:to_s))))
    end

    def handoff(*extra, responses: tag_responses(commit: commit, object: object))
      described_class.run([ "handoff", "--tag", tag, "--release", File.join(@dir, "release.json"), "--host", host, "--reference", reference,
                            "--specs", File.join(@dir, "summary.json"), "--gem-root", gem_root, "--out", handoff_dir, *extra ],
                          env: {}, out: out, client: client(responses))
    end

    # The host's snapshot branch, made from the upstream commit.
    def branch
      checkout = File.join(@dir, "branch")
      git(host, "worktree", "add", "-q", "--detach", checkout, upstream)
      yield checkout
      commit_all(checkout, "branch")
      git(checkout, "rev-parse", "HEAD")
    end

    def apply(base)
      target = File.join(@dir, "applied")
      git(host, "worktree", "add", "-q", "--detach", target, base)
      git(target, "apply", "--index", File.join(handoff_dir, "host.patch"))
      target
    end

    def written = JSON.parse(File.read(File.join(handoff_dir, "handoff.json")))

    it "writes one patch against the upstream tag that gives exactly the generated host" do
      expect(handoff).to eq(0), out.string

      applied = apply(upstream)
      expect(git(applied, "write-tree")).to eq(written["tree"])
      written["files"].each { |path| expect(File.read(File.join(applied, path))).to eq(File.read(File.join(host, path))) }
      expect(File.read(File.join(handoff_dir, "pr.md"))).to include("https://github.com/run/3", "https://github.com/run/2", "releases/tag/v4.7.7")
      expect(File.read(File.join(handoff_dir, "APPLY.md"))).to include(Digest::SHA256.file(File.join(handoff_dir, "host.patch")).hexdigest, "the new, clean snapshot branch")
    end

    it "leaves the candidate's index and files alone" do
      before = git(host, "status", "--porcelain")

      expect(handoff).to eq(0)
      expect(git(host, "status", "--porcelain")).to eq(before)
    end

    it "keeps unrelated changes on the host branch and reports them" do
      base = branch do |checkout|
        write(checkout, "config/database.yml", "edited\n")
        write(checkout, "db/schema.rb", "upstream and an older gem\n")
        write(checkout, "app/models/account.rb", "# == Schema Information\n#\n#  id :bigint\n#  old :string\n#\n\nclass Account\nend\n")
      end

      expect(handoff("--base", base)).to eq(0), out.string
      applied = apply(base)
      expect(File.read(File.join(applied, "config/database.yml"))).to eq("edited\n")
      expect(File.read(File.join(applied, "db/schema.rb"))).to eq("upstream and gem\n")
      # An annotation that this release no longer generates goes away.
      expect(File.read(File.join(applied, "app/models/account.rb"))).to eq("#{annotation}class Account\nend\n")
      expect(written["kept"]).to eq([ "config/database.yml" ])
      expect(File.read(File.join(handoff_dir, "pr.md"))).to include("## Other changes on the branch", "- `config/database.yml`")
      expect(out.string).to include("::warning::config/database.yml")
    end

    it "keeps a hand edit of model code" do
      base = branch { |checkout| write(checkout, "app/models/account.rb", "#{annotation}class Account\n  EDITED = true\nend\n") }

      expect(handoff("--base", base)).to eq(0)
      expect(written["kept"]).to eq([ "app/models/account.rb" ])
    end

    it "writes nothing when the branch already has the release" do
      expect(handoff).to eq(0)
      base = written["tree"].then { |tree| git(host, "commit-tree", "-p", upstream, "-m", "done", tree) }
      FileUtils.rm_rf(handoff_dir)

      expect(handoff("--base", base)).to eq(0)
      expect(out.string).to include("nothing to hand off")
      expect(File).not_to exist(handoff_dir)
    end

    it "refuses a tag that moved after it was verified" do
      expect(handoff(responses: tag_responses(commit: "c" * 40, object: object))).to eq(1)
      expect(out.string).to include("changed since it was verified: commit")
      expect(File).not_to exist(handoff_dir)
    end

    it "refuses an unexpected file, a local gem and generations that differ" do
      write(host, "config/extra.yml", "x")
      expect(handoff).to eq(1)
      expect(out.string).to include("config/extra.yml")
      File.delete(File.join(host, "config/extra.yml"))

      write(host, "Gemfile", %(source "https://rubygems.org"\n\ngem "newsmast_mastodon", path: "../gem"\n))
      expect(handoff).to eq(1)
      generate(host)

      write(reference, "db/schema.rb", "something else\n")
      expect(handoff).to eq(1)
      expect(out.string).to include("db/schema.rb: differs from the clean reference generation")
      expect(File).not_to exist(handoff_dir)
    end

    it "refuses missing or failed host specs, and specs of another version" do
      specs(verdict: "failed")
      expect(handoff).to eq(1)
      specs(identity: { "gem_version" => "4.7.7.0", "mastodon_version" => "4.7.7" })
      expect(handoff).to eq(1)
      File.delete(File.join(@dir, "summary.json"))
      expect(handoff).to eq(1)
    end

    it "refuses a host branch that isn't based on the upstream tag" do
      other = git(host, "commit-tree", "-m", "other", git(host, "rev-parse", "HEAD^{tree}"))

      expect(handoff("--base", other)).to eq(1)
      expect(out.string).to include("isn't based on the upstream commit")
    end
  end

  it "names the command that failed while generating the host, with its output" do
    bin = File.join(@dir, "bin")
    write(@dir, "host/Gemfile", %(source "https://rubygems.org"\n))
    write(bin, "bundle", "#!/bin/sh\necho 'no 100% match'\necho 'second line'\nexit 7\n")
    File.chmod(0o755, File.join(bin, "bundle"))
    script = File.expand_path("../../../script/release/generate_host.sh", __dir__)

    text, status = Open3.capture2e({ "PATH" => "#{bin}:#{ENV.fetch('PATH')}" }, script, File.join(@dir, "host"), tag)

    expect(status.exitstatus).to eq(7), text
    expect(text).to include("::error::bundle install --jobs 4 failed with exit status 7:%0Ano 100%25 match%0Asecond line\n")
  end

  it "rejects a wrong call" do
    [ [], [ "merge" ], %w[verify --tag v4.7.7 --out x], %w[handoff --tag v4.7.7.1] ].each do |argv|
      expect(described_class.run(argv.dup, env: {}, out: out, client: nil)).to eq(2)
    end
  end

  it "runs in a workflow that can't write anywhere, and hands off only when started by hand" do
    workflow = YAML.safe_load_file(File.expand_path("../../../.github/workflows/prepare-host-pin.yml", __dir__), aliases: true)
    grants = [ workflow["permissions"], *workflow["jobs"].values.map { |job| job["permissions"] } ].compact

    handoff = workflow["jobs"]["prepare"]["steps"].select { |step| step["name"].match?(/\A(Verify the release|.*the handoff)\z/) }

    expect(workflow[true].keys).to eq(%w[workflow_dispatch pull_request])
    expect(handoff.map { |step| step["if"] }).to eq([ "${{ github.event_name == 'workflow_dispatch' }}" ] * 3)
    expect(grants.flat_map(&:values).uniq).to eq([ "read" ])
    expect(workflow.to_s).not_to include("secrets.")
  end
end
