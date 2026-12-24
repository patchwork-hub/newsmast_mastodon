# frozen_string_literal: true

# Keeps the records of trying out bin/upgrade by hand on real upgrade releases,
# and the scorecard that the team reviews after the third one.
#
#   ruby script/upgrade/trial_scorecard.rb add --run-dir tmp/upgrade/<TO>/<RUN_ID>
#   ruby script/upgrade/trial_scorecard.rb check [--to X.Y.Z]
#   ruby script/upgrade/trial_scorecard.rb scorecard
#
# `add` writes what the CLI knows about a run into the record of its release,
# one file per release, whatever the number of runs. People fill in the rest.
# `check` says what is missing or contradictory. `scorecard` writes the table.
# None of them runs a check, contacts anything or decides anything.
# See docs/internal/mastodon-upgrade/reports/trial/README.md.
#
# Exit status: 0 done (check: complete), 1 a record is incomplete, 2 invalid
# invocation or record. Standard library only.

require "date"
require "fileutils"
require "json"
require "optparse"
require "time"
require "yaml"
require_relative "evidence"

module NewsmastUpgrade
  module TrialScorecard
    class Error < StandardError; end

    DIRECTORY = "docs/internal/mastodon-upgrade/reports/trial"
    RELEASES = 3
    EVIDENCE = %w[pull_request_ci merged_ci security host_verification].freeze
    RESUMED = %w[prepare analyze verify].freeze
    ANSWER = { "answer" => nil, "note" => nil }.freeze
    RESULT = { "result" => nil, "note" => nil }.freeze
    FINDING = %w[kind summary same_inputs root_cause issue owner resolution reached_staging material_fix].freeze
    RUN = %w[run_id cli_commit uncommitted_changes verdict publishable commands minutes repeated not_passed].freeze
    # Everything a record has. nil is a question that nobody answered yet, an
    # empty list says that there was nothing.
    TEMPLATE = {
      "schema_version" => 1,
      "release" => { "from" => nil, "to" => nil },
      "operator" => nil, "date" => nil,
      "deployed" => { "mastodon_version" => nil, "host_commit" => nil, "gem_tag" => nil, "gem_commit" => nil },
      "target_commit" => nil,
      "runs" => [],
      "hands_on_minutes" => nil,
      "as_documented" => ANSWER, "reproducible" => ANSWER,
      "interventions" => nil,
      "resume_check" => RESULT, "stale_check" => RESULT,
      "untested" => nil,
      "evidence" => EVIDENCE.to_h { |key| [ key, { "result" => nil, "link" => nil } ] },
      "staging" => { "kind" => nil, "result" => nil, "link" => nil, "note" => nil, "outstanding" => nil },
      "findings" => nil
    }.freeze
    LISTS = %w[runs interventions untested findings].freeze
    CHOICES = {
      "as_documented.answer" => %w[yes no], "reproducible.answer" => %w[yes no],
      "resume_check.result" => %w[passed failed not_performed], "stale_check.result" => %w[passed failed not_performed],
      **EVIDENCE.to_h { |key| [ "evidence.#{key}.result", %w[passed failed not_run] ] },
      "staging.kind" => %w[real rehearsal none], "staging.result" => %w[passed failed]
    }.freeze
    KINDS = %w[cli_defect false_pass false_blocker scope_difference].freeze
    # The kinds that explain why the CLI and another check disagree.
    EXPLAINS = { "passed" => %w[false_pass scope_difference], "failed" => %w[false_blocker cli_defect scope_difference] }.freeze
    COMMIT = /\A\h{40}\z/
    PERSON = /\A@[\w-]+\z/
    GITHUB = %r{\Ahttps://github\.com/\S+\z}
    PRIVATE = {
      %r{https?://(?!github\.com/)}i => "an address of a server",
      /[\w.+-]+@[\w-]+\.\w/ => "an email address",
      %r{(?:/Users|/home)/\w} => "a path of somebody's computer"
    }.freeze
    HEADER = <<~TEXT
      # One upgrade release of the bin/upgrade trial. `trial_scorecard.rb add` fills in
      # `runs`. Fill in the rest, and see README.md for what each field means.
      # An empty value is an open question. A list without entries, [], means nothing.
      # Write no passwords, tokens, personal data or addresses of servers here.
      # Comments that you add are lost when `add` writes the file again.
    TEXT

    # One record, with what makes it invalid (errors) and what is still missing
    # or unexplained (gaps).
    class Record
      attr_reader :name, :data

      def initialize(name, data)
        @name = name
        @data = data
      end

      def errors
        @errors ||= begin
          found = data.is_a?(Hash) ? shape(TEMPLATE, data) : [ "it isn't a mapping" ]
          found = values if found.empty?
          found.map { |text| "#{name}: #{text}" }
        end
      end

      def gaps = @gaps ||= empty + answers + contradictions
      def complete? = errors.empty? && gaps.empty?
      def version = Gem::Version.new(data["release"]["to"])
      def last_run = data["runs"].last || {}
      def findings = Array(data["findings"])
      def dig(path) = path.split(".").reduce(data) { |value, key| value[key] }

      private

      def shape(template, value, at = "")
        return [ "#{at.chomp('.')} must be a mapping" ] unless value.is_a?(Hash)

        (value.keys - template.keys).map { |key| "unknown field #{at}#{key}" } + (template.keys - value.keys).map { |key| "#{at}#{key} is missing" } +
          template.slice(*value.keys).flat_map { |key, inner| inner.is_a?(Hash) ? shape(inner, value[key], "#{at}#{key}.") : [] }
      end

      def values
        found = CHOICES.filter_map { |path, allowed| "#{path} must be #{list(allowed)}" unless [ nil, *allowed ].include?(dig(path)) }
        found << "schema_version must be 1" unless data["schema_version"] == 1
        found << "release.from and release.to must be Mastodon versions" unless data["release"].values.all? { |value| value.to_s.match?(/\A\d+\.\d+\.\d+\z/) }
        found << "release.from must be older than release.to" if found.empty? && Gem::Version.new(data["release"]["from"]) >= version
        found << "the file must be named #{data['release']['to']}.yml" unless name == data["release"]["to"]
        found << "operator must be a GitHub login, such as \"@operator\"" unless data["operator"].nil? || data["operator"].to_s.match?(PERSON)
        found << "date must be a date, such as \"2027-01-31\"" unless data["date"].nil? || date?(data["date"])
        found << "hands_on_minutes must be a number" unless data["hands_on_minutes"].nil? || data["hands_on_minutes"].is_a?(Integer)
        found.concat(%w[deployed.host_commit deployed.gem_commit target_commit].filter_map { |path| "#{path} must be a full commit ID" unless dig(path).nil? || dig(path).to_s.match?(COMMIT) })
        found.concat([ *EVIDENCE.map { |key| "evidence.#{key}.link" }, "staging.link" ].filter_map { |path| "#{path} must be a link to github.com" unless blank?(dig(path)) || dig(path).to_s.match?(GITHUB) })
        lists = [ *LISTS, "staging.outstanding" ].filter_map { |path| "#{path} must be a list" unless dig(path).nil? || dig(path).is_a?(Array) }
        found += lists
        found += run_errors + finding_errors if lists.empty?
        found + private_details(data)
      end

      def run_errors
        data["runs"].to_a.each_with_index.flat_map do |run, index|
          run.is_a?(Hash) && run.keys.sort == RUN.sort ? [] : [ "runs #{index + 1}: must come from `add`" ]
        end
      end

      def finding_errors
        findings.each_with_index.flat_map do |finding, index|
          next [ "findings #{index + 1}: needs #{FINDING.join(', ')} and nothing else" ] unless finding.is_a?(Hash) && finding.keys.sort == FINDING.sort

          found = []
          found << "kind must be #{list(KINDS)}" unless KINDS.include?(finding["kind"])
          found << "issue must be a link to github.com" unless blank?(finding["issue"]) || finding["issue"].to_s.match?(GITHUB)
          found.concat(%w[same_inputs reached_staging material_fix].filter_map { |key| "#{key} must be true or false" unless [ nil, true, false ].include?(finding[key]) })
          found << "other inputs make it a scope_difference, not a #{finding['kind']}" if finding["same_inputs"] == false && %w[false_pass false_blocker].include?(finding["kind"])
          found.map { |text| "findings #{index + 1}: #{text}" }
        end
      end

      # The repository is public.
      def private_details(value, at = nil)
        case value
        when Hash then value.flat_map { |key, inner| private_details(inner, [ at, key ].compact.join(".")) }
        when Array then value.each_with_index.flat_map { |inner, index| private_details(inner, "#{at}.#{index}") }
        when String
          found = PRIVATE.filter_map { |pattern, text| "#{at} has #{text}" if value.match?(pattern) }
          found << "#{at} has what looks like a password or a token" unless Evidence.redact(value, {}) == value
          found
        else []
        end
      end

      # Fields without an answer. A note is needed only where `answers` says so.
      def empty
        optional = %w[link note]
        leaves(data.except("findings", "runs")).filter_map { |path, value| "#{path} is empty" if value.nil? && !optional.include?(path[/\w+\z/]) && !unneeded?(path) } +
          (data["findings"].nil? ? [ "findings is empty" ] : []) + (data["runs"].to_a.empty? ? [ "runs is empty: use `add`" ] : [])
      end

      # Without a real staging there is nothing to say about it but why.
      def unneeded?(path) = path.match?(/\Astaging\.(?:result|outstanding)\z/) && dig("staging.kind") == "none"

      def leaves(value, at = nil)
        return [ [ at, value ] ] unless value.is_a?(Hash)

        value.flat_map { |key, inner| leaves(inner, [ at, key ].compact.join(".")) }
      end

      def answers
        found = %w[as_documented reproducible].filter_map { |key| "#{key}.note: say why not" if dig("#{key}.answer") == "no" && blank?(dig("#{key}.note")) }
        found.concat(%w[resume_check stale_check].filter_map { |key| "#{key}.note: say what you did, or why it wasn't done" if dig("#{key}.result") && blank?(dig("#{key}.note")) })
        found.concat(EVIDENCE.filter_map { |key| "evidence.#{key}.link is empty" if %w[passed failed].include?(dig("evidence.#{key}.result")) && blank?(dig("evidence.#{key}.link")) })
        found << "staging.note: say why there is no result from the real staging" if %w[rehearsal none].include?(dig("staging.kind")) && blank?(dig("staging.note"))
        found << "staging.link is empty" if dig("staging.kind") == "real" && blank?(dig("staging.link"))
        found + deployed_gaps + finding_gaps
      end

      def deployed_gaps
        from = data["release"]["from"]
        version, tag = data["deployed"].values_at("mastodon_version", "gem_tag")
        found = []
        found << "The host ran #{version}, but the run started from #{from}" unless blank?(version) || version == from
        found << "deployed.gem_tag #{tag} isn't a release for Mastodon #{from}" unless blank?(tag) || tag.to_s.match?(/\Av#{Regexp.escape(from)}\.\d+\z/)
        found << "The last run had uncommitted changes" if last_run["uncommitted_changes"]
        found
      end

      def finding_gaps
        findings.each_with_index.flat_map do |finding, index|
          (FINDING - %w[resolution]).filter_map { |key| "findings #{index + 1}: #{key} is empty" if blank?(finding[key]) }
        end
      end

      def contradictions
        return [] if last_run.empty?

        others = EVIDENCE.to_h { |key| [ key, dig("evidence.#{key}.result") ] }
        others["staging"] = dig("staging.result") if dig("staging.kind") == "real"
        verdict = last_run["verdict"]
        kinds = findings.map { |finding| finding["kind"] }
        if verdict == "passed"
          return [] if kinds.intersect?(EXPLAINS["passed"])

          others.select { |_, result| result == "failed" }.keys.map { |key| "bin/upgrade passed, but #{key} failed: add a finding" }
        elsif others.values.all?("passed") && !kinds.intersect?(EXPLAINS["failed"])
          [ "bin/upgrade ended with #{verdict}, but everything else passed: add a finding" ]
        else
          []
        end
      end

      def list(words) = [ words[0..-2].join(", "), words.last ].join(" or ")
      def blank?(value) = value.nil? || value.to_s.strip.empty?

      def date?(value)
        Date.iso8601(value.to_s)
      rescue Date::Error
        false
      end
    end

    module_function

    def run(argv, out: $stdout)
      argv = argv.dup
      command = argv.shift
      options = { dir: File.expand_path("../../#{DIRECTORY}", __dir__) }
      OptionParser.new do |o|
        o.on("--dir DIR") { |value| options[:dir] = File.expand_path(value) }
        o.on("--run-dir DIR") { |value| options[:run] = File.expand_path(value) }
        o.on("--to VERSION") { |value| options[:to] = value }
      end.parse!(argv)
      raise Error, "Unexpected #{argv.join(' ')}" unless argv.empty?

      case command
      when "add" then add(options, out)
      when "check" then check(options, out)
      when "scorecard" then write_scorecard(options[:dir], out)
      else raise Error, "Use `add`, `check` or `scorecard`"
      end
    rescue OptionParser::ParseError, Error, SystemCallError, Psych::Exception, JSON::ParserError => e
      out.puts e.message
      2
    end

    # --- add ---

    def add(options, out)
      raise Error, "--run-dir is missing" unless options[:run]

      report_path = File.join(options[:run], "report.json")
      raise Error, "#{options[:run]} has no report.json. Run `bin/upgrade report` first" unless File.file?(report_path)

      report = JSON.parse(File.read(report_path))
      raise Error, "#{report_path} isn't a report of bin/upgrade with schema_version 1" unless report["schema_version"] == 1 && report["target"]
      raise Error, "The run has no --from version. Start one with `bin/upgrade plan --from`" unless report["from"]

      path = File.join(options[:dir], "#{report['target']}.yml")
      record = File.file?(path) ? Record.new(report["target"], read(path)) : Record.new(report["target"], fresh(report, options[:run]))
      raise Error, record.errors.join("\n") if record.errors.any?
      raise Error, "#{path} is about an upgrade from #{record.data['release']['from']}, the run from #{report['from']}" unless record.data["release"]["from"] == report["from"]

      runs = record.data["runs"]
      runs.reject! { |entry| entry["run_id"] == report["run_id"] }
      runs << run_entry(report, options[:run])
      runs.sort_by! { |entry| entry["run_id"] }
      FileUtils.mkdir_p(options[:dir])
      # Through JSON, so that YAML doesn't write repeated parts as references.
      File.write(path, "#{HEADER}\n#{YAML.dump(JSON.parse(JSON.generate(record.data)), line_width: -1).delete_prefix("---\n")}")
      out.puts "Wrote run #{report['run_id']} to #{path}. Fill in the rest, then run `check`."
      0
    end

    def fresh(report, dir)
      owner = File.join(dir, "work/owner.json")
      commit = JSON.parse(File.read(owner))["pristine_commit"] if File.file?(owner)
      JSON.parse(JSON.generate(TEMPLATE)).merge("release" => { "from" => report["from"], "to" => report["target"] }, "target_commit" => commit)
    end

    # Only names, results and times: details can have paths of the computer.
    def run_entry(report, dir)
      log = File.join(dir, "commands.jsonl")
      commands = File.file?(log) ? File.readlines(log).map { |line| JSON.parse(line) } : []
      seconds = commands.sum { |entry| Time.iso8601(entry["finished_at"]) - Time.iso8601(entry["started_at"]) }
      {
        "run_id" => report["run_id"], "cli_commit" => report.dig("inputs", "gem", "commit"), "uncommitted_changes" => report.dig("inputs", "gem", "dirty"),
        "verdict" => report["verdict"], "publishable" => report["publishable"],
        "commands" => commands.map { |entry| "#{[ entry['command'], *entry['only'] ].join(' ')}: #{entry['exit_code'] || 'interrupted'}" },
        "minutes" => (seconds / 60.0).round,
        "repeated" => RESUMED.select { |name| commands.count { |entry| entry["command"] == name } > 1 },
        "not_passed" => report["checks"].reject { |check| check["status"] == "passed" }.map { |check| "#{check['id']}: #{check['status']}" }
      }
    end

    # --- check and scorecard ---

    def read(path) = YAML.safe_load_file(path, permitted_classes: [ Date ])

    def load(dir)
      Dir.glob(File.join(dir, "*.yml")).reject { |path| File.basename(path) == "decision.yml" }
         .map { |path| Record.new(File.basename(path, ".yml"), read(path)) }.then { |records| records.any? { |record| record.errors.any? } ? records : records.sort_by(&:version) }
    end

    def valid(dir)
      records = load(dir)
      errors = records.flat_map(&:errors)
      raise Error, errors.join("\n") if errors.any?

      records
    end

    def check(options, out)
      records = valid(options[:dir])
      records = records.select { |record| record.name == options[:to] } if options[:to]
      raise Error, "There is no record#{" for #{options[:to]}" if options[:to]}" if records.empty?

      records.each do |record|
        out.puts record.complete? ? "#{record.name}: complete" : [ "#{record.name}: incomplete", *record.gaps.map { |text| "- #{text}" } ]
      end
      records.all?(&:complete?) ? 0 : 1
    end

    def write_scorecard(dir, out)
      text = markdown(valid(dir), decision(dir))
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, "scorecard.md"), text)
      out.puts text
      0
    end

    # The team's decision, or nil.
    def decision(dir)
      path = File.join(dir, "decision.yml")
      return unless File.file?(path)

      data = read(path)
      problem = if !data.is_a?(Hash) || data.keys.sort != %w[by decision note on] || data["decision"].to_s.strip.empty? || data["on"].to_s.empty?
        "needs decision, by, on and note"
      elsif !data["by"].to_s.match?(PERSON) then "by must be a GitHub login"
      elsif (complete = load(dir).count(&:complete?)) < RELEASES then "#{complete} of #{RELEASES} releases are complete, so it is too early"
      end
      raise Error, "decision.yml: #{problem}" if problem

      data
    end

    def markdown(records, decision)
      complete = records.select(&:complete?)
      rows = records.each_with_index.map { |record, index| row(record, index + 1) }
      (records.size + 1..RELEASES + 1).each { |number| rows << [ number > RELEASES ? "#{number}, if needed" : number, *[ nil ] * 6 ] }
      <<~MARKDOWN
        # bin/upgrade trial scorecard

        Written by `ruby script/upgrade/trial_scorecard.rb scorecard` from the records in
        this directory. Don't edit it. See the [README](./README.md).

        | Release | Versions | CLI verdict | CI and staging | Hands-on time | Defects and follow-up | Record |
        | --- | --- | --- | --- | --- | --- | --- |
        #{rows.map { |cells| "| #{cells.join(' | ')} |".gsub(/ {2,}/, ' ') }.join("\n")}

        ## Review

        #{review(records, complete)}

        ## Decision

        #{decision ? "**#{Evidence.cell(decision['decision'])}** (#{decision['by']}, #{decision['on']}) #{Evidence.cell(decision['note'])}".strip : 'None yet. Until the team decides otherwise, developers keep running `bin/upgrade` by hand.'}
      MARKDOWN
    end

    def row(record, number)
      minutes = record.data["hands_on_minutes"]
      [ number, "[#{record.data['release'].values_at('from', 'to').join(' to ')}](#{record.name}.yml)", record.last_run["verdict"], comparison(record), minutes && "#{minutes} min", defects(record),
        record.complete? ? "complete" : "incomplete" ]
    end

    def comparison(record)
      results = EVIDENCE.to_h { |key| [ key, record.dig("evidence.#{key}.result") ] }
      open = results.reject { |_, result| result == "passed" }
      ci = open.empty? ? "CI passed" : open.map { |key, result| "#{key} #{result || 'open'}" }.join(", ")
      kind, result = record.dig("staging.kind"), record.dig("staging.result")
      staging = kind == "real" ? "staging #{result || 'open'}" : { "rehearsal" => "only a staging rehearsal", "none" => "no staging" }.fetch(kind, "staging open")
      "#{ci}, #{staging}"
    end

    def defects(record)
      return if record.data["findings"].nil?
      return "none" if record.findings.empty?

      record.findings.map do |finding|
        text = Evidence.cell("#{finding['kind'].tr('_', ' ')}: #{finding['summary']}")
        "#{finding['issue'] ? "[#{text}](#{finding['issue']})" : text} (#{finding['resolution'].to_s.strip.empty? ? 'open' : 'resolved'})"
      end.join("<br>")
    end

    def review(records, complete)
      status = "#{complete.size} of #{RELEASES} releases are complete."
      return "#{status} The review is due after the third." if complete.size < RELEASES

      reasons = reasons(complete)
      text = [ "#{status} The review is due. The team decides about:", "",
               "- Could developers complete the documented commands? #{tally(complete, 'as_documented')}",
               "- Were the reports reproducible? #{tally(complete, 'reproducible')}",
               "- Which checks still needed someone to step in? #{complete.sum { |record| record.data['interventions'].size }} interventions, listed in the records.",
               "- Did a defect reach staging? #{complete.sum { |record| record.findings.count { |finding| finding['reached_staging'] } }} did.", "" ]
      text << (reasons.empty? ? "Nothing recorded asks for a fourth release. Were the upgrades different enough?" : "Reasons for a fourth release:")
      text.push("", *reasons.map { |reason| "- #{reason}" }) if reasons.any?
      text << "" << "Not complete, so not counted: #{(records - complete).map(&:name).join(', ')}." if records.size > complete.size
      text.join("\n")
    end

    def tally(complete, key) = "#{complete.count { |record| record.dig("#{key}.answer") == 'yes' }} of #{complete.size} records say yes."

    def reasons(complete)
      found = complete.flat_map do |record|
        [ ("#{record.name} has a false pass" if record.findings.any? { |finding| finding["kind"] == "false_pass" }),
          ("#{record.name} led to a fix that no later release has tried" if record.equal?(complete.last) && record.findings.any? { |finding| finding["material_fix"] }),
          ("#{record.name} has no result from the real staging" unless record.dig("staging.kind") == "real"),
          ("#{record.name} wasn't compared with every CI result" if EVIDENCE.any? { |key| record.dig("evidence.#{key}.result") == "not_run" }) ].compact
      end
      %w[resume_check stale_check].each { |key| found << "No release has a passed #{key}" if complete.none? { |record| record.dig("#{key}.result") == "passed" } }
      lines = complete.flat_map { |record| record.data["release"].values }.map { |version| version[/\A\d+\.\d+/] }.uniq
      found << "All upgrades are within Mastodon #{lines.first}, so they may be too similar" if lines.one?
      found
    end
  end
end

exit NewsmastUpgrade::TrialScorecard.run(ARGV) if $PROGRAM_NAME == __FILE__
