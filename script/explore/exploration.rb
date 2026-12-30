#!/usr/bin/env ruby
# frozen_string_literal: true

# The results of exploring an upgraded Mastodon in a browser.
#
#   ruby script/explore/exploration.rb form --to 4.7.10 --out DIR
#   ruby script/explore/exploration.rb check --out DIR
#
# form writes DIR/exploration.yml with every mission of missions.yml to fill in,
# and keeps one that is there. check reads it with DIR/server.log, and exits 0
# when the exploration is complete and nothing is left to decide, 1 when
# something is missing or open, 2 on bad usage.

require "date"
require "optparse"
require "yaml"

class Exploration
  MISSIONS = YAML.safe_load_file(File.join(__dir__, "missions.yml")).fetch("missions").freeze
  VERDICTS = %w[passed problem not_explored].freeze
  CAUSES = %w[gem mastodon tools].freeze
  STATUSES = %w[fixed accepted open].freeze
  # Only problems: Mastodon logs each 404 as a handled error, for example.
  LOG_PROBLEMS = [ /Completed 5\d\d .*/, /\b(?!ActionController::RoutingError)[A-Z][\w:]*(?:Error|Exception) - .*/, /class=\S+ .*: fail\b/, /\bFATAL\b.*/ ].freeze

  def self.form(version)
    <<~YAML + MISSIONS.map { |mission| mission_form(mission) }.join
      # What was found when exploring Mastodon #{version} with the gem in a browser.
      # How to fill it in: docs/internal/mastodon-upgrade/ai-exploration.md
      mastodon: "#{version}"
      explored_on: ""
      explored_by: ""

      # One entry for each problem:
      #   - title: what goes wrong, for whom
      #     mission: composer
      #     cause: gem, mastodon or tools
      #     status: fixed, accepted or open
      #     test: spec/browser/composer_spec.rb   # when fixed
      #     accepted_by: a person                 # when accepted
      findings: []

      # Problems in server.log that are explained:
      #   - pattern: text in the line
      #     reason: why it is no problem, or which finding it is
      known_log_problems: []

      missions:
    YAML
  end

  def self.mission_form(mission)
    steps = mission.fetch("try").map { |step| "  #   #{step}\n" }.join
    <<~YAML.gsub(/^(?=.)/, "  ").sub("  STEPS\n", steps)
      # #{mission.fetch('goal')}:
      STEPS
      - id: #{mission.fetch('id')}
        verdict: ""        # passed, problem or not_explored
        tried: ""          # what you did and saw
        not_tried: ""      # what is left out, and why
        screenshots: []    # files in this directory
    YAML
  end

  # dir: where the screenshots and server.log are. Without it only the
  # report itself is checked.
  def initialize(report, dir: nil)
    @report = report.is_a?(Hash) ? report : {}
    @dir = dir
  end

  # What is missing from the exploration.
  def gaps
    about_gaps + mission_gaps + finding_gaps + log_gaps
  end

  # What a person has to decide.
  def open_findings
    findings.select { |finding| finding["status"] == "open" }.map { |finding| finding["title"] }
  end

  private

  def findings = list("findings")
  def missions = list("missions")
  def list(name) = Array(@report[name]).grep(Hash)
  def blank?(value) = value.to_s.strip.empty?

  def about_gaps
    %w[mastodon explored_on explored_by].select { |key| blank?(@report[key]) }.map { |key| "#{key} is empty" }
  end

  def mission_gaps
    ids = MISSIONS.map { |mission| mission.fetch("id") }
    unknown = missions.map { |mission| mission["id"] } - ids
    unknown.map { |id| "#{id}: no such mission" } + ids.flat_map do |id|
      entries = missions.select { |mission| mission["id"] == id }
      next [ "#{id}: #{entries.empty? ? 'missing' : 'there more than once'}" ] unless entries.one?

      gaps_of(entries.first).map { |gap| "#{id}: #{gap}" }
    end
  end

  def gaps_of(mission)
    verdict = mission["verdict"]
    return [ "the verdict must be one of #{VERDICTS.join(', ')}" ] unless VERDICTS.include?(verdict)
    return (blank?(mission["not_tried"]) ? [ "say in not_tried why it was not explored" ] : []) if verdict == "not_explored"

    gaps = []
    gaps << "say in tried what you did and saw" if blank?(mission["tried"])
    gaps << "a problem needs a finding" if verdict == "problem" && findings.none? { |finding| finding["mission"] == mission["id"] }
    gaps + screenshot_gaps(Array(mission["screenshots"]))
  end

  def screenshot_gaps(names)
    return [ "no screenshot" ] if names.empty?
    return [] unless @dir

    names.reject { |name| File.basename(name.to_s) == name && File.size?(File.join(@dir, name)) }
         .map { |name| "no screenshot #{name} in #{@dir}" }
  end

  def finding_gaps
    findings.each_with_index.flat_map do |finding, index|
      gaps = []
      gaps << "no title" if blank?(finding["title"])
      gaps << "no such mission" if MISSIONS.none? { |mission| mission.fetch("id") == finding["mission"] }
      gaps << "the cause must be one of #{CAUSES.join(', ')}" unless CAUSES.include?(finding["cause"])
      gaps << "the status must be one of #{STATUSES.join(', ')}" unless STATUSES.include?(finding["status"])
      gaps << "a fix needs a test" if finding["status"] == "fixed" && blank?(finding["test"])
      gaps << "say in accepted_by who accepted it" if finding["status"] == "accepted" && blank?(finding["accepted_by"])
      gaps.map { |gap| "finding #{index + 1} (#{finding['title']}): #{gap}" }
    end
  end

  def log_gaps
    return [] unless @dir

    path = File.join(@dir, "server.log")
    return [ "no server.log in #{@dir}" ] unless File.size?(path)

    unexplained(path).map { |problem, count| "server.log: #{problem[0, 200]} (#{count} times)" }
  end

  def unexplained(path)
    known = list("known_log_problems").reject { |entry| blank?(entry["pattern"]) || blank?(entry["reason"]) }
                                      .map { |entry| entry["pattern"] }
    File.foreach(path, encoding: "UTF-8").filter_map do |line|
      line = line.scrub.gsub(/\e\[[\d;]*m/, "")
      problem = LOG_PROBLEMS.filter_map { |pattern| line[pattern] }.first
      # The time that a request took, so that the same problem counts once.
      problem&.sub(/ in \d+ms.*/, "") if known.none? { |pattern| line.include?(pattern) }
    end.tally
  end
end

if $PROGRAM_NAME == __FILE__
  options = {}
  parser = OptionParser.new do |o|
    o.banner = "Usage: exploration.rb form --to VERSION --out DIR | check --out DIR"
    o.on("--to VERSION") { |v| options[:to] = v.delete_prefix("v") }
    o.on("--out DIR") { |v| options[:out] = v }
  end
  begin
    command, *rest = parser.parse(ARGV)
  rescue OptionParser::ParseError => e
    abort_with = e.message
  end
  usable = abort_with.nil? && rest.empty? && options[:out] && (command == "check" || (command == "form" && options[:to]))
  unless usable
    warn [ abort_with, parser.banner ].compact.join("\n")
    exit 2
  end

  path = File.join(options[:out], "exploration.yml")
  if command == "form"
    if File.exist?(path)
      puts "Kept #{path}"
    else
      File.write(path, Exploration.form(options[:to]))
      puts "Fill in #{path}"
    end
    exit
  end

  begin
    exploration = Exploration.new(YAML.safe_load_file(path, permitted_classes: [ Date ]), dir: options[:out])
  rescue Errno::ENOENT, Psych::Exception => e
    warn "Cannot read the report: #{e.message}"
    exit 1
  end
  exploration.gaps.each { |gap| puts "MISSING  #{gap}" }
  exploration.open_findings.each { |title| puts "DECIDE   #{title}" }
  complete = exploration.gaps.empty? && exploration.open_findings.empty?
  puts complete ? "The exploration is complete." : "The exploration is not complete."
  exit(complete ? 0 : 1)
end
