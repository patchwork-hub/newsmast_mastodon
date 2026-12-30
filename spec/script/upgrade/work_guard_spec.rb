# frozen_string_literal: true

require "fileutils"
require "open3"
require "json"
require "tmpdir"
require_relative "../../../script/upgrade/cli"

RSpec.describe NewsmastUpgrade::WorkGuard do
  let(:gem_root) { File.expand_path("../../..", __dir__) }

  def git(repo, *args)
    out, err, status = Open3.capture3("git", "-C", repo, "-c", "user.name=spec", "-c", "user.email=spec@example.test",
                                      "-c", "commit.gpgsign=false", "-c", "tag.gpgsign=false", *args)
    raise "git #{args.join(' ')} failed: #{err}" unless status.success?

    out
  end

  def guard(run_id = "run-1") = described_class.new(@work, run_id, "4.7.8", gem_root).problem

  around do |example|
    Dir.mktmpdir do |work|
      @work = work
      @pristine = File.join(work, "pristine")
      @host = File.join(work, "host")
      [ @pristine, @host ].each do |dir|
        FileUtils.mkdir_p(dir)
        git(dir, "init", "-q")
        File.write(File.join(dir, "Gemfile"), %(source "https://rubygems.org"\n))
        git(dir, "add", "-A")
        git(dir, "commit", "-qm", "Mastodon 4.7.8")
        git(dir, "tag", "v4.7.8")
      end
      git(@pristine, "remote", "add", "origin", NewsmastUpgrade::ShellRunner::UPSTREAM)
      described_class.record(work, "run-1", "4.7.8")
      example.run
    end
  end

  it "allows a fresh work directory, and this run's own clean trees" do
    Dir.mktmpdir { |empty| expect(described_class.new(empty, "run-1", "4.7.8", gem_root).problem).to be_nil }
    expect(guard).to be_nil
  end

  it "refuses trees another run, or nobody, created" do
    expect(guard("run-2")).to include("holds trees this run did not create")
    File.delete(File.join(@work, "owner.json"))
    expect(guard).to include("holds trees this run did not create")
  end

  it "refuses a pristine checkout with another origin or local changes" do
    git(@pristine, "remote", "set-url", "origin", "https://example.test/fork.git")
    expect(guard).to include("fetches from \"https://example.test/fork.git\"")
    git(@pristine, "remote", "set-url", "origin", NewsmastUpgrade::ShellRunner::UPSTREAM)
    File.write(File.join(@pristine, "Gemfile"), "edited\n")
    expect(guard).to include("has local changes")
  end

  it "records the commits the trees were made from, and refuses trees moved since" do
    owner = JSON.parse(File.read(File.join(@work, "owner.json")))
    expect(owner).to include("pristine_commit" => git(@pristine, "rev-parse", "HEAD").strip,
                             "host_commit" => git(@host, "rev-parse", "HEAD").strip)

    git(@host, "commit", "-q", "--allow-empty", "-m", "someone's work")
    expect(guard).to include("is at #{git(@host, 'rev-parse', 'HEAD').strip}, not the snapshot #{owner['host_commit']}")

    git(@host, "reset", "-q", "--hard", owner["host_commit"])
    git(@pristine, "commit", "-q", "--allow-empty", "-m", "moved")
    expect(guard).to include("not the v4.7.8 commit #{owner['pristine_commit']}")
  end

  it "resets a partly installed host, but keeps edits outside the generated files" do
    File.write(File.join(@host, "Gemfile"), %(source "https://rubygems.org"\ngem "newsmast_mastodon", path: "/gem"\n))
    expect(guard).to be_nil

    File.write(File.join(@host, "notes.md"), "my work\n")
    expect(guard).to include("has changes beyond what the installer generates", "notes.md: is not a generated artifact")
  end

  it "keeps Gemfile edits beyond the gem entry, and changes the checker could not check" do
    File.write(File.join(@host, "Gemfile"), %(source "https://rubygems.org"\ngem "newsmast_mastodon", path: "/gem"\ngem "pry"\n))
    expect(guard).to include("has changes beyond what the installer generates", "Gemfile: changes more than the newsmast_mastodon entry")

    File.write(File.join(@host, "Gemfile"), %(source "https://rubygems.org"\ngem "newsmast_mastodon", path: "/gem"\n))
    git(@host, "tag", "-d", "v4.7.8")
    expect(guard).to include("bin/check-host-diff could not check them (exit 2")
  end

  it "resets only output that says the install is missing or incomplete" do
    allowed = described_class::INCOMPLETE_INSTALL
    expect([ "app/models/x.rb: is not what newsmast_mastodon:install writes; run the installer",
             ".newsmast_mastodon_install: is missing: run bin/rails newsmast_mastodon:install",
             "Gemfile: does not add newsmast_mastodon" ]).to all(satisfy { |v| allowed.any? { |p| v.match?(p) } })
    expect([ "app/models/x.rb: differs from what newsmast_mastodon:install writes (a hand edit, or a stale override)",
             "Gemfile: changes more than the newsmast_mastodon entry",
             "notes.md: is not what newsmast_mastodon:install writes; run the installer; also mine" ])
      .to all(satisfy { |v| allowed.none? { |p| v.match?(p) } })
  end

  it "lets an interrupted fetch resume in a claimed directory, and still refuses unclaimed trees" do
    Dir.mktmpdir do |work|
      described_class.claim(work, "run-1", "4.7.8")
      pristine = File.join(work, "pristine")
      FileUtils.mkdir_p(pristine)
      git(pristine, "init", "-q")
      git(pristine, "remote", "add", "origin", NewsmastUpgrade::ShellRunner::UPSTREAM)
      File.write(File.join(pristine, "half-cloned"), "x\n")
      expect(described_class.new(work, "run-1", "4.7.8", gem_root).problem).to be_nil
      expect(described_class.new(work, "run-2", "4.7.8", gem_root).problem).to include("did not create")
      expect(JSON.parse(File.read(File.join(work, "owner.json")))).to include("run_id" => "run-1", "pristine_commit" => nil)
    end
    Dir.mktmpdir do |work|
      FileUtils.mkdir_p(File.join(work, "host"))
      expect(described_class.new(work, "run-1", "4.7.8", gem_root).problem).to include("did not create")
    end
  end

  it "keeps the recorded commits when a run claims its directory again" do
    before = JSON.parse(File.read(File.join(@work, "owner.json")))
    described_class.claim(@work, "run-1", "4.7.8")
    expect(JSON.parse(File.read(File.join(@work, "owner.json")))).to eq(before)
  end
