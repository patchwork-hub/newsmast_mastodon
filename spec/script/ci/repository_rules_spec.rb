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

  def ruleset(name) = JSON.parse(File.read(File.join(__dir__, "../../../.github/rulesets/#{name}.json")))

  def rule(rules, type) = rules["rules"].find { |entry| entry["type"] == type }

  def required_checks(name) = rule(ruleset(name), "required_status_checks").dig("parameters", "required_status_checks")

  # GitHub's IDs of the apps that report the checks.
  def actions = 15_368

  def code_scanning = 57_789

  def own_checks
    (required_checks("release-branches") + required_checks("release-branches-security")).select { |check| check["integration_id"] == actions }
  end

  it "require ci-ok and the security checks" do
    expect(required_checks("release-branches").map { |check| check["context"] }).to eq([ "ci-ok" ])
    expect(required_checks("release-branches-security").map { |check| check["context"] }).to contain_exactly("CodeQL", "dependency-review", "lint-workflows")
  end

  it "require jobs that exist once and report on every pull request" do
    own_checks.each do |check|
      found = workflows.select { |_file, workflow| workflow["jobs"].any? { |id, job| (job["name"] || id) == check["context"] } }
      expect(found.size).to eq(1), "#{check['context']} is a job of #{found.keys.inspect}"

      workflow = found.values.first
      job = workflow["jobs"].fetch(check["context"])
      expect(workflow[true]).to have_key("pull_request")
      expect(workflow[true]["pull_request"]).to be_nil # no path or branch filter
      expect(job).not_to have_key("strategy")
      expect([ job, *job["steps"] ].select { |entry| entry.key?("continue-on-error") }).to be_empty
    end
  end

  # GitHub counts a skipped job as a pass. Without always(), a failed job that
  # ci-ok needs would skip it.
  it "never let a required job be skipped on a pull request" do
    conditions = own_checks.to_h do |check|
      [ check["context"], workflows.values.filter_map { |workflow| workflow["jobs"][check["context"]] }.first["if"] ]
    end

    expect(conditions["ci-ok"]).to eq("always()")
    expect(conditions["dependency-review"]).to start_with("${{ github.event_name == 'pull_request' || ")
    expect(conditions["lint-workflows"]).to be_nil
  end

  # The `codeql` job passes when the analysis ran, whatever it found. GitHub
  # reports new alerts in a check of its own, CodeQL.
  it "require what CodeQL found, not only that it ran" do
    expect(required_checks("release-branches-security")).to include("context" => "CodeQL", "integration_id" => code_scanning)

    security = workflows.fetch("security.yml")
    expect(security.dig("jobs", "codeql", "steps").map { |step| step["uses"].to_s }).to include(a_string_starting_with("github/codeql-action/analyze@"))
    expect(security.dig("jobs", "codeql")).not_to have_key("if")
  end

  # A new release branch starts from a commit of the previous one, and CodeQL's
  # check reports only on pull requests. ci-ok has to pass there too.
  it "allow a new release branch without the security checks, but not without ci-ok" do
    on_create = %w[release-branches release-branches-security].map do |name|
      rule(ruleset(name), "required_status_checks")["parameters"]["do_not_enforce_on_create"]
    end
    expect(on_create).to eq([ nil, true ])
  end

  it "accept a required check only from the app that runs it, not a status that somebody posted" do
    expect((required_checks("release-branches") + required_checks("release-branches-security")).map { |check| check["integration_id"] })
      .to all(eq(actions).or(eq(code_scanning)))
  end

  it "keep every job that ci-ok needs from passing with a failed step" do
    ci = workflows.fetch("ci.yml")["jobs"]
    jobs = ci.values + %w[upgrade-verification.yml staging-smoke.yml frontend-reuse.yml].flat_map { |file| workflows.fetch(file)["jobs"].values }

    expect(jobs.flat_map { |job| [ job, *job["steps"] ] }.select { |entry| entry.key?("continue-on-error") }).to be_empty
  end

  # Without these, feature-coverage would pass without having looked.
  it "check the feature report of every suite, also when a job failed" do
    job = workflows.fetch("ci.yml").dig("jobs", "feature-coverage")
    steps = job["steps"].select { |step| step["run"] }
    check = steps.last
    suites = YAML.safe_load_file(File.join(root, "config/feature_suites.yml"))["suites"].values.flat_map { |suite| suite["environments"] }

    expect(check["run"]).to eq('ruby script/ci/check_feature_coverage.rb "$RUNNER_TEMP/features/feature-results.json"')
    expect(check).not_to have_key("if")
    expect(steps.map { |step| step["run"] }.join).to include("filter=all", "script/ci/feature_report.rb", '--jobs "$RUNNER_TEMP/jobs.json"', '--base "$BASE_SHA"')
    expect(job["needs"]).to include(*suites.map { |entry| entry["job"][/\A[\w-]+/] })
    patterns = job["steps"].filter_map { |step| step.dig("with", "pattern") }
    expect(suites.map { |entry| entry["artifact"] }.reject { |name| patterns.any? { |pattern| File.fnmatch?(pattern, name) } }).to be_empty
    # A failed preflight skips it with the other long jobs (RequiredJobs::GATED).
    expect(job["if"]).to include("!cancelled()", "needs.verification-scope.result == 'success'", "needs.verification-scope.outputs.applies == 'true'")
  end

  it "protect release branches without exceptions, and keep release tags where they are" do
    branches = ruleset("release-branches")
    tags = ruleset("release-tags")

    expect(rulesets.map { |rules| rules["enforcement"] }).to all(eq("active"))
    expect([ branches, ruleset("release-branches-security") ]).to all(include("bypass_actors" => [], "conditions" => hash_including(
      "ref_name" => { "include" => [ "refs/heads/mastodon-*" ], "exclude" => [] }
    )))
    expect(tags.dig("conditions", "ref_name", "include")).to eq([ "refs/tags/v*" ])
    expect(branches["rules"].map { |entry| entry["type"] })
      .to include("deletion", "non_fast_forward", "required_signatures", "pull_request", "required_status_checks")
    expect(rule(branches, "pull_request").dig("parameters", "required_review_thread_resolution")).to be(true)
    expect(tags["rules"].map { |entry| entry["type"] }).to include("update", "deletion")
    expect(workflows.fetch("ci.yml")[true]["push"]["branches"]).to include("mastodon-*")
    expect(workflows.fetch("release.yml")[true]).to eq("push" => { "tags" => [ "v*" ] })
  end

  # The people who can push to main are mostly admins, so an exception for them
  # would leave it open. The release job uses a pull request too.
  it "let main change only by a merged pull request that passed ci-ok, without exceptions" do
    main = ruleset("main")

    expect(main).to include("bypass_actors" => [], "conditions" => { "ref_name" => { "include" => [ "refs/heads/main" ], "exclude" => [] } })
    expect(main["rules"].map { |entry| entry["type"] }).to include("deletion", "non_fast_forward", "pull_request")
    expect(rule(main, "pull_request").dig("parameters", "allowed_merge_methods")).to eq([ "merge" ])
    expect(required_checks("main")).to eq([ { "context" => "ci-ok", "integration_id" => actions } ])
    expect(workflows.fetch("release.yml").dig("jobs", "sync-main", "steps").last["run"]).to include("ruby script/release/sync_main.rb ")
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
    expect(writes).to contain_exactly("release.yml: github-release: contents", "security.yml: codeql: security-events",
                                      "mastodon-release-monitor.yml: issues: issues")
  end

  it "never count a local run of bin/upgrade as CI evidence" do
    readers = Dir[File.join(root, "{.github/workflows/*.yml,script/ci/*,script/release/*}")].select { |path| File.file?(path) }

    expect(readers.select { |path| File.read(path).match?(%r{tmp/upgrade/|bin/upgrade\b|state\.json}) }).to be_empty
  end
end
