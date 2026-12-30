# frozen_string_literal: true

require "fileutils"
require "open3"
require "stringio"
require "tmpdir"
require_relative "../../../script/ci/frontend_reuse"

# That the checks notice a bad reuse. Whether the reuse is good, only real
# Mastodon checkouts can tell: .github/workflows/frontend-reuse.yml.
RSpec.describe FrontendReuse do
  around do |example|
    Dir.mktmpdir do |dir|
      @dir = File.realpath(dir)
      %w[built reused].each do |host|
        [ *described_class::MANIFESTS, "public/packs/main.js", described_class::ERROR_PAGE ].each { |path| write(host, path, path) }
      end
      example.run
    end
  end

  def host(name) = File.join(@dir, name)

  def write(name, path, text)
    FileUtils.mkdir_p(File.dirname(File.join(host(name), path)))
    File.write(File.join(host(name), path), text)
  end

  def run(*argv)
    out = StringIO.new
    [ described_class.run(argv, out: out), out.string ]
  end

  describe "compare" do
    def compare = run("compare", host("built"), host("reused"))

    it "passes for the same files" do
      expect(compare).to eq([ 0, "compare: passed\n" ])
    end

    {
      "a changed file" => [ ->(spec) { spec.write("reused", "public/packs/main.js", "other") }, "public/packs differs in 1 files: main.js" ],
      "an extra file" => [ ->(spec) { spec.write("reused", "public/packs/new.js", "new") }, "public/packs differs in 1 files: new.js" ],
      "other assets of Rails" => [ ->(spec) { spec.write("reused", "public/assets/admin.css", "new") }, "public/assets differs in 1 files: admin.css" ],
      "a missing manifest" => [ ->(spec) { FileUtils.rm(File.join(spec.host("reused"), "public/packs/.vite/manifest.json")) }, "reused has no public/packs/.vite/manifest.json" ],
      "an empty error page" => [ ->(spec) { %w[built reused].each { |name| spec.write(name, "public/assets/500.html", "") } }, "reused has no public/assets/500.html" ],
      "installed packages" => [ ->(spec) { spec.write("reused", "node_modules/a/index.js", "") }, "reused has node_modules" ]
    }.each do |name, (change, message)|
      it "fails for #{name}" do
        change.call(self)
        code, output = compare
        expect(code).to eq(1)
        expect(output).to include("::error::").and include(message)
      end
    end
  end

  describe "incomplete" do
    # Stands in for the action's step, which needs Mastodon.
    def answer(output, success)
      allow(described_class).to receive(:reuse) do |folder|
        missing = described_class::MANIFESTS.reject { |path| File.exist?(File.join(folder, path)) }
        [ format(output, missing.join), instance_double(Process::Status, success?: success) ]
      end
    end

    it "passes when each missing manifest is refused by name, and puts it back" do
      answer("::error::The reused frontend build has no %s", false)
      expect(run("incomplete", host("reused")).first).to eq(0)
      expect(described_class::MANIFESTS.map { |path| File.read(File.join(host("reused"), path)) }).to eq(described_class::MANIFESTS)
    end

    it "fails when the build is reused, or when something else went wrong" do
      answer("built %s", true)
      expect(run("incomplete", host("reused"))).to match([ 1, include("A build without public/packs/.vite/manifest.json was reused") ])
      answer("Database not found", false)
      expect(run("incomplete", host("reused"))).to match([ 1, include("failed for another reason: Database not found") ])
    end
  end

  describe "inputs" do
    before do
      write("reused", "yarn.lock", "1")
      expect(system("git", "-C", host("reused"), "init", "-q")).to be(true)
      git = [ "git", "-C", host("reused"), "-c", "user.name=spec", "-c", "user.email=spec@example.test", "-c", "commit.gpgsign=false" ]
      FileUtils.mkdir_p(described_class::INPUTS.map { |path| File.dirname(File.join(host("reused"), path)) })
      expect(system(*git, "add", "--all") && system(*git, "commit", "-q", "-m", "Mastodon")).to be(true)
    end

    it "passes with the action's own key, and leaves the files as they were" do
      expect(run("inputs", host("reused"))).to eq([ 0, "inputs: passed\n" ])
      expect(Open3.capture2("git", "-C", host("reused"), "status", "--short").first).to be_empty
    end

    it "names an input that the key misses" do
      allow(described_class).to receive(:key) { File.read(File.join(host("reused"), "yarn.lock")) }
      code, output = run("inputs", host("reused"))
      expect(code).to eq(1)
      expect(output).to include("A change to config/themes.yml doesn't change the key")
      expect(output).not_to include("yarn.lock")
    end
  end

  it "rejects an invalid invocation" do
    [ [], %w[compare one], %w[other host] ].each { |argv| expect(run(*argv).first).to eq(2) }
  end
end
