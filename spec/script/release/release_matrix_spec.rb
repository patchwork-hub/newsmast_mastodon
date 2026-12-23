# frozen_string_literal: true

require "fileutils"
require "tmpdir"
require "yaml"
require_relative "../../../script/release/release_matrix"

RSpec.describe ReleaseMatrix do
  let(:repository) { File.expand_path("../../..", __dir__) }
  let(:policy) { YAML.safe_load_file(File.join(repository, described_class::POLICY)) }

  def workflow(name) = YAML.safe_load_file(File.join(repository, ".github/workflows/#{name}.yml"), aliases: true)

  # A change of a workflow that runs less than the policy must fail here, and a
  # change of both is a change of the reviewed policy.
  it "has exactly the matrices of the workflows" do
    jobs = workflow("ci")["jobs"].merge(
      workflow("upgrade-verification")["jobs"].transform_keys { |name| "upgrade-verification / #{name}" },
      workflow("staging-smoke")["jobs"].transform_keys { |name| "staging-smoke / #{name}" }
    )
    found = jobs.select { |_name, job| job.dig("strategy", "matrix") }.transform_values do |job|
      matrix = job["strategy"]["matrix"]
      next described_class::STARTING_POINTS if matrix.values.first.to_s.include?("needs.versions.outputs.from")

      entries = matrix["include"] || matrix.values.first
      entries.map { |entry| entry.is_a?(Hash) ? entry["part"] || entry["name"] : entry.to_s }
    end

    expect(policy["matrices"]).to eq(found)
  end

  it "has exactly the jobs of the Security workflow" do
    expect(policy["security_jobs"]).to match_array(workflow("security")["jobs"].keys)
  end

  describe ".resolve" do
    around { |example| Dir.mktmpdir { |dir| @root = dir; example.run } }

    def git(*args, env: {}) = PreviousRelease.git(@root, "-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false", "-c", "tag.gpgsign=false", *args).strip

    def commit(message)
      git("add", "-A")
      git("commit", "-q", "--allow-empty", "-m", message)
      git("rev-parse", "HEAD")
    end

    def tag(name)
      commit(name)
      git("tag", "-a", name, "-m", "Release")
    end

    def write(path, data)
      FileUtils.mkdir_p(File.dirname(File.join(@root, path)))
      File.write(File.join(@root, path), YAML.dump(data))
    end

    def resolve(sha: git("rev-parse", "HEAD"), before: Time.now + 60) = described_class.resolve(@root, sha: sha, target: "4.7.7", before: before)

    before do
      git("init", "-q")
      write("config/upstream_releases.yml", "maintenance_lines" => [ "4.6" ])
      write("config/deployed_releases.yml", "deployments" => [])
      write(described_class::POLICY, policy)
      %w[v4.6.10.0 v4.7.6.0 v4.7.7.0].each { |name| tag(name) }
      @candidate = commit("candidate")
    end

    it "takes the databases from the releases that the upgrade starts from" do
      plan = resolve
      expect(plan.matrices["upgrade-verification / database-upgrade"]).to eq(%w[v4.7.6.0 v4.6.10.0 v4.7.7.0])
      expect(plan.matrices["test"]).to eq(policy["matrices"]["test"])
      expect(plan.starting_points["v4.7.7.0"]).to include("commit" => git("rev-parse", "v4.7.7.0^{commit}"), "roles" => %w[same_mastodon])
      expect(plan.security_jobs).to eq(policy["security_jobs"])
    end

    it "reads the policy of the released commit, not of the checkout" do
      write(described_class::POLICY, policy.merge("matrices" => { "test" => [ "9.9" ] }))
      commit("later")
      expect(resolve(sha: @candidate).matrices["test"]).to eq(policy["matrices"]["test"])
    end

    it "leaves out a release that was tagged after CI picked its starting points" do
      git("tag", "-d", "v4.7.6.0")
      ENV["GIT_COMMITTER_DATE"] = "2040-01-01T00:00:00Z"
      git("tag", "-a", "v4.7.6.0", "-m", "Release", "HEAD~2")
      ENV.delete("GIT_COMMITTER_DATE")
      expect(resolve.starting_points.keys).to eq(%w[v4.6.10.0 v4.7.7.0])
      expect(resolve(before: Time.utc(2041)).starting_points.keys).to include("v4.7.6.0")
    ensure
      ENV.delete("GIT_COMMITTER_DATE")
    end

    it "fails for a commit it doesn't have, or one without a usable policy" do
      expect { resolve(sha: "d" * 40) }.to raise_error(described_class::Error, /d{40} is not in this checkout/)

      [ nil, {}, policy.merge("matrices" => { "test" => [] }), policy.merge("matrices" => policy["matrices"].merge("test" => %w[3.4 3.4])),
        policy.merge("matrices" => policy["matrices"].merge("test" => "all")), policy.merge("security_jobs" => []) ].each do |bad|
        write(described_class::POLICY, bad)
        expect { resolve(sha: commit("bad")) }.to raise_error(described_class::Error, /#{described_class::POLICY}/)
      end
      FileUtils.rm(File.join(@root, described_class::POLICY))
      expect { resolve(sha: commit("none")) }.to raise_error(described_class::Error, /#{described_class::POLICY}/)
    end
  end
end
