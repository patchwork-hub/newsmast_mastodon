# frozen_string_literal: true

# Keeps the go/no-go record of a release, and says what still blocks it.
#
#   ruby script/staging/deployment_decision.rb start --smoke DIR/smoke.json --record record.yml
#   ruby script/staging/deployment_decision.rb check --stage staging|production|deployed \
#     --smoke DIR/smoke.json --record record.yml [--revision FILE --health FILE] [--out decision.md]
#
# `start` writes a record to fill in, only for a staging report that passed.
# `check` reads it. People fill in the checks and the decisions; this script
# decides nothing, contacts nothing, and deploys or restores nothing.
# See docs/internal/mastodon-upgrade/staging-checks.md.
#
# Exit status: 0 the stage is complete, 1 something blocks it, 2 invalid call
# or files. Standard library only.

require "digest"
require "json"
require "optparse"
require "yaml"
require_relative "decision_record"

module StagingSmoke
  module DeploymentDecision
    HEADER = <<~TEXT
      # Go/no-go record. Fill in the empty values; every one counts.
      # - result: passed, failed or not_applicable. note: what you checked, or why it doesn't apply.
      # - by: a person, in quotes, such as "@operator". at: a time, such as 2026-01-31T10:00:00Z.
      # - staging_decision and production_decision: go or no-go. outcome: keep or roll back.
      # - rollback.steps and restart_steps: a list, each step on its own line after "- ".
      # Write no passwords, tokens or addresses of backups here.
    TEXT
    READY = {
      "staging" => "Staging is accepted. Production needs its own decision.",
      "production" => "The production deployment is approved by the operator. Nothing was deployed.",
      "deployed" => "The deployment is confirmed."
    }.freeze
    # The gates of bin/upgrade that the same decisions belong to.
    GATES = { "staging" => %w[staging_acceptance staging_decision], "production" => %w[production_approval production_decision] }.freeze

    module_function

    def run(argv, out: $stdout, now: Time.now)
      command = argv.shift
      options = parse(argv)
      case command
      when "start" then start(options, out)
      when "check" then check(options, out, now)
      else raise Error, "Use `start` or `check`"
      end
    rescue OptionParser::ParseError, Error, SystemCallError => e
      out.puts e.message.lines.map { |line| "::error::#{line.chomp}" }
      2
    end

    def parse(argv)
      options = {}
      OptionParser.new do |o|
        %i[smoke record revision health out].each { |key| o.on("--#{key} PATH") { |v| options[key] = v } }
        o.on("--stage STAGE", DecisionRecord::STAGES) { |v| options[:stage] = v }
      end.parse!(argv)
      options
    end

    def start(options, out)
      need(options, :smoke, :record)
      smoke, digest = report(options[:smoke])
      problems = DecisionRecord.report_problems(smoke)
      raise Error, [ "#{options[:smoke]} can't start a record:", *problems ].join("\n") if problems.any?

      # Never over a record that people have filled in.
      # Through JSON, so that YAML doesn't write repeated parts as references.
      yaml = YAML.dump(JSON.parse(JSON.generate(DecisionRecord.template(smoke, digest))), line_width: -1).delete_prefix("---\n")
      File.write(options[:record], "#{HEADER}\n#{yaml}", mode: File::WRONLY | File::CREAT | File::EXCL)
      out.puts "Wrote #{options[:record]}. Fill it in, then run `check --stage staging`."
      0
    rescue Errno::EEXIST
      raise Error, "#{options[:record]} already exists"
    end

    def check(options, out, now)
      need(options, :stage, :smoke, :record)
      smoke, digest = report(options[:smoke])
      record = DecisionRecord.new(yaml(options[:record]), smoke, digest: digest, now: now,
                                  revision: options[:revision] && json(options[:revision]), health: options[:health] && samples(options[:health]))
      parts = record.parts(options[:stage])
      blocked = parts.values.any?(&:any?)
      File.write(options[:out], markdown(record, options[:stage], parts, blocked)) if options[:out]

      parts.each do |title, problems|
        out.puts "#{problems.any? ? 'blocked' : 'complete'}  #{title}"
        out.puts problems.map { |text| "::error::#{title}: #{one_line(text)}" }
      end
      out.puts record.notices.map { |text| "::warning::#{text}" } unless options[:stage] == "staging"
      out.puts blocked ? blocked_text(record, options[:stage]) : READY.fetch(options[:stage])
      out.puts gate_text(record, options[:stage]) if !blocked && GATES.key?(options[:stage])
      blocked ? 1 : 0
    end

    def blocked_text(record, stage)
      return "Blocked: don't continue." unless stage == "deployed"

      owner = record.rollback_owner.empty? ? "the rollback owner" : record.rollback_owner
      "Not confirmed. Tell #{owner}, who decides whether to roll back with the steps in the record."
    end

    def gate_text(record, stage)
      gate, name = GATES.fetch(stage)
      "To have it in the run's report: bin/upgrade decide --to #{record.smoke.dig('deployment', 'mastodon_version')} --gate #{gate} " \
        "--decision approved --by #{record.data[name]['by']} --note \"<link to this record>\""
    end

    def markdown(record, stage, parts, blocked)
      data = record.data
      deployment = record.smoke["deployment"].is_a?(Hash) ? record.smoke["deployment"] : {}
      lines = [ "# Go/no-go for #{deployment['gem_tag']}: #{stage} #{blocked ? 'blocked' : 'complete'}", "" ]
      lines << "- Mastodon #{deployment['mastodon_version']}, newsmast_mastodon #{deployment['gem_tag']}"
      lines << "- Checked on #{deployment['url']} at #{record.smoke['checked_at']}"
      lines.push("", "| Part | State | Missing or wrong |", "| --- | --- | --- |")
      lines.concat(parts.map { |title, problems| "| #{title} | #{problems.any? ? 'blocked' : 'complete'} | #{problems.map { |text| cell(text) }.join('<br>')} |" })
      lines.push("", "## Decisions", "", "| Decision | | By | At | Note |", "| --- | --- | --- | --- | --- |")
      decisions = { "Staging" => data["staging_decision"], "Production" => data["production_decision"], "After the deployment" => (data["after_deployment"] || {})["outcome"] }
      lines.concat(decisions.map { |title, entry| "| #{title} | #{%w[decision by at note].map { |key| cell(entry.is_a?(Hash) ? entry[key] : nil) }.join(' | ')} |" })
      lines.push("", "## Checks by hand", "", "| Check | Result | By | At | Note |", "| --- | --- | --- | --- | --- |")
      entries = Array(data["manual_checks"]).grep(Hash)
      entries += [ [ "Restore rehearsal", "restore_rehearsal" ], [ "Production backup", "production_backup" ] ].map { |title, key| { "check" => title }.merge(data[key].is_a?(Hash) ? data[key] : {}) } unless stage == "staging"
      entries += Array((data["after_deployment"] || {})["checks"]).grep(Hash) if stage == "deployed"
      lines.concat(entries.map { |entry| "| #{%w[check result by at note].map { |key| cell(entry[key]) }.join(' | ')} |" })
      lines.concat(plan(data)) unless stage == "staging"
      "#{lines.join("\n")}\n"
    end

    def plan(data)
      rollback = data["rollback"].is_a?(Hash) ? data["rollback"] : {}
      steps = ->(list) { Array(list).each_with_index.map { |step, index| "#{index + 1}. #{one_line(step)}" } }
      [ "", "## Restart steps", "", *steps.call(data["restart_steps"]), "", "## Rollback", "",
        "#{rollback['owner']} goes back to #{rollback['gem_tag']}, host commit #{rollback['host_revision']}:", "", *steps.call(rollback["steps"]) ]
    end

    def cell(value)
      text = value.is_a?(Time) ? value.utc.iso8601 : value.to_s
      one_line(text).gsub(/[\\|]/) { |character| "\\#{character}" }
    end

    def one_line(text) = text.to_s.gsub(/\s+/, " ").strip

    def need(options, *keys)
      missing = keys.reject { |key| options[key] }
      raise OptionParser::MissingArgument, missing.map { |key| "--#{key}" }.join(", ") if missing.any?
    end

    def report(path)
      text = File.read(path, encoding: "UTF-8")
      [ JSON.parse(text), Digest::SHA256.hexdigest(text) ]
    rescue JSON::ParserError
      raise Error, "#{path} is not valid JSON"
    end

    def json(path) = report(path).first

    def samples(path)
      File.readlines(path, chomp: true, encoding: "UTF-8").reject { |line| line.strip.empty? }.map { |line| JSON.parse(line) }
    rescue JSON::ParserError
      raise Error, "#{path} must hold one JSON sample on each line"
    end

    def yaml(path)
      YAML.safe_load(File.read(path, encoding: "UTF-8"), permitted_classes: [ Time, Date ])
    rescue Psych::Exception => e
      raise Error, "#{path} is not valid YAML (#{e.message}). Names such as \"@operator\" need quotes"
    end
  end
end

exit StagingSmoke::DeploymentDecision.run(ARGV.dup) if $PROGRAM_NAME == __FILE__
