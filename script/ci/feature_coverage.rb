# frozen_string_literal: true

# Compares what the registry (feature_registry.rb) expects with what the suites
# reported (feature_evidence.rb). A test counts only when a report says that it
# ran: that its file or its text exists proves nothing.
#
# Standard library only.

require_relative "feature_evidence"
require_relative "feature_registry"

module FeatureCoverage
  # Worst first. A scenario or an override has the worst status of its tests.
  ORDER = %w[failed missing not_run ambiguous unaccepted skipped passed].freeze
  MEANING = {
    "missing" => "is missing from the report", "not_run" => "has no report", "ambiguous" => "is in the report more than once",
    "skipped" => "was skipped", "failed" => "failed"
  }.freeze
  # Statuses that a finding about the whole report already explains.
  EXPLAINED = %w[passed not_run unaccepted].freeze
  # What a feature's `covers` can name, and what config/override_tests.yml does.
  KINDS = %w[routes services workers flags overrides modules].freeze

  module_function

  # One row for each case in each environment it is expected in.
  # evidence: from FeatureEvidence.load.
  def results(registry, evidence, run)
    registry.cases.flat_map do |entry|
      feature = registry.scenarios.fetch(entry["scenario"])["feature"]
      entry["environments"].map do |name|
        environment = evidence[[ entry["suite"], name ]]
        found = matches(environment, entry)
        status = found.nil? ? "not_run" : { 0 => "missing", 1 => found.first&.status }.fetch(found.size, "ambiguous")
        status = accepted(status, environment)
        { "feature" => feature, "scenario" => entry["scenario"], "case" => entry["id"], "suite" => entry["suite"], "environment" => name,
          "file" => entry["file"], "name" => entry["name"], "status" => status, "seconds" => (found.first.seconds if found&.size == 1),
          "flags" => entry["flags"] || {} }.merge(source(environment, run))
      end
    end
  end

  # A pass counts only in a report without problems.
  def accepted(status, environment) = status == "passed" && environment.problems.any? ? "unaccepted" : status

  def matches(environment, entry)
    environment&.observations&.select { |seen| seen.name == entry["name"] && (seen.file.nil? || seen.file == entry["file"]) }
  end

  def source(environment, run)
    return { "run_id" => run["id"] } unless environment

    revision = environment.revision
    { "services" => environment.services }.merge(revision.except("features"))
                                          .merge(revision["features"] ? { "observed_features" => revision["features"] } : {})
                                          .merge("run_id" => run["id"], "attempt" => environment.job["attempt"], "job" => environment.job["name"], "job_url" => environment.job["url"])
  end

  # A scenario passed when every case passed in every environment and no suite
  # has a gap. An expired gap is still a gap: #findings names it.
  def scenarios(registry, results, today: Date.today)
    rows = results.group_by { |row| row["scenario"] }
    gaps = registry.gaps(today: today).group_by { |gap| gap["scenario"] }
    registry.scenarios.map do |id, scenario|
      statuses = rows.fetch(id, []).map { |row| row["status"] }
      open = gaps.fetch(id, []).map { |gap| gap["suite"] }
      status =
        if statuses.include?("failed") then "failed"
        elsif statuses.any? { |value| value != "passed" } then "incomplete"
        elsif open.any? then "gap"
        elsif statuses.empty? then "incomplete"
        else "passed"
        end
      { "feature" => scenario["feature"], "scenario" => id, "criticality" => scenario["criticality"], "expected" => scenario["expected"], "status" => status,
        "cases" => statuses.size, "passed" => statuses.count("passed"), "gaps" => open }
    end
  end

  # The tests that config/override_tests.yml names for each change of Mastodon.
  def overrides(registry, evidence)
    registry.overrides.map do |id, override|
      tests = FeatureRegistry.tests(override).map { |file, name| override_test(registry, evidence, file, name) }
      { "override" => id, "scenarios" => Array(override["scenarios"]), "status" => worst(tests.map { |test| test["status"] }), "tests" => tests }
    end
  end

  def override_test(registry, evidence, file, name)
    suite = host_suite(registry, file)
    reports = registry.environments(suite).map { |environment| evidence[[ suite, environment ]] }
    found = reports.map { |report| (report&.observations || []).select { |entry| entry.file == file && named?(entry.name, name) } }
    statuses = reports.zip(found).flat_map do |report, entries|
      next [ "not_run" ] if report&.observations.nil?

      entries.empty? ? [ "missing" ] : entries.map { |entry| accepted(entry.status, report) }
    end
    { "suite" => suite, "file" => file, "name" => name, "status" => worst(statuses), "examples" => found.sum(&:size) }
  end

  # Overrides only exist in Mastodon, so the standalone suite can't test them.
  def host_suite(registry, file)
    registry.suites.keys.find do |suite|
      config = registry.suites[suite]
      !config["standalone"] && Array(config["files"]).any? { |pattern| File.fnmatch?(pattern, file, File::FNM_PATHNAME | File::FNM_EXTGLOB) }
    end
  end

  # The text of an example is the end of its full description. One defined in a
  # loop has a variable part, which the list has as in the source: #{name}
  def named?(description, text)
    return true if text == "all"

    pattern = text.split(/(\#\{[^}]*\})/).map { |part| part.start_with?("\#{") ? ".+" : Regexp.escape(part) }.join
    description.to_s.match?(/(?:\A| )#{pattern}\z/)
  end

  # nil without any status. One that isn't in ORDER is as bad as a failure.
  def worst(statuses) = statuses.min_by { |status| ORDER.index(status) || 0 } || "missing"

  # found: { kind => [{ "name" => ... }] }, nil for a kind that wasn't looked at.
  def inventory(registry, found)
    KINDS.to_h do |kind|
      entries = found[kind]
      next [ kind, nil ] unless entries

      names = entries.map { |entry| entry["name"] }.uniq
      summary = { "total" => names.size, "unclassified" => (names - covered(registry, kind)).sort, "unknown" => (registry.covered(kind).keys - names).sort }
      summary["not_applied"] = found["declared"] && not_applied(registry, found["declared"]) if kind == "overrides"
      [ kind, summary ]
    end
  end

  # The changed classes that the tested Mastodon doesn't have, or has without the
  # change. One with `applies_when` in config/override_tests.yml depends on
  # something that this Mastodon doesn't have.
  def not_applied(registry, declared)
    applied = declared.select { |entry| entry["state"] == "applied" }.map { |entry| entry["name"] }
    classes = registry.overrides.keys.select { |name| name.include?(" < ") }
    (classes | declared.map { |entry| entry["name"] }).reject { |name| applied.include?(name) || registry.overrides.dig(name, "applies_when") }.sort
  end

  # An override belongs to the scenarios it names in config/override_tests.yml.
  # A module that a booted Mastodon has, but that isn't in that list, belongs to
  # a feature instead.
  def covered(registry, kind)
    named = registry.overrides.select { |_, override| Array(override["scenarios"]).any? }.keys
    case kind
    when "overrides" then named
    when "modules" then named + registry.covered(kind).keys
    else registry.covered(kind).keys
    end
  end

  # The examples that a suite skipped and no other one passed: [[file, name]].
  # excused: those with a reviewed exception, in the same form. Nothing is said
  # about reports with problems, which are findings of their own.
  def skipped_everywhere(registry, evidence, excused = [])
    reports = evidence.select { |(suite, _), _| registry.suites.dig(suite, "format") == "rspec" }.values
    return [] if reports.any? { |report| report.observations.nil? || report.problems.any? }

    skipped, passed = reports.map do |report|
      groups = %w[skipped passed].map { |status| report.observations.select { |seen| seen.status == status }.map { |seen| [ seen.file, seen.name ] } }
      [ groups[0], groups[1] - groups[0] ]
    end.transpose.map { |lists| lists.flatten(1).uniq }
    Array(skipped) - Array(passed) - excused
  end

  # The changes that aren't in effect, and whose own entry in
  # config/override_tests.yml accepts that for now.
  def tracked(registry, inventory, today: Date.today)
    ((inventory["overrides"] || {})["not_applied"] || []).select do |name|
      expires = registry.overrides.dig(name, "not_in_effect", "expires")
      expires.is_a?(Date) && expires >= today
    end
  end

  SOON = 30

  # What to look at before it blocks.
  def notices(registry, inventory, today: Date.today)
    known = tracked(registry, inventory, today: today).map { |name| "#{not_in_effect(name)}. That is accepted until #{registry.overrides.dig(name, 'not_in_effect', 'expires')}" }
    absent = (inventory["overrides"] || {})["not_applied"]
    fixed = absent ? registry.overrides.select { |_, entry| entry["not_in_effect"] }.keys - absent : []
    soon = registry.gaps(today: today).reject { |gap| gap["expired"] }.select { |gap| gap["expires"] <= (today + SOON).iso8601 }
    known + fixed.map { |name| "#{name} is in effect now: take out its not_in_effect" } +
      soon.map { |gap| "#{gap['scenario']}: the gap of #{gap['suite']} expires on #{gap['expires']}, and blocks from the next day" }
  end

  def not_in_effect(name) = "#{name} is declared, but not in effect in the tested Mastodon"

  # What the required check rejects. changes: the unexplained ones. skipped: from
  # .skipped_everywhere.
  def findings(registry, evidence, results:, overrides:, inventory:, changes:, skipped: [], today: Date.today)
    known = tracked(registry, inventory, today: today)
    environments = evidence.values.flat_map(&:problems).uniq
    cases = results.reject { |row| EXPLAINED.include?(row["status"]) }
                   .map { |row| "#{row['case']} (#{row['suite']}, #{row['environment']}) #{MEANING.fetch(row['status'], "is #{row['status']}")}: #{[ row['file'], row['name'] ].compact.join(': ')}" }
    tests = overrides.flat_map { |entry| entry["tests"].map { |test| [ entry["override"], test ] } }
                     .reject { |_, test| EXPLAINED.include?(test["status"]) }
                     .map { |override, test| "#{override}: #{test['file']}: #{test['name']} #{MEANING.fetch(test['status'], "is #{test['status']}")}" }
    kinds = inventory.flat_map do |kind, found|
      next [ "The inventory of #{kind} is missing" ] if found.nil?

      [ ("#{kind}: no feature covers #{found['unclassified'].join(', ')}" if found["unclassified"].any?),
        ("#{kind}: a feature covers #{found['unknown'].join(', ')}, which doesn't exist" if found["unknown"].any?),
        ("The inventory of the tested Mastodon doesn't say which changes are in effect" if found.key?("not_applied") && found["not_applied"].nil?),
        *found["not_applied"]&.-(known)&.map { |name| not_in_effect(name) } ].compact
    end
    expired = registry.gaps(today: today).select { |gap| gap["expired"] }.map { |gap| "#{gap['scenario']}: the gap of #{gap['suite']} expired on #{gap['expires']}" }
    environments + cases + tests + skipped.map { |file, name| "#{file}: #{name} is skipped in every suite that has it" } + kinds + expired + changes.map { |change| weaker(change) }
  end

  def weaker(change)
    case change.change
    when "exemption" then "#{change.id}: a critical scenario can't get a gap (#{change.detail}). It needs a test"
    when "explanation" then "#{change.id}: #{change.detail} from #{FeatureRegistry::CHANGES}, which keeps old entries"
    else "#{change.id}: #{change.change} changed without an explanation in #{FeatureRegistry::CHANGES}: #{change.detail}"
    end
  end
end
