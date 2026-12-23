# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "../../../script/ci/revisions"

RSpec.describe Revisions do
  around { |example| Dir.mktmpdir { |dir| @dir = dir; example.run } }

  def commit_in(dir)
    options = %w[-c user.name=t -c user.email=t@example.test -c commit.gpgsign=false]
    [ %w[init -q], [ *options, "commit", "-q", "--allow-empty", "-m", "x" ] ].each { |command| system("git", "-C", dir, *command, exception: true) }
    `git -C #{dir} rev-parse HEAD`.strip
  end

  it "names the commit of each checkout, and nothing for a directory that is none" do
    commit = commit_in(@dir)
    expect(described_class.commits(gem: @dir, host: File.join(@dir, "missing"))).to eq("gem_commit" => commit, "mastodon_commit" => nil)
    expect(described_class.commits(gem: @dir, host: nil)).to eq("gem_commit" => commit, "mastodon_commit" => nil)
  end

  it "doesn't take the commit of a repository around the directory" do
    commit_in(@dir)
    Dir.mkdir(File.join(@dir, "host"))
    expect(described_class.commits(gem: File.join(@dir, "host"), host: nil)["gem_commit"]).to be_nil
  end

  it "prints them for a job that runs no specs" do
    commit = commit_in(@dir)
    output, status = Open3.capture2(RbConfig.ruby, File.expand_path("../../../script/ci/revisions.rb", __dir__), @dir, @dir)
    expect(status).to be_success
    expect(JSON.parse(output)).to eq("gem_commit" => commit, "mastodon_commit" => commit)
  end
end
