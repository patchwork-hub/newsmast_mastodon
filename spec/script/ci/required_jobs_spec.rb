# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require "yaml"
require_relative "../../../script/ci/required_jobs"

RSpec.describe RequiredJobs do
  def needs(**results)
    RequiredJobs::SKIPPABLE.keys.to_h { |job| [ job, { "result" => "success", "outputs" => {} } ] }
                           .merge(results.transform_keys(&:to_s).transform_values { |r| { "result" => r } })
  end

  it "passes a pull request where every job succeeded" do
    expect(described_class.check(needs: needs, event_name: "pull_request")).to be_ok
  end

  it "allows release-flow to be skipped on a release-branch push" do
    result = described_class.check(needs: needs("release-flow": "skipped"), event_name: "push")
    expect(result).to be_ok
    expect(result.notices).to include(/release-flow.*skipped, as expected for push/)
  end

  it "requires release-flow on a pull request" do
    result = described_class.check(needs: needs("release-flow": "skipped"), event_name: "pull_request")
    expect(result.errors).to eq([ "`release-flow` was skipped, but it must run on pull_request events." ])
  end

  it "allows changelog-policy and release-flow to be skipped on manual dispatch" do
    result = described_class.check(needs: needs("changelog-policy": "skipped", "release-flow": "skipped"), event_name: "workflow_dispatch")
    expect(result).to be_ok
  end

  it "requires changelog-policy on a push" do
    result = described_class.check(needs: needs("changelog-policy": "skipped", "release-flow": "skipped"), event_name: "push")
    expect(result.errors).to eq([ "`changelog-policy` was skipped, but it must run on push events." ])
  end

  it "never allows the host suite to be skipped" do
    %w[pull_request push workflow_dispatch].each do |event|
      result = described_class.check(needs: needs("host-integration": "skipped"), event_name: event)
      expect(result.errors).to include("`host-integration` was skipped, but it must run on #{event} events.")
    end
  end

  it "lets the upgrade verification be skipped only when the scope job says it doesn't apply" do
    skipped = ->(scope) { needs("upgrade-verification": "skipped").merge("verification-scope" => scope) }
    check = ->(scope) { described_class.check(needs: skipped.call(scope), event_name: "pull_request") }

    result = check.call({ "result" => "success", "outputs" => { "applies" => "false" } })
    expect(result).to be_ok
    expect(result.notices).to include(/`upgrade-verification` was skipped: `verification-scope` found/)

    [ { "result" => "success", "outputs" => { "applies" => "true" } }, { "result" => "success", "outputs" => {} }, { "result" => "success" } ].each do |scope|
      expect(check.call(scope).errors).to eq([ "`upgrade-verification` was skipped, but it must run on pull_request events." ])
    end
    expect(check.call({ "result" => "failure", "outputs" => { "applies" => "false" } })).not_to be_ok
  end

  it "treats the staging rehearsal the same way" do
    skipped = needs("staging-smoke": "skipped")
    out_of_scope = { "verification-scope" => { "result" => "success", "outputs" => { "applies" => "false" } } }
    expect(described_class.check(needs: skipped.merge(out_of_scope), event_name: "pull_request")).to be_ok
    expect(described_class.check(needs: skipped, event_name: "pull_request").errors)
      .to eq([ "`staging-smoke` was skipped, but it must run on pull_request events." ])
    expect(described_class.check(needs: needs("staging-smoke": "failure").merge(out_of_scope), event_name: "pull_request")).not_to be_ok
  end

  it "needs the feature coverage, except where the suites it checks don't run" do
    skipped = needs("upgrade-verification": "skipped", "staging-smoke": "skipped", "feature-coverage": "skipped")
    documentation = { "verification-scope" => { "result" => "success", "outputs" => { "applies" => "false" } } }
    expect(described_class.check(needs: skipped.merge(documentation), event_name: "pull_request")).to be_ok
    %w[pull_request push workflow_dispatch].each do |event|
      expect(described_class.check(needs: needs("feature-coverage": "skipped"), event_name: event).errors).to eq([ "`feature-coverage` was skipped, but it must run on #{event} events." ])
      expect(described_class.check(needs: needs("feature-coverage": "failure"), event_name: event)).not_to be_ok
    end
  end

  it "reads the answer about the reused frontend build from its own output" do
    skipped = needs("frontend-reuse": "skipped")
    scope = ->(outputs) { skipped.merge("verification-scope" => { "result" => "success", "outputs" => outputs }) }
    check = ->(outputs) { described_class.check(needs: scope.call(outputs), event_name: "pull_request") }

    expect(check.call({ "applies" => "true", "frontend_reuse" => "false" })).to be_ok
    expect(check.call({ "applies" => "false", "frontend_reuse" => "true" }).errors).to eq([ "`frontend-reuse` was skipped, but it must run on pull_request events." ])
    expect(described_class.check(needs: skipped, event_name: "push")).to be_ok
  end

  it "does not excuse a failed verification that was out of scope" do
    current = needs("upgrade-verification": "failure").merge("verification-scope" => { "result" => "success", "outputs" => { "applies" => "false" } })
    expect(described_class.check(needs: current, event_name: "pull_request")).not_to be_ok
  end

  it "names the failed preflight, not the long jobs that it kept from starting" do
    blocked = { "host-integration": "skipped", "upgrade-verification": "skipped", "staging-smoke": "skipped", "frontend-reuse": "skipped", "feature-coverage": "skipped" }
    %w[failure cancelled].each do |scope|
      result = described_class.check(needs: needs("changelog-policy": "failure", "verification-scope": scope, **blocked), event_name: "pull_request")
      expect(result.errors).to contain_exactly("`changelog-policy` finished with \"failure\".", "`verification-scope` finished with #{scope.inspect}.")
      expect(result.notices.size).to eq(5)
      expect(result.notices).to all(match(/didn't start, because `verification-scope` finished with/))
    end
  end

  it "doesn't accept a skipped long job because of another job's failure" do
    result = described_class.check(needs: needs(lint: "failure", "host-integration": "skipped"), event_name: "pull_request")
    expect(result.errors).to include("`host-integration` was skipped, but it must run on pull_request events.")
  end

  it "rejects failed and cancelled jobs" do
    result = described_class.check(needs: needs(test: "failure", lint: "cancelled"), event_name: "push")
    expect(result.errors).to contain_exactly("`test` finished with \"failure\".", "`lint` finished with \"cancelled\".")
  end

  it "rejects a missing or unknown job" do
    current = needs.except("override-drift").merge("new-job" => { "result" => "success" })
    result = described_class.check(needs: current, event_name: "push")
    expect(result.errors).to contain_exactly(/`override-drift` is not in ci-ok's needs/, /`new-job` is in ci-ok's needs but not in/)
  end

  it "rejects a missing needs context" do
    expect(described_class.check(needs: nil, event_name: "push").errors).to include(/needs context is missing/)
  end

  it "covers exactly the jobs ci-ok needs in the CI workflow" do
    workflow = YAML.safe_load_file(File.expand_path("../../../.github/workflows/ci.yml", __dir__), aliases: true)
    expect(workflow.dig("jobs", "ci-ok", "needs")).to match_array(RequiredJobs::SKIPPABLE.keys)
  end

  it "runs from the ci-ok job" do
    script = File.expand_path("../../../script/ci/check_required_jobs.rb", __dir__)
    env = { "NEEDS_JSON" => JSON.generate(needs("host-integration": "skipped")), "EVENT_NAME" => "push" }
    output, status = Open3.capture2e(env, RbConfig.ruby, script)
    expect(status.exitstatus).to eq(1)
    expect(output).to include("::error::`host-integration` was skipped, but it must run on push events.")

    output, status = Open3.capture2e(env.merge("NEEDS_JSON" => JSON.generate(needs)), RbConfig.ruby, script)
    expect(status).to be_success, output
  end
end
