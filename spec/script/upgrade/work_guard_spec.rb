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
end
