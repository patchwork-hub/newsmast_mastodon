# frozen_string_literal: true

# Checks what a job of .github/workflows/upgrade-verification.yml recorded with
# script/ci/record_step.rb and writes redacted evidence.
#
#   ruby script/ci/check_verification.rb frontend --dir DIR --host HOST [--evidence-dir OUT]
#   ruby script/ci/check_verification.rb search --dir DIR [--evidence-dir OUT]
#
# Exit status: 0 passed, 1 failed, 2 invalid invocation or policy file, 3
# blocked: a step could not run, which is not a pass. Standard library only.

require "fileutils"
require "json"
require "open3"
require "optparse"
require "yaml"
require_relative "check_spec_results"
require_relative "../upgrade/frontend_check"
require_relative "../upgrade/search_check"
require_relative "../../lib/newsmast_mastodon/install_manifest"

module CheckVerification
  EXIT = { "passed" => 0, "failed" => 1, "blocked" => 3 }.freeze
  LOCALE = "app/javascript/mastodon/locales/en.json"
  SCRIPT_FILE = /\.(?:jsx?|tsx?)\z/

  module_function

  def run(argv, env: ENV, out: $stdout)
    kind, options = parse(argv)
    steps = (kind == "frontend" ? FrontendCheck : SearchCheck)::STEPS.keys.to_h { |name| [ name, read_json(options, "#{name}.step.json") ] }
    result = kind == "frontend" ? frontend(options, steps) : SearchCheck.check(steps: steps, facts: read_json(options, "search.json"))
    write_evidence(options, kind, steps, result, env) if options[:evidence_dir]
    report(kind, result, out, env)
    EXIT.fetch(result.verdict)
  rescue OptionParser::ParseError, FrontendCheck::PolicyError, Errno::ENOENT, Psych::Exception, Date::Error => e
    out.puts "::error::#{e.message}"
    2
  end

  def parse(argv)
    options = { policy: File.expand_path("../../config/upgrade_policy.yml", __dir__) }
    kind, *rest = OptionParser.new do |o|
      %i[dir host policy evidence_dir].each { |name| o.on("--#{name.to_s.tr('_', '-')} VALUE") { |value| options[name] = value } }
      o.on("--today DATE") { |value| options[:today] = Date.iso8601(value) }
    end.parse(argv)
    raise OptionParser::InvalidArgument, "expected frontend or search" unless %w[frontend search].include?(kind) && rest.empty?
    raise OptionParser::MissingArgument, "--dir" unless options[:dir]
    raise OptionParser::MissingArgument, "--host" if kind == "frontend" && options[:host].nil?

    [ kind, options ]
  end

  def read_json(options, name) = CheckSpecResults.read_json(File.join(options[:dir], name))

  def frontend(options, steps)
    host = options[:host]
    upstream, found = Open3.capture2("git", "-C", host, "show", "HEAD:#{LOCALE}", err: File::NULL)
    FrontendCheck.check(
      steps: steps,
      messages: { "before" => found.success? ? JSON.parse(upstream) : nil, "after" => CheckSpecResults.read_json(File.join(host, LOCALE)) },
      installed: NewsmastMastodon::InstallManifest.entries([]).map(&:target).grep(SCRIPT_FILE),
      bundled: bundled_sources(host),
      logs: FrontendCheck::WARNING_LOGS.to_h { |name| [ name, read_log(options, name) ] },
      tests: read_json(options, "vitest.json"),
      policy: FrontendCheck.load_policy(YAML.safe_load_file(options[:policy], permitted_classes: [ Date ])),
      today: options[:today] || Date.today
    )
  end

  # Source maps name sources relative to themselves: ../../app/javascript/...
  def bundled_sources(host)
    Dir.glob(File.join(host, "public/packs/**/*.map")).flat_map do |path|
      map = CheckSpecResults.read_json(path)
      map.is_a?(Hash) ? Array(map["sources"]) : []
    end.map { |source| source.to_s.sub(%r{\A(?:\.\./)+}, "") }.uniq
  end

  def read_log(options, name)
    path = File.join(options[:dir], "#{name}.log")
    File.file?(path) ? File.read(path, encoding: "UTF-8").scrub : ""
  end

  def write_evidence(options, kind, steps, result, env)
    FileUtils.mkdir_p(options[:evidence_dir])
    summary = { "check" => kind, "verdict" => result.verdict, "findings" => result.findings.map(&:to_h), "notices" => result.notices,
                "steps" => steps }.merge(result.summary)
    versions = read_log(options, "versions")
    summary["versions"] = versions.lines.map(&:strip).reject(&:empty?) unless versions.empty?
    File.write(File.join(options[:evidence_dir], "summary.json"), CheckSpecResults.redact("#{JSON.pretty_generate(summary)}\n", env))
    Dir.glob(File.join(options[:dir], "*.{json,log}")).each do |path|
      File.write(File.join(options[:evidence_dir], File.basename(path)), CheckSpecResults.redact(File.read(path, encoding: "UTF-8").scrub, env))
    end
  end

  def report(kind, result, out, env)
    headline = "#{kind.capitalize} verification: #{result.verdict}"
    lines = result.findings.map { |finding| "#{finding.status}: #{finding.message}" }
    result.notices.each { |notice| out.puts "::notice::#{notice}" }
    lines.each { |line| out.puts "::error::#{line}" }
    out.puts headline
    path = env["GITHUB_STEP_SUMMARY"]
    return if path.to_s.empty?

    File.write(path, "### #{headline}\n\n#{(lines + result.notices.map { |notice| "Notice: #{notice}" }).map { |line| "- #{line}\n" }.join}\n", mode: "a")
  end
end

exit CheckVerification.run(ARGV.dup) if $PROGRAM_NAME == __FILE__
