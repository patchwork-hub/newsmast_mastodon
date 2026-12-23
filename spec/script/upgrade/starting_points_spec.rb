# frozen_string_literal: true

require "stringio"
require "tmpdir"
require "yaml"
require_relative "../../../script/upgrade/starting_points"

RSpec.describe StartingPoints do
  let(:candidate) { "c" * 40 }
  let(:deployment) do
    { "name" => "production", "gem_tag" => "v4.7.7.0", "gem_commit" => commit("v4.7.7.0"), "mastodon_version" => "4.7.7",
      "confirmed_by" => "@operator", "confirmed_on" => Date.new(2026, 12, 20) }
  end
  let(:today) { Date.new(2026, 12, 23) }

  def commit(tag) = tag.unpack1("H*").ljust(40, "0")

  def releases = %w[v4.5.11.0 v4.6.10.0 v4.7.6.0 v4.7.7.0 v4.7.8.0].map { |tag| release(tag) }

  def release(tag) = { "tag" => tag, "gem_version" => tag.delete_prefix("v"), "mastodon_version" => tag[1..].split(".").first(3).join("."), "revision" => "object of #{tag}", "commit" => commit(tag), "ancestor" => true }

  def select(target: "4.7.7", all: releases, **options)
    described_class.select(releases: all, upstream: %w[v4.7.6.0 v4.6.10.0], deployments: [], target: target, candidate: candidate, today: today, **options)
  end

  def roles(...) = select(...).points.to_h { |point| [ point["tag"], point["roles"] ] }

  it "adds the newest release for the same Mastodon to the upstream upgrades" do
    expect(roles).to eq("v4.7.6.0" => [ "previous_release" ], "v4.6.10.0" => [ "maintenance_line" ], "v4.7.7.0" => [ "same_mastodon" ])
    expect(select.points.last).to include("mastodon_version" => "4.7.7", "commit" => commit("v4.7.7.0"), "revision" => "object of v4.7.7.0")
  end

  it "says that nothing is known about a deployment while none is confirmed" do
    expect(select.notices).to contain_exactly(/No deployed release is confirmed in config\/deployed_releases.yml/)
    expect(select(deployments: [ deployment ]).notices).to be_empty
  end

  it "adds a deployed release, and lists one starting revision once" do
    expect(roles(deployments: [ deployment ])["v4.7.7.0"]).to eq(%w[same_mastodon deployed:production])

    older = deployment.merge("name" => "other", "gem_tag" => "v4.5.11.0", "gem_commit" => commit("v4.5.11.0"), "mastodon_version" => "4.5.11")
    expect(roles(deployments: [ deployment, older ])).to include("v4.5.11.0" => %w[deployed:other], "v4.7.7.0" => %w[same_mastodon deployed:production])
  end

  it "keeps two releases that share a version but not a commit" do
    all = releases + [ release("v4.7.7.1") ]
    expect(roles(all: all, deployments: [ deployment ])).to include("v4.7.7.1" => %w[same_mastodon], "v4.7.7.0" => %w[deployed:production])
  end

  it "never starts from the candidate itself" do
    all = releases + [ release("v4.7.7.1").merge("commit" => candidate) ]
    expect(roles(all: all).keys).to include("v4.7.7.0")
    expect(roles(all: all).keys).not_to include("v4.7.7.1")

    released = deployment.merge("gem_tag" => "v4.7.7.1", "gem_commit" => candidate)
    found = select(all: all, deployments: [ released ])
    expect(found.points.flat_map { |point| point["roles"] }).not_to include("deployed:production")
    expect(found.notices).to contain_exactly(/production already has this commit/)
  end

  it "leaves out a deployment that is already on a newer Mastodon, and says so" do
    newer = deployment.merge("gem_tag" => "v4.7.8.0", "gem_commit" => commit("v4.7.8.0"), "mastodon_version" => "4.7.8")
    found = select(deployments: [ newer ])
    expect(found.points.map { |point| point["tag"] }).not_to include("v4.7.8.0")
    expect(found.notices).to contain_exactly(/production runs Mastodon 4.7.8, which is newer than 4.7.7/)
  end

  # CI runs again on an older commit when its evidence has expired.
  it "never starts from a release for the same Mastodon that the candidate doesn't contain" do
    all = releases + [ release("v4.7.7.1").merge("ancestor" => false) ]
    expect(roles(all: all)).to include("v4.7.7.0" => %w[same_mastodon])

    newer = deployment.merge("gem_tag" => "v4.7.7.1", "gem_commit" => commit("v4.7.7.1"))
    found = select(all: all, deployments: [ newer ])
    expect(found.points.map { |point| point["tag"] }).not_to include("v4.7.7.1")
    expect(found.notices).to contain_exactly(/production runs v4.7.7.1, which this commit doesn't contain/)
    expect { select(all: all, only: "v4.7.7.1") }.to raise_error(described_class::Error, /this commit doesn't contain v4.7.7.1/)
  end

  # The operator can be ahead of the runner's clock, which is in UTC.
  it "accepts a confirmation dated tomorrow" do
    expect { select(deployments: [ deployment.merge("confirmed_on" => today + 1) ]) }.not_to raise_error
  end

  it "has no same-Mastodon start before the first release for that version" do
    expect(roles(target: "4.7.9").values).to eq([ %w[previous_release], %w[maintenance_line] ])
    expect(select(target: "4.7.9").notices).to include(/There is no earlier release for Mastodon 4.7.9/)
  end

  it "takes one named release, for the same Mastodon too" do
    expect(roles(only: "v4.7.7.0")).to eq("v4.7.7.0" => %w[requested same_mastodon])
    expect { select(only: "v4.7.8.0") }.to raise_error(described_class::Error, /v4.7.8.0 is not a release/)
    expect { select(only: "main") }.to raise_error(described_class::Error, /main is not a release/)
    expect { select(only: "v4.7.7.0", all: releases.map { |entry| entry.merge("commit" => candidate) }) }.to raise_error(described_class::Error, /v4.7.7.0 is this commit/)
  end

  {
    "a tag that doesn't exist" => [ { "gem_tag" => "v4.7.7.9" }, /production: v4.7.7.9 is not a release tag/ ],
    "another commit than the tag's" => [ { "gem_commit" => "d" * 40 }, /production: v4.7.7.0 is commit [0-9a-f]{40}, not d{40}/ ],
    "a short commit" => [ { "gem_commit" => "abc" }, /production: gem_commit must be a full commit ID/ ],
    "another Mastodon than the release's" => [ { "mastodon_version" => "4.7.6" }, /production: v4.7.7.0 is for Mastodon 4.7.7, not 4.7.6/ ],
    "nobody who confirmed it" => [ { "confirmed_by" => " " }, /production: confirmed_by is missing/ ],
    "no date" => [ { "confirmed_on" => "soon" }, /production: confirmed_on must be a date/ ],
    "a date in the future" => [ { "confirmed_on" => Date.new(2026, 12, 25) }, /production: confirmed_on must be a date/ ],
    "a date far in the future" => [ { "confirmed_on" => Date.new(2027, 12, 1) }, /production: confirmed_on must be a date/ ],
    "a name that can't be a job's" => [ { "name" => "a b" }, /name must be lowercase letters/ ],
    "an unknown key" => [ { "host" => "x" }, /production: unknown key host/ ]
  }.each do |name, (change, message)|
    it "rejects a deployment with #{name}" do
      expect { select(deployments: [ deployment.merge(change) ]) }.to raise_error(described_class::Error, message)
    end
  end

  it "rejects a deployment that is listed twice, and one that is no mapping" do
    expect { select(deployments: [ deployment, deployment ]) }.to raise_error(described_class::Error, /production is listed twice/)
    expect { select(deployments: [ "x" ]) }.to raise_error(described_class::Error, /not a mapping/)
  end

  describe "with a repository" do
    around { |example| Dir.mktmpdir { |dir| @root = dir; example.run } }

    let(:out) { StringIO.new }
    let(:err) { StringIO.new }

    def git(*args) = PreviousRelease.git(@root, "-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false", "-c", "tag.gpgsign=false", *args).strip

    def tagged(tag)
      git("commit", "-q", "--allow-empty", "-m", tag)
      git("tag", "-a", tag, "-m", "Release")
    end

    def run(*extra) = described_class.run([ "--target", "4.7.7", "--candidate", git("rev-parse", "HEAD"), *extra ], root: @root, out: out, err: err)

    before do
      git("init", "-q")
      FileUtils.mkdir_p(File.join(@root, "config"))
      File.write(File.join(@root, "config/upstream_releases.yml"), "maintenance_lines: ['4.6']\n")
      File.write(File.join(@root, "config/deployed_releases.yml"), "deployments: []\n")
      %w[v4.6.10.0 v4.7.6.0 v4.7.7.0].each { |tag| tagged(tag) }
      git("commit", "-q", "--allow-empty", "-m", "candidate")
    end

    it "prints each release with its tag object and its commit" do
      expect(run).to eq(0), err.string
      points = JSON.parse(out.string)
      expect(points.map { |point| point["tag"] }).to eq(%w[v4.7.6.0 v4.6.10.0 v4.7.7.0])
      expect(points.last).to include("commit" => git("rev-parse", "v4.7.7.0^{commit}"), "revision" => git("rev-parse", "v4.7.7.0"))
      expect(err.string).to include("::notice::No deployed release is confirmed")
    end

    it "leaves out a release that the candidate doesn't contain" do
      tagged("v4.7.7.1")

      expect(run("--candidate", git("rev-parse", "HEAD~1"))).to eq(0), err.string
      points = JSON.parse(out.string)
      expect(points.map { |point| point["tag"] }).to eq(%w[v4.7.6.0 v4.6.10.0 v4.7.7.0])
      expect(points).to all(satisfy { |point| !point.key?("ancestor") })
    end

    it "fails for a deployment whose commit isn't the tag's, and without the list" do
      wrong = deployment.merge("gem_commit" => git("rev-parse", "HEAD"))
      File.write(File.join(@root, "config/deployed_releases.yml"), YAML.dump("deployments" => [ wrong ]))
      expect(run).to eq(2)
      expect(err.string).to include("::error::production: v4.7.7.0 is commit")
      expect(out.string).to be_empty

      File.write(File.join(@root, "config/deployed_releases.yml"), "deployments:\n")
      expect(run).to eq(2)
      FileUtils.rm(File.join(@root, "config/deployed_releases.yml"))
      expect(run).to eq(2)
    end

    it "fails for a wrong call" do
      expect(described_class.run(%w[--target 4.7.7], root: @root, out: out, err: err)).to eq(2)
      expect(described_class.run(%w[--target 4.7.7 --candidate HEAD], root: @root, out: out, err: err)).to eq(2)
    end
  end

  # This suite runs for every pull request, without the tags. Whether the tag has
  # that commit is checked by the upgrade verification.
  it "accepts every entry of this repository's list, apart from what only its tags can show" do
    entries = described_class.deployments(File.read(File.expand_path("../../../#{described_class::DEPLOYMENTS}", __dir__)))
    claimed = entries.grep(Hash).filter_map do |entry|
      version = entry["gem_tag"].to_s[PreviousRelease::TAG, 1]
      { "tag" => entry["gem_tag"], "commit" => entry["gem_commit"], "mastodon_version" => version } if version
    end

    expect { described_class.check(entries, claimed, Date.today) }.not_to raise_error
  end
end
