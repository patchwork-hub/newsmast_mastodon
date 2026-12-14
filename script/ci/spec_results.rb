# frozen_string_literal: true

require "date"

# Decides whether one RSpec run counts as evidence: the RSpec JSON report
# (`--format json`), the suite identity that spec/rails_helper.rb writes when
# NEWSMAST_SPEC_IDENTITY_PATH is set, and RSpec's exit code, checked against
# config/upgrade_policy.yml.
#
# Pure logic: script/ci/check_spec_results.rb reads the files and reports.
module SpecResults
  SUITES = %w[standalone host].freeze
  STATUSES = %w[passed failed pending].freeze
  EXCEPTION_FIELDS = %w[file description reason owner expires].freeze
  MAX_LISTED = 20

  # The policy file itself is wrong. Raised by .load_policy; never a pass.
  class PolicyError < StandardError; end

  Result = Struct.new(:errors, :notices, :summary) do
    def ok? = errors.empty?
  end

  module_function

  # suite: "standalone" or "host". results: the parsed RSpec JSON report, or
  # nil when it is missing or unreadable. identity: the parsed suite identity,
  # or nil. exit_code: RSpec's exit status as an Integer, or nil when unknown.
  # policy: the suite's entry from .load_policy. expect: optional
  # :mastodon_version and :gem_version the identity must report.
  def check(suite:, results:, identity:, exit_code:, policy:, today: Date.today, expect: {})
    raise ArgumentError, "unknown suite #{suite.inspect} (expected #{SUITES.join(' or ')})" unless SUITES.include?(suite)

    errors = []
    notices = []
    summary = { "suite" => suite, "exit_code" => exit_code }

    check_exit_code(exit_code, errors)
    check_identity(suite, identity, expect, errors)
    summary["identity"] = identity

    examples = check_report(results, errors)
    if examples
      counts = STATUSES.to_h { |status| [ status, examples.count { |e| e["status"] == status } ] }
      summary["seed"] = results["seed"]
      summary["counts"] = counts.merge("examples" => examples.size)
      check_counts(results.fetch("summary"), examples, counts, errors)
      check_failures(examples, errors)
      pending = check_pending(suite, examples, policy, today, errors, notices)
      summary["pending"] = pending
      check_required(examples, policy, errors)
    end

    summary["verdict"] = errors.empty? ? "passed" : "failed"
    Result.new(errors, notices, summary)
  end

  # Loads and validates config/upgrade_policy.yml. Returns { suite => entry }.
  def load_policy(data)
    raise PolicyError, "the policy must be a mapping" unless data.is_a?(Hash)
    raise PolicyError, "unsupported policy version #{data['version'].inspect}" unless data["version"] == 1

    suites = data["suites"]
    raise PolicyError, "the policy has no suites" unless suites.is_a?(Hash)

    unknown = suites.keys - SUITES
    raise PolicyError, "unknown suites in the policy: #{unknown.join(', ')}" unless unknown.empty?

    SUITES.to_h { |suite| [ suite, normalize_suite_policy(suite, suites[suite] || {}) ] }
  end

  def normalize_suite_policy(suite, entry)
    raise PolicyError, "#{suite}: must be a mapping" unless entry.is_a?(Hash)

    allowed = Array(entry["allowed_pending_messages"])
    # A reason that is fine without a host (no PostgreSQL, no Mastodon
    # classes) must never excuse a skipped example in the host suite.
    if suite == "host" && !allowed.empty?
      raise PolicyError, "host: allowed_pending_messages is only for the standalone suite; " \
                         "list each host example under pending_exceptions"
    end
    allowed.each do |item|
      unless item.is_a?(Hash) && present?(item["message"]) && present?(item["reason"])
        raise PolicyError, "#{suite}: each allowed_pending_messages entry needs a message and a reason"
      end
    end

    required = Array(entry["required"]).map do |item|
      raise PolicyError, "#{suite}: each required entry needs a file" unless item.is_a?(Hash) && present?(item["file"])

      { "file" => normalize_path(item["file"]), "description" => item["description"], "reason" => item["reason"] }
    end

    exceptions = Array(entry["pending_exceptions"]).map { |item| normalize_exception(suite, item) }
    keys = exceptions.map { |e| [ e["file"], e["description"] ] }
    duplicate = keys.find { |key| keys.count(key) > 1 }
    raise PolicyError, "#{suite}: duplicate pending exception for #{duplicate.join(' ')}" if duplicate

    exceptions.each do |exception|
      next unless required.any? { |req| required_match?(req, exception["file"], exception["description"]) }

      raise PolicyError, "#{suite}: #{exception['file']} \"#{exception['description']}\" is a required " \
                         "regression and cannot have a pending exception"
    end

    { "allowed_pending_messages" => allowed, "pending_exceptions" => exceptions, "required" => required }
  end

  def normalize_exception(suite, item)
    raise PolicyError, "#{suite}: each pending exception must be a mapping" unless item.is_a?(Hash)

    missing = EXCEPTION_FIELDS.reject { |field| present?(item[field]) }
    unless missing.empty?
      raise PolicyError, "#{suite}: pending exception #{item['description'].inspect} is missing #{missing.join(', ')}"
    end

    expires = item["expires"]
    expires = Date.iso8601(expires) if expires.is_a?(String)
    raise PolicyError, "#{suite}: expires must be a date (YYYY-MM-DD)" unless expires.is_a?(Date)

    item.merge("file" => normalize_path(item["file"]), "expires" => expires)
  rescue Date::Error
    raise PolicyError, "#{suite}: expires #{item['expires'].inspect} is not a date (YYYY-MM-DD)"
  end

  def check_exit_code(exit_code, errors)
    if exit_code.nil?
      errors << "RSpec's exit code was not recorded, so the run can't be trusted."
    elsif exit_code != 0
      errors << "RSpec exited with status #{exit_code}."
    end
  end

  def check_identity(suite, identity, expect, errors)
    unless identity.is_a?(Hash)
      errors << "The suite identity is missing: spec/rails_helper.rb did not finish booting, or " \
                "NEWSMAST_SPEC_IDENTITY_PATH was not set."
      return
    end

    errors << "Expected the #{suite} suite, but the run was #{identity['mode'].inspect}." if identity["mode"] != suite
    errors << "The engine (NewsmastMastodon::Engine) was not loaded." unless identity["engine_loaded"] == true

    if suite == "host"
      errors << "The Mastodon host environment did not load." unless identity["host_environment_loaded"] == true
      unless identity["strict_host_boot"] == true
        errors << "The host suite must run with NEWSMAST_STRICT_HOST_BOOT=1, so a failed boot can't " \
                  "fall back to the dummy app."
      end
    end

    { mastodon_version: "Mastodon", gem_version: "gem" }.each do |key, label|
      wanted = expect[key]
      next if wanted.nil? || wanted.to_s.empty?

      actual = identity[key.to_s].to_s.sub(/\+.*\z/, "")
      errors << "Expected #{label} #{wanted}, but the suite reported #{identity[key.to_s].inspect}." if actual != wanted.to_s
    end
  end

  # Returns the examples, or nil when the report can't be used at all.
  def check_report(results, errors)
    unless results.is_a?(Hash)
      errors << "The RSpec JSON report is missing or is not valid JSON."
      return
    end

    examples = results["examples"]
    summary = results["summary"]
    unless examples.is_a?(Array) && summary.is_a?(Hash)
      errors << "The RSpec JSON report has no examples list or summary."
      return
    end

    malformed = examples.reject do |e|
      e.is_a?(Hash) && STATUSES.include?(e["status"]) && present?(e["file_path"]) && e["full_description"].is_a?(String)
    end
    unless malformed.empty?
      errors << "The RSpec JSON report has #{malformed.size} malformed example(s)."
      return
    end

    examples
  end

  def check_counts(summary, examples, counts, errors)
    expected = {
      "example_count" => examples.size,
      "failure_count" => counts["failed"],
      "pending_count" => counts["pending"]
    }
    expected.each do |key, actual|
      next if summary[key] == actual

      errors << "The report's #{key} (#{summary[key].inspect}) doesn't match its examples (#{actual})."
    end

    outside = summary["errors_outside_of_examples_count"]
    if !outside.is_a?(Integer)
      errors << "The report has no errors_outside_of_examples_count."
    elsif outside.positive?
      errors << "#{outside} error(s) occurred outside of examples (for example a spec file failed to load)."
    end

    errors << "No examples ran." if examples.empty?
    errors << "No example passed: every example was pending or failed." if !examples.empty? && counts["passed"].zero?
  end

  def check_failures(examples, errors)
    failed = examples.select { |e| e["status"] == "failed" }
    failed.first(MAX_LISTED).each { |e| errors << "Failed: #{label(e)}" }
    errors << "...and #{failed.size - MAX_LISTED} more failures." if failed.size > MAX_LISTED
  end

  # Every pending example needs a policy entry. Returns what each was matched
  # to, for the evidence summary.
  def check_pending(suite, examples, policy, today, errors, notices)
    used = []
    unexpected = []
    listed = examples.select { |e| e["status"] == "pending" }.map do |example|
      file = normalize_path(example["file_path"])
      message = example["pending_message"].to_s
      entry = { "file" => file, "description" => example["full_description"], "message" => message }

      if policy["required"].any? { |req| required_match?(req, file, example["full_description"]) }
        # Reported by check_required; an exception never applies.
        entry.merge("excused_by" => nil)
      elsif (exception = policy["pending_exceptions"].find { |x| x["file"] == file && x["description"] == example["full_description"] })
        used << exception
        if exception["expires"] < today
          errors << "Pending exception expired on #{exception['expires'].iso8601} (owner #{exception['owner']}): #{label(example)}"
        end
        entry.merge("excused_by" => "exception", "owner" => exception["owner"], "expires" => exception["expires"].iso8601)
      elsif (allowed = policy["allowed_pending_messages"].find { |a| a["message"] == message })
        entry.merge("excused_by" => "allowed_pending_message", "reason" => allowed["reason"])
      else
        unexpected << example
        entry.merge("excused_by" => nil)
      end
    end

    unexpected.first(MAX_LISTED).each do |example|
      errors << "Unexpected pending example in the #{suite} suite (#{example['pending_message'].inspect}): #{label(example)}"
    end
    errors << "...and #{unexpected.size - MAX_LISTED} more unexpected pending examples." if unexpected.size > MAX_LISTED

    (policy["pending_exceptions"] - used).each do |exception|
      notices << "Pending exception no longer needed (the example ran or no longer exists): " \
                 "#{exception['file']} \"#{exception['description']}\". Remove it from the policy."
    end

    listed
  end

  def check_required(examples, policy, errors)
    policy["required"].each do |req|
      matching = examples.select { |e| required_match?(req, normalize_path(e["file_path"]), e["full_description"]) }
      what = [ req["file"], req["description"] ].compact.join(" ")
      if matching.empty?
        errors << "Required regression did not run: #{what}"
        next
      end

      matching.reject { |e| e["status"] == "passed" }.each do |example|
        errors << "Required regression #{example['status']} (it can't be excused): #{label(example)}"
      end
    end
  end

  def required_match?(req, file, description)
    req["file"] == file && (req["description"].nil? || req["description"] == description)
  end

  def label(example)
    "#{normalize_path(example['file_path'])}:#{example['line_number']} #{example['full_description']}"
  end

  def normalize_path(path)
    path.to_s.delete_prefix("./")
  end

  def present?(value)
    !value.nil? && !(value.respond_to?(:empty?) && value.empty?)
  end
end
