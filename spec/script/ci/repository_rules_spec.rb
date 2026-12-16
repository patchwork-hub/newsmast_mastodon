# frozen_string_literal: true

require "json"
require "yaml"

# The rules on GitHub only know names. A renamed job, a path filter or another
# source for the same name would leave them open, or block every pull request.
RSpec.describe "The repository's rules and workflows" do
  root = File.expand_path("../../..", __dir__)

  let(:rulesets) { Dir[File.join(root, ".github/rulesets/*.json")].map { |path| JSON.parse(File.read(path)) } }
  let(:workflows) do
    Dir[File.join(root, ".github/workflows/*.yml")].to_h { |path| [ File.basename(path), YAML.safe_load_file(path, aliases: true) ] }
  end

  def ruleset(pattern) = rulesets.find { |rules| rules.dig("conditions", "ref_name", "include") == [ pattern ] }

  def rule(rules, type) = rules["rules"].find { |entry| entry["type"] == type }

  def required_checks = rule(ruleset("refs/heads/mastodon-*"), "required_status_checks").dig("parameters", "required_status_checks")

  it "require a job that exists once and reports on every pull request" do
    expect(required_checks.map { |check| check["context"] }).to eq([ "ci-ok" ])

    required_checks.each do |check|
      found = workflows.select { |_file, workflow| workflow["jobs"].any? { |id, job| (job["name"] || id) == check["context"] } }
      expect(found.size).to eq(1), "#{check['context']} is a job of #{found.keys.inspect}"

      workflow = found.values.first
      job = workflow["jobs"].fetch(check["context"])
      expect(workflow[true]).to have_key("pull_request")
      expect(workflow[true]["pull_request"]).to be_nil # no path or branch filter
      expect(job["if"]).to eq("always()") # a failed job it needs would skip it, and GitHub counts a skip as a pass
      expect(job).not_to have_key("strategy")
    end
  end

  it "accept a required check only from GitHub Actions, not a status that somebody posted" do
    expect(required_checks).to all(include("integration_id" => 15_368))
  end

  it "keep every job that ci-ok needs from passing with a failed step" do
    ci = workflows.fetch("ci.yml")["jobs"]
    jobs = ci.values + workflows.fetch("upgrade-verification.yml")["jobs"].values

    expect(jobs.flat_map { |job| [ job, *job["steps"] ] }.select { |entry| entry.key?("continue-on-error") }).to be_empty
  end

  it "protect release branches without exceptions, and keep release tags where they are" do
    branches = ruleset("refs/heads/mastodon-*")
    tags = ruleset("refs/tags/v*")

    expect(rulesets.map { |rules| rules["enforcement"] }).to all(eq("active"))
    expect(branches["bypass_actors"]).to be_empty
    expect(branches["rules"].map { |entry| entry["type"] })
      .to include("deletion", "non_fast_forward", "required_signatures", "pull_request", "required_status_checks")
    expect(rule(branches, "pull_request").dig("parameters", "required_review_thread_resolution")).to be(true)
    expect(tags["rules"].map { |entry| entry["type"] }).to include("update", "deletion")
    expect(workflows.fetch("ci.yml")[true]["push"]["branches"]).to include("mastodon-*")
    expect(workflows.fetch("release.yml")[true]).to eq("push" => { "tags" => [ "v*" ] })
  end

  it "publish a release only after the tag and its CI evidence are verified" do
    jobs = workflows.fetch("release.yml")["jobs"]

    expect(jobs.dig("github-release", "needs")).to contain_exactly("verify", "ci-evidence")
    expect(jobs.dig("sync-main", "needs")).to eq("github-release")
    expect(jobs.values.select { |job| job.key?("if") }).to be_empty # `if: always()` would run after a failure
    expect(jobs.values_at("verify", "ci-evidence").flat_map { |job| [ job, *job["steps"] ] }
               .select { |entry| entry.key?("continue-on-error") || entry.key?("if") }).to be_empty
  end

  # A workflow that should write (an issue, a draft pull request) is added here
  # on purpose, after it was approved.
  it "give write access only to the jobs that need it" do
    writes = workflows.flat_map do |file, workflow|
      [ [ "every job", workflow["permissions"] ], *workflow["jobs"].map { |id, job| [ id, job["permissions"] ] } ].flat_map do |id, grants|
        raise "#{file}, #{id}: list the permissions" if grants.is_a?(String)

        (grants || {}).select { |_scope, access| access == "write" }.keys.map { |scope| "#{file}: #{id}: #{scope}" }
      end
    end

    expect(workflows.reject { |_file, workflow| workflow.key?("permissions") }).to be_empty # or GitHub's default applies
    expect(writes).to contain_exactly("release.yml: github-release: contents", "security.yml: codeql: security-events")
  end

  it "never count a local run of bin/upgrade as CI evidence" do
    readers = Dir[File.join(root, "{.github/workflows/*.yml,script/ci/*,script/release/*}")].select { |path| File.file?(path) }

    expect(readers.select { |path| File.read(path).match?(%r{tmp/upgrade/|bin/upgrade\b|state\.json}) }).to be_empty
  end
end
