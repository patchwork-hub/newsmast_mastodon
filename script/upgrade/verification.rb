# frozen_string_literal: true

# Shared by the frontend and search checks of the upgrade verification
# workflow: findings, and what the recorded steps (script/ci/record_step.rb)
# mean.
#
# A check that found something wrong failed. A check that could not run, for
# example because the search server or the package registry wasn't available,
# is blocked. Neither counts as a pass.
module Verification
  Finding = Struct.new(:status, :message)

  Result = Struct.new(:findings, :notices, :summary) do
    def verdict
      return "failed" if findings.any? { |finding| finding.status == "failed" }

      findings.any? ? "blocked" : "passed"
    end
  end

  module_function

  def failed(message) = Finding.new("failed", message)
  def blocked(message) = Finding.new("blocked", message)

  # expected: { name => :check or :infrastructure }, in running order.
  # records: { name => parsed .step.json or nil }.
  def steps(expected, records)
    expected.filter_map do |name, kind|
      code = records[name].is_a?(Hash) ? records[name]["exit_code"] : nil
      if !code.is_a?(Integer) then blocked("#{name} did not run")
      elsif code.zero? then nil
      elsif kind == :infrastructure then blocked("#{name} is not available (exit status #{code}); see #{name}.log")
      else failed("#{name} failed with exit status #{code}; see #{name}.log")
      end
    end
  end
end
