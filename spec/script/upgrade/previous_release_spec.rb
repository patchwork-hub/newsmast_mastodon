# frozen_string_literal: true

require "stringio"
require "tmpdir"
require_relative "../../../script/upgrade/previous_release"

RSpec.describe PreviousRelease do
  let(:tags) { %w[v4.5.11 v4.6.3 v4.6.3.0 v4.6.10.0 v4.6.10.1 v4.7.6.0 v4.7.6.2 v4.7.6.10 v4.7.7.0 v4.7.8.0 nightly v4.7.6.0-rc1] }

  def selected(target, **options)
    described_class.select(tags: tags, target: target, maintenance_lines: %w[4.6 4.5], **options).map { |release| release["tag"] }
  end

  it "picks the newest release of the previous version and of the newest maintenance line" do
    expect(selected("4.7.7")).to eq(%w[v4.7.6.10 v4.6.10.1])
  end

  it "lists a release once when it is both" do
    expect(selected("4.7.0")).to eq(%w[v4.6.10.1])
  end

  it "never picks the target version itself, or a later one" do
    expect(selected("4.6.10")).to eq(%w[v4.6.3.0])
  end

  it "takes one named release" do
    expect(selected("4.7.8", only: "v4.6.3.0")).to eq(%w[v4.6.3.0])
  end

  it "reports the tag object of an annotated tag, as Bundler locks it" do
    Dir.mktmpdir do |root|
      git = ->(*args) { described_class.git(root, "-c", "user.name=t", "-c", "user.email=t@example.com", *args) }
      git.call("init", "-q")
      git.call("-c", "commit.gpgsign=false", "commit", "-q", "--allow-empty", "-m", "x")
      git.call("-c", "tag.gpgsign=false", "tag", "-a", "v4.7.6.0", "-m", "Release")
      FileUtils.mkdir_p(File.join(root, "config"))
      File.write(File.join(root, "config/upstream_releases.yml"), "maintenance_lines: []\n")
      out = StringIO.new

      expect(described_class.run(%w[--target 4.7.7], root: root, out: out)).to eq(0)
      revision = JSON.parse(out.string).first["revision"]
      expect(git.call("cat-file", "-t", revision).strip).to eq("tag")
      expect(revision).not_to eq(git.call("rev-parse", "HEAD").strip)
    end
  end

  it "fails instead of returning nothing to rehearse" do
    expect { selected("4.6.3") }.to raise_error(described_class::Error, /no release tag/)
    expect { selected("4.7.7", only: "v4.7.7.0") }.to raise_error(described_class::Error, /not a release tag/)
    expect { selected("4.7.7", only: "main") }.to raise_error(described_class::Error, /not a release tag/)
    expect { selected("") }.to raise_error(described_class::Error, /not a Mastodon version/)
  end
end
