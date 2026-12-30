# frozen_string_literal: true

require "date"
require_relative "verification"

# Decides whether Mastodon's frontend still works with the gem's files in it.
# Pure logic: script/ci/check_verification.rb collects the facts.
module FrontendCheck
  STEPS = {
    "gem-install" => :check, "yarn-install" => :infrastructure, "gem-javascript-tests" => :check, "i18n-extract" => :check,
    "typecheck" => :check, "build" => :check, "host-diff" => :check, "host-javascript-tests" => :check
  }.freeze

  # The logs searched for warnings.
  WARNING_LOGS = %w[i18n-extract build].freeze
  WARNING = /\A\(!\)|\A\[[A-Z][A-Z_]+\]|\bwarn(?:ing)?\b|\bdeprecat/i
  # Vite lists every file it writes, and some are called "warning".
  ASSET_LINE = %r{\Apublic/packs}
  ANSI = /\e\[[0-9;]*[A-Za-z]/

  # The gem's own test, copied into the host.
  GEM_TEST = "newsmast_local_only-test.jsx"

  class PolicyError < StandardError; end

  module_function

  # messages: { "before" => upstream's en.json, "after" => the extracted one }.
  # installed: the JavaScript files the installer copies, as host paths.
  # bundled: source paths in the production build's source maps.
  # tests: Vitest's JSON report. policy: from .load_policy.
  def check(steps:, messages:, installed:, bundled:, logs:, tests:, policy:, today: Date.today)
    findings = Verification.steps(STEPS, steps)
    passed = ->(name) { steps[name].is_a?(Hash) && steps[name]["exit_code"] == 0 }
    added = {}
    if passed.call("i18n-extract")
      drift, added = translations(messages, policy.fetch("added_messages"))
      findings += drift
    end
    findings += unused(installed, bundled) if passed.call("build")
    findings += vitest(tests) if passed.call("host-javascript-tests")
    warned, notices, seen = warnings(logs, policy.fetch("known_warnings"), today)
    findings += warned

    Verification::Result.new(findings, notices, {
      "added_messages" => added, "gem_files_in_bundle" => (installed & bundled).size, "gem_files_installed" => installed.size,
      "tests" => tests.is_a?(Hash) ? tests.slice("numTotalTests", "numPassedTests", "numFailedTests", "numPendingTests") : nil,
      "warnings" => seen
    })
  end

  def translations(messages, expected)
    before, after = messages.values_at("before", "after")
    return [ [ Verification.failed("en.json could not be read before and after extraction") ], {} ] unless [ before, after ].all? { |file| file.is_a?(Hash) && file.any? }

    added = after.except(*before.keys)
    findings = (before.keys - after.keys).map { |id| "#{id} is no longer extracted: Mastodon uses it, but the installed frontend doesn't declare it" }
    findings += before.keys.intersection(after.keys).reject { |id| before[id] == after[id] }.map { |id| "#{id} changed its text" }
    findings += (added.keys - expected.keys).map { |id| "#{id} is new and not in added_messages" }
    findings += (expected.keys - added.keys).map { |id| "#{id} is in added_messages, but the gem no longer adds it" }
    findings += added.keys.intersection(expected.keys).reject { |id| added[id] == expected[id] }
                     .map { |id| "#{id} is #{added[id].inspect}, not #{expected[id].inspect}" }
    [ findings.map { |message| Verification.failed("Translation drift: #{message}") }, added ]
  end

  # A file upstream renamed or stopped importing still copies and builds
  # without an error, but the gem's version of it is dead code.
  def unused(installed, bundled)
    return [ Verification.failed("The build has no source maps, so its contents can't be checked") ] if bundled.empty?
    return [ Verification.failed("The installer copies no JavaScript files") ] if installed.empty?

    (installed - bundled).map { |path| Verification.failed("#{path} is installed but not in the production build; did upstream rename or stop importing it?") }
  end

  def vitest(report)
    return [ Verification.failed("The host JavaScript tests left no report") ] unless report.is_a?(Hash)

    findings = []
    findings << "#{report['numFailedTests']} host JavaScript tests failed" unless report["success"] == true && report["numFailedTests"] == 0
    own = Array(report["testResults"]).find { |file| File.basename(file["name"].to_s) == GEM_TEST }
    results = Array(own && own["assertionResults"])
    findings << "#{GEM_TEST} did not run in the host" if results.empty?
    findings += results.reject { |result| result["status"] == "passed" }.map { |result| "#{GEM_TEST}: #{result['fullName']} #{result['status']}" }
    findings.map { |message| Verification.failed(message) }
  end

  def warnings(logs, known, today)
    findings = []
    used = []
    seen = WARNING_LOGS.flat_map do |name|
      logs[name].to_s.gsub(ANSI, "").lines.map(&:strip).reject { |line| line.match?(ASSET_LINE) }.grep(WARNING).uniq.map do |line|
        entry = known.find { |candidate| line.include?(candidate["contains"]) }
        used << entry if entry
        if entry.nil? then findings << Verification.failed("New warning in #{name}: #{line[0, 300]}")
        elsif entry["expires"] < today
          findings << Verification.failed("The known warning #{entry['contains'].inspect} expired on #{entry['expires']}; review it again")
        end
        { "log" => name, "line" => line[0, 300], "known" => !entry.nil? }
      end
    end
    unused = (known - used).map { |entry| "The known warning #{entry['contains'].inspect} did not appear; remove it if upstream fixed it." }
    [ findings.uniq, unused, seen ]
  end

  # Validates the frontend section of config/upgrade_policy.yml.
  def load_policy(data)
    section = data.is_a?(Hash) ? data["frontend"] : nil
    raise PolicyError, "frontend must be a mapping" unless section.is_a?(Hash)

    messages = section["added_messages"] || {}
    unless messages.is_a?(Hash) && messages.all? { |id, text| id.is_a?(String) && text.is_a?(String) && !text.strip.empty? }
      raise PolicyError, "frontend: added_messages must map message IDs to their English text"
    end

    known = section["known_warnings"] || []
    raise PolicyError, "frontend: known_warnings must be a list" unless known.is_a?(Array)

    known.each do |entry|
      blank = %w[contains reason owner].reject { |field| entry.is_a?(Hash) && !entry[field].to_s.strip.empty? }
      raise PolicyError, "frontend: a known warning needs a #{blank.join(', ')}" if blank.any?
      # A short text would also hide warnings nobody reviewed.
      raise PolicyError, "frontend: #{entry['contains'].inspect} is too short to identify one warning" if entry["contains"].length < 12
      raise PolicyError, "frontend: #{entry['contains'].inspect} needs an expires date" unless entry["expires"].is_a?(Date)
    end
    { "added_messages" => messages, "known_warnings" => known }
  end
end
