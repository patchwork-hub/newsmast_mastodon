# frozen_string_literal: true

require "json"
require "stringio"
require "tmpdir"
require "yaml"
require_relative "../../../script/ci/evidence_provenance"

RSpec.describe EvidenceProvenance do
  let(:root) { File.expand_path("../../..", __dir__) }
  let(:env) do
    { "GITHUB_REPOSITORY" => "owner/gem", "GITHUB_WORKFLOW_REF" => "owner/gem/.github/workflows/ci.yml@refs/heads/mastodon-4.7.7",
      "GITHUB_EVENT_NAME" => "push", "GITHUB_REF" => "refs/heads/mastodon-4.7.7", "GITHUB_SHA" => "a" * 40, "GITHUB_RUN_ID" => "10",
      "GITHUB_RUN_ATTEMPT" => "2", "GITHUB_JOB" => "search" }
  end

  around { |example| Dir.mktmpdir { |dir| @dir = dir; example.run } }

  def run(*args, env: self.env)
    out = StringIO.new
    [ described_class.run(args, env: env, out: out), out.string ]
  end

  it "records which run, attempt, job and commits an artifact comes from" do
    expect(run("--dir", @dir, "--artifact", "verification-search-opensearch", "--gem", root)).to match([ 0, /verification-search-opensearch/ ])

    expect(JSON.parse(File.read(File.join(@dir, "provenance.json")))).to eq(
      "format" => 1, "artifact" => "verification-search-opensearch", "repository" => "owner/gem", "workflow" => ".github/workflows/ci.yml",
      "event" => "push", "ref" => "refs/heads/mastodon-4.7.7", "commit" => "a" * 40, "run_id" => 10, "run_attempt" => 2, "job" => "search",
      "gem_commit" => Revisions.commit(root), "gem_version" => File.read(File.join(root, "lib/newsmast_mastodon/version.rb"))[/"(.+)"/, 1], "mastodon_commit" => nil, "ruby_version" => RUBY_VERSION
    )
  end

  # Without results there is nothing to vouch for, and the artifact stays missing.
  it "adds nothing when the job left no results" do
    expect(run("--dir", "#{@dir}/none", "--artifact", "x", "--gem", root)).to match([ 0, /no results/ ])
    expect(File.exist?("#{@dir}/none")).to be(false)
  end

  it "fails outside of GitHub Actions and for a wrong call" do
    expect(run("--dir", @dir, "--artifact", "x", "--gem", root, env: env.except("GITHUB_RUN_ATTEMPT"))).to match([ 2, /GITHUB_RUN_ATTEMPT/ ])
    expect(run("--dir", @dir).first).to eq(2)
  end

  # Every job that a release needs evidence from has to add it, under the name
  # that it uploads.
  it "is written by every job that uploads evidence, before the upload" do
    jobs = %w[ci upgrade-verification staging-smoke].flat_map { |name| YAML.safe_load_file(File.join(root, ".github/workflows/#{name}.yml"), aliases: true)["jobs"].values }
    uploads = jobs.flat_map do |job|
      steps = Array(job["steps"])
      steps.each_with_index.filter_map do |step, index|
        artifact = step.dig("with", "name").to_s
        next unless step["uses"].to_s.start_with?("actions/upload-artifact@") && artifact.match?(/\A(spec-evidence|verification|staging-smoke)-/)

        [ artifact, step["if"], steps[index - 1] ]
      end
    end

    expect(uploads.size).to eq(10)
    uploads.each do |artifact, condition, before|
      expect(before["run"]).to match(%r{\Aruby (gem/)?script/ci/evidence_provenance\.rb }), artifact
      expect(before["if"]).to eq(condition), artifact
      expect(before["env"]["ARTIFACT"]).to eq(artifact)
    end
  end
end