end

RSpec.describe NewsmastUpgrade::ShellRunner do
  around do |example|
    Dir.mktmpdir do |root|
      @root = root
      @run = File.join(root, "run")
      @work = File.join(@run, "work")
      FileUtils.mkdir_p([ File.join(root, "script/upgrade"), File.join(root, "script/ci"), File.join(@work, "logs") ])
      example.run
    end
  end

  def script(path, body)
    File.write(File.join(@root, path), "#!/bin/sh\n#{body}\n")
    File.chmod(0o755, File.join(@root, path))
  end

  def summary(step, status, detail)
    "cat > \"$4/summary.json\" <<'JSON'\n#{JSON.generate('steps' => [ { 'step' => step, 'status' => status, 'detail' => detail } ])}\nJSON"
  end

  def call(step) = described_class.new(@root).call(step, { "run_dir" => @run, "target" => "4.7.8", "run_id" => "run-1" })

  it "fails a step whose invocation left no new summary, instead of reusing an old one" do
    File.write(File.join(@work, "summary.json"), JSON.generate("steps" => [ { "step" => "gem-specs", "status" => "PASS", "detail" => "old" } ]))
    script("script/upgrade/local_host_check.sh", "exit 1")
    expect(call("gem-specs")).to include("status" => "failed")
    expect(File).not_to exist(File.join(@work, "summary.json"))
  end

  it "accepts host specs only when check_spec_results.rb accepts the report and identity" do
    script("script/upgrade/local_host_check.sh", summary("host-specs", "WARN", "9 examples, 0 failures, 1 pending, 0 load errors"))
    allow_any_instance_of(NewsmastUpgrade::ServiceIdentity).to receive(:problem).and_return(nil)

    File.write(File.join(@root, "script/ci/check_spec_results.rb"),
               %(puts "::error::Unexpected pending example in the host suite: spec/x_spec.rb"\nexit 1\n))
    result = call("host-specs")
    expect(result).to include("status" => "failed")
    expect(result["detail"]).to include("not valid evidence: Unexpected pending example in the host suite")
    expect(File.read(File.join(@work, "logs/host-specs.check.log"))).to include("Unexpected pending")

    File.write(File.join(@root, "script/ci/check_spec_results.rb"),
               %(abort "bad args" unless ARGV.each_slice(2).to_h["--suite"] == "host" && ARGV.include?("--expect-mastodon-version")\nputs "ok"\n))
    expect(call("host-specs")).to include("status" => "passed", "detail" => "warning: 9 examples, 0 failures, 1 pending, 0 load errors")
  end

  it "claims the work directory before fetch, so an interrupted fetch can resume" do
    script("script/upgrade/local_host_check.sh", "mkdir -p \"$4/pristine\"; exit 1")
    expect(call("fetch")).to include("status" => "failed")
    expect(JSON.parse(File.read(File.join(@work, "owner.json")))).to include("run_id" => "run-1", "target" => "4.7.8")
  end
end
