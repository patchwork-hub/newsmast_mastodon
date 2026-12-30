# frozen_string_literal: true

require "open3"
require "tmpdir"

# The first step that writes: run for real, against a small upstream.
RSpec.describe "script/upgrade/local_host_check.sh, the fetch step" do
  let(:script) { File.read(File.expand_path("../../../script/upgrade/local_host_check.sh", __dir__)) }

  around do |example|
    Dir.mktmpdir do |dir|
      @dir = dir
      @upstream = File.join(dir, "upstream")
      Dir.mkdir(@upstream)
      git(@upstream, "init", "-q", "-b", "main")
      File.write(File.join(@upstream, "model.rb"), "original\n")
      git(@upstream, "add", "-A")
      git(@upstream, "commit", "-qm", "release")
      git(@upstream, "tag", "v4.7.8")
      example.run
    end
  end

  def environment
    { "GIT_CONFIG_GLOBAL" => "/dev/null", "GIT_CONFIG_SYSTEM" => "/dev/null", "GIT_AUTHOR_NAME" => "spec", "GIT_AUTHOR_EMAIL" => "spec@example.test",
      "GIT_COMMITTER_NAME" => "spec", "GIT_COMMITTER_EMAIL" => "spec@example.test" }
  end

  def git(repo, *args)
    out, status = Open3.capture2e(environment, "git", "-C", repo, *args)
    raise out unless status.success?

    out
  end

  def fetch(tag: "v4.7.8")
    values = { "PRISTINE" => work("pristine"), "HOST" => work("host"), "UPSTREAM_REPO" => @upstream, "TO" => "4.7.8", "TO_TAG" => tag,
               "HOST_REPO" => "", "HOST_REF" => tag, "FRESH" => "0" }
    out, status = Open3.capture2e(environment.merge(values), "/bin/bash", "-uo", "pipefail", "-c", "#{script[/^step_fetch\(\) \{.*?^\}/m]}\nstep_fetch")
    [ status.success?, out ]
  end

  def work(tree) = File.join(@dir, tree)

  def trees = %w[pristine host].map { |tree| [ git(work(tree), "rev-parse", "HEAD"), git(work(tree), "status", "--porcelain") ] }

  it "gives the same clean trees when it runs again, and leaves upstream alone" do
    refs = git(@upstream, "for-each-ref")
    expect(fetch.first).to be(true)
    first = trees
    File.write(File.join(work("host"), "model.rb"), "changed by the installer\n")
    File.write(File.join(work("host"), "generated.rb"), "new\n")

    expect(fetch.first).to be(true)
    expect(trees).to eq(first).and all(eq([ git(@upstream, "rev-parse", "v4.7.8"), "" ]))
    expect(File.read(File.join(work("host"), "model.rb"))).to eq("original\n")
    expect(git(@upstream, "for-each-ref")).to eq(refs)
  end

  it "fails on a tag that upstream doesn't have, and creates no host" do
    passed, output = fetch(tag: "v4.7.9")
    expect(passed).to be(false)
    expect(output).to include("v4.7.9 is not a tag of #{@upstream}")
    expect(File.exist?(work("host"))).to be(false)
  end
end
