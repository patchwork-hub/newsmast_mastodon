# frozen_string_literal: true

# Checks one RSpec run against config/upgrade_policy.yml and writes redacted
# evidence for upload. See docs/internal/mastodon-upgrade/RUNBOOK.md (Phase E).
#
#   ruby script/ci/check_spec_results.rb --suite host \
#     --results tmp/spec-evidence/results.json \
#     --identity tmp/spec-evidence/identity.json \
#     --exit-code "$(cat tmp/spec-evidence/exit-code)" \
#     [--log tmp/spec-evidence/console.log] [--inventory tmp/spec-evidence/inventory.json] [--evidence-dir DIR] \
#     [--expect-mastodon-version 4.7.7] [--expect-gem-version 4.7.7.0]
#
# Exit status: 0 the run is valid evidence, 1 it is not, 2 invalid invocation
# or policy file. Uses only the standard library, so it runs under any bundle.

require "fileutils"
require "json"
require "optparse"
require "yaml"
require_relative "spec_results"

module CheckSpecResults
  # Environment variables whose values never belong in uploaded evidence.
  SECRET_NAME = /PASS|SECRET|TOKEN|KEY|CREDENTIAL|PRIVATE/i
  # Any userinfo in a URL, including a password with an empty username
  # (redis://:password@host).
  URL_USERINFO = %r{(\b[a-z][a-z0-9+.-]*://)[^/\s@]+@}i

  module_function

  def run(argv, env: ENV, out: $stdout)
    options = parse(argv)
    policy = SpecResults.load_policy(YAML.safe_load_file(options[:policy], permitted_classes: [ Date ]))

    result = SpecResults.check(
      suite: options.fetch(:suite),
      results: read_json(options[:results]),
      identity: read_json(options[:identity]),
      exit_code: options[:exit_code],
      policy: policy.fetch(options.fetch(:suite)),
      today: options[:today] || Date.today,
      expect: { mastodon_version: options[:mastodon_version], gem_version: options[:gem_version] }
    )
    write_evidence(options, result, env) if options[:evidence_dir]
    report(result, out, env)
    result.ok? ? 0 : 1
  rescue OptionParser::ParseError, ArgumentError, KeyError, SpecResults::PolicyError, Errno::ENOENT, Psych::Exception => e
    out.puts "::error::#{e.message}"
    2
  end

  def parse(argv)
    options = { policy: File.expand_path("../../config/upgrade_policy.yml", __dir__) }
    OptionParser.new do |o|
      o.on("--suite SUITE", SpecResults::SUITES) { |v| options[:suite] = v }
      o.on("--results PATH") { |v| options[:results] = v }
      o.on("--identity PATH") { |v| options[:identity] = v }
      o.on("--exit-code CODE") { |v| options[:exit_code] = Integer(v, exception: false) unless v.strip.empty? }
      o.on("--policy PATH") { |v| options[:policy] = v }
      o.on("--log PATH") { |v| options[:log] = v }
      o.on("--inventory PATH") { |v| options[:inventory] = v }
      o.on("--evidence-dir DIR") { |v| options[:evidence_dir] = v }
      o.on("--expect-mastodon-version VERSION") { |v| options[:mastodon_version] = v }
      o.on("--expect-gem-version VERSION") { |v| options[:gem_version] = v }
      o.on("--today DATE") { |v| options[:today] = Date.iso8601(v) }
    end.parse!(argv)
    raise OptionParser::MissingArgument, "--suite" unless options[:suite]
    raise OptionParser::MissingArgument, "--results" unless options[:results]
    raise OptionParser::MissingArgument, "--identity" unless options[:identity]

    options
  end

  # nil when the file is missing, empty or not JSON: the check reports it.
  def read_json(path)
    return unless path && File.file?(path)

    JSON.parse(File.read(path, encoding: "UTF-8"))
  rescue JSON::ParserError
    nil
  end

  def write_evidence(options, result, env)
    dir = options[:evidence_dir]
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "summary.json"), redact("#{JSON.pretty_generate(result.summary.merge('errors' => result.errors, 'notices' => result.notices))}\n", env))
    [ [ :results, "results.json" ], [ :identity, "identity.json" ], [ :log, "console.log" ], [ :inventory, "inventory.json" ] ].each do |key, name|
      path = options[key]
      next unless path && File.file?(path)

      File.write(File.join(dir, name), redact(File.read(path, encoding: "UTF-8").scrub, env))
    end
  end

  # Removes credentials from text before it is uploaded: URL userinfo and the
  # values of secret-looking environment variables, both as written and as
  # they appear inside JSON strings (quotes, backslashes and newlines escaped).
  def redact(text, env = ENV)
    redacted = text.gsub(URL_USERINFO, '\1[REDACTED]@')
    env.each do |name, value|
      next unless name.match?(SECRET_NAME) && value.to_s.length >= 4

      [ value, JSON.generate(value)[1..-2] ].uniq.each { |form| redacted = redacted.gsub(form, "[REDACTED]") }
    end
    redacted
  end

  def report(result, out, env)
    counts = result.summary["counts"]
    detail = "no usable report"
    if counts
      detail = "#{counts['examples']} examples, #{counts['passed']} passed, #{counts['failed']} failed, #{counts['pending']} pending"
    end
    headline = "#{result.summary['suite']} suite: #{detail}"

    result.notices.each { |n| out.puts "::notice::#{n}" }
    result.errors.each { |e| out.puts "::error::#{e}" }
    out.puts "#{headline} - #{result.ok? ? 'valid evidence' : 'NOT valid evidence'}"

    step_summary = env["GITHUB_STEP_SUMMARY"]
    return if step_summary.to_s.empty?

    lines = [ "### #{headline}", "", result.ok? ? "Valid evidence." : "**Not valid evidence.**", "" ]
    lines.concat(result.errors.map { |e| "- #{e}" })
    lines.concat(result.notices.map { |n| "- Notice: #{n}" })
    File.write(step_summary, "#{lines.join("\n")}\n", mode: "a")
  end
end

exit CheckSpecResults.run(ARGV.dup) if $PROGRAM_NAME == __FILE__
