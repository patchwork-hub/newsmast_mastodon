# frozen_string_literal: true

# Checks the snapshots of one previous-version database upgrade and writes
# redacted evidence. See .github/workflows/upgrade-verification.yml.
#
#   ruby script/ci/check_database_upgrade.rb --dir tmp/upgrade-evidence \
#     --from-mastodon 4.7.6 --from-gem 4.7.6.0 --from-revision SHA \
#     --to-mastodon 4.7.7 --to-gem 4.7.7.0 [--evidence-dir DIR]
#
# --dir holds before.json, pre_deployment.json, after.json and fresh.json, and
# the *.log files of the steps. Exit status: 0 the upgrade is intact, 1 it is
# not, 2 invalid invocation or policy file. Standard library only.

require "fileutils"
require "json"
require "optparse"
require "yaml"
require_relative "check_spec_results"
require_relative "../upgrade/database_upgrade"

module CheckDatabaseUpgrade
  REQUIRED = %i[dir from_mastodon from_gem to_mastodon to_gem].freeze

  module_function

  def run(argv, env: ENV, out: $stdout)
    options = parse(argv)
    allowed = DatabaseUpgrade.load_policy(YAML.safe_load_file(options[:policy], permitted_classes: [ Date ]))
    result = DatabaseUpgrade.check(
      snapshots: DatabaseUpgrade::PHASES.to_h { |phase| [ phase, CheckSpecResults.read_json(File.join(options[:dir], "#{phase}.json")) ] },
      expect: {
        from: { "mastodon_version" => options[:from_mastodon], "gem_version" => options[:from_gem], "gem_revision" => options[:from_revision] },
        to: { "mastodon_version" => options[:to_mastodon], "gem_version" => options[:to_gem] }
      },
      allowed: allowed, today: options[:today] || Date.today
    )
    write_evidence(options, result, env) if options[:evidence_dir]
    report(options, result, out, env)
    result.ok? ? 0 : 1
  rescue OptionParser::ParseError, DatabaseUpgrade::PolicyError, Errno::ENOENT, Psych::Exception, Date::Error => e
    out.puts "::error::#{e.message}"
    2
  end

  def parse(argv)
    options = { policy: File.expand_path("../../config/upgrade_policy.yml", __dir__) }
    OptionParser.new do |o|
      (REQUIRED + %i[from_revision policy evidence_dir]).each do |name|
        o.on("--#{name.to_s.tr('_', '-')} VALUE") { |value| options[name] = value }
      end
      o.on("--today DATE") { |value| options[:today] = Date.iso8601(value) }
    end.parse!(argv)
    missing = REQUIRED.select { |name| options[name].to_s.empty? }
    raise OptionParser::MissingArgument, missing.map { |name| "--#{name.to_s.tr('_', '-')}" }.join(", ") if missing.any?

    options
  end

  def write_evidence(options, result, env)
    FileUtils.mkdir_p(options[:evidence_dir])
    summary = result.summary.merge("errors" => result.errors, "notices" => result.notices)
    File.write(File.join(options[:evidence_dir], "summary.json"), CheckSpecResults.redact("#{JSON.pretty_generate(summary)}\n", env))
    Dir.glob(File.join(options[:dir], "*.{json,log}")).each do |path|
      File.write(File.join(options[:evidence_dir], File.basename(path)), CheckSpecResults.redact(File.read(path, encoding: "UTF-8").scrub, env))
    end
  end

  def report(options, result, out, env)
    run = result.summary.fetch("migrations_run", {})
    headline = "Database upgrade #{options[:from_gem]} to #{options[:to_gem]}: #{result.ok? ? 'intact' : 'NOT intact'}"
    counts = "#{run.fetch('pre_deployment', []).size} pre-deployment and #{run.fetch('post_deployment', []).size} post-deployment migrations ran, " \
             "#{result.summary.fetch('seeded_records', 0)} seeded records compared."

    result.notices.each { |notice| out.puts "::notice::#{notice}" }
    result.errors.each { |error| out.puts "::error::#{error}" }
    out.puts headline, counts

    step_summary = env["GITHUB_STEP_SUMMARY"]
    return if step_summary.to_s.empty?

    lines = [ "### #{headline}", "", counts, "" ]
    lines.concat(result.errors.map { |error| "- #{error}" })
    lines.concat(result.notices.map { |notice| "- Notice: #{notice}" })
    run.each { |phase, names| lines.concat([ "", "#{phase}:", "" ], names.map { |name| "- `#{name}`" }) if names.any? }
    File.write(step_summary, "#{lines.join("\n")}\n", mode: "a")
  end
end

exit CheckDatabaseUpgrade.run(ARGV.dup) if $PROGRAM_NAME == __FILE__
