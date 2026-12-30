# frozen_string_literal: true

# The `ci-ok` rule: every job it needs must succeed. A job may be skipped only
# for the events listed here, where its `if:` in .github/workflows/ci.yml
# deliberately leaves it out. Everything else (skipped, failed, cancelled, or
# a job missing from the list) blocks.
#
# Pure logic: script/ci/check_required_jobs.rb reads the `needs` context.
module RequiredJobs
  # job => events on which the job is skipped by design.
  SKIPPABLE = {
    "changelog-policy" => %w[workflow_dispatch],
    "release-flow" => %w[push workflow_dispatch],
    "lint" => [],
    "api-contract" => [],
    "test" => [],
    "test-postgres-subset" => [],
    "compatibility" => [],
    "override-drift" => [],
    "host-integration" => [],
    "verification-scope" => [],
    "upgrade-verification" => [],
    "staging-smoke" => [],
    "feature-coverage" => [],
    "frontend-reuse" => %w[push]
  }.freeze

  # job => the job that decides whether it runs, and the output with the answer.
  # The skip counts only when that job succeeded and answered "false".
  SCOPED = {
    "upgrade-verification" => %w[verification-scope applies],
    "staging-smoke" => %w[verification-scope applies],
    "feature-coverage" => %w[verification-scope applies],
    "frontend-reuse" => %w[verification-scope frontend_reuse]
  }.freeze

  # The long jobs => the job that checks a pull request before they start. When
  # it fails they are skipped, and its failure is the one to report.
  GATED = %w[host-integration upgrade-verification staging-smoke feature-coverage frontend-reuse].to_h { |job| [ job, "verification-scope" ] }.freeze

  Result = Struct.new(:errors, :notices) do
    def ok? = errors.empty?
  end

  module_function

  # needs: the parsed `toJson(needs)` context, { job => { "result" => ... } }.
  def check(needs:, event_name:, rules: SKIPPABLE)
    errors = []
    notices = []

    unless needs.is_a?(Hash)
      return Result.new([ "The needs context is missing or is not a JSON object." ], notices)
    end

    (rules.keys - needs.keys).each do |job|
      errors << "Required job `#{job}` is not in ci-ok's needs. Add it back, or update script/ci/required_jobs.rb."
    end
    (needs.keys - rules.keys).each do |job|
      errors << "Job `#{job}` is in ci-ok's needs but not in script/ci/required_jobs.rb. Add it with the events it may skip."
    end

    needs.slice(*rules.keys).each do |job, value|
      result = value.is_a?(Hash) ? value["result"] : nil
      if result == "success"
        next
      elsif result == "skipped" && rules.fetch(job).include?(event_name)
        notices << "`#{job}` was skipped, as expected for #{event_name} events."
      elsif result == "skipped" && out_of_scope?(needs, job)
        notices << "`#{job}` was skipped: `#{SCOPED.fetch(job).first}` found that this change doesn't need it."
      elsif result == "skipped" && (gate = failed_gate(needs, job))
        # Not a pass: the gate itself is reported as an error.
        notices << "`#{job}` didn't start, because `#{GATED.fetch(job)}` finished with #{gate.inspect}."
      elsif result == "skipped"
        errors << "`#{job}` was skipped, but it must run on #{event_name} events."
      else
        errors << "`#{job}` finished with #{result.inspect}."
      end
    end

    Result.new(errors, notices)
  end

  # The result of the job's gate, if it is one that this check rejects.
  def failed_gate(needs, job)
    gate = needs[GATED[job]]
    result = gate["result"] if gate.is_a?(Hash)
    result if %w[failure cancelled].include?(result)
  end

  def out_of_scope?(needs, job)
    gate, output = SCOPED[job]
    scope = needs[gate]
    scope.is_a?(Hash) && scope["result"] == "success" && scope["outputs"].is_a?(Hash) && scope["outputs"][output] == "false"
  end
end
