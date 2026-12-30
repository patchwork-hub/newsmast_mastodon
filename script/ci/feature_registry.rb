# frozen_string_literal: true

# The features this gem has to keep working, and the tests that show it.
#
#   config/features/<id>.yml     one feature: its scenarios and their cases
#   config/feature_suites.yml    the suites and environments that cases run in
#   config/feature_changes.yml   why a scenario was weakened or removed
#   config/override_tests.yml, config/upgrade_coverage.yml   refer to scenarios
#
# The format is described in docs/ci/features.md. Pure logic: it takes the
# files' contents, so that the registry of a pull request's base, which the
# pull request can't change, is read in the same way.
#
# Standard library only.

require "date"
require "yaml"

class FeatureRegistry
  class Error < StandardError; end

  FEATURES = "config/features/"
  SUITES = "config/feature_suites.yml"
  CHANGES = "config/feature_changes.yml"
  OVERRIDES = "config/override_tests.yml"
  AREAS = "config/upgrade_coverage.yml"
  FILES = [ SUITES, CHANGES, OVERRIDES, AREAS ].freeze

  # Most important first.
  CRITICALITY = %w[critical high normal].freeze
  CHANGE_KINDS = %w[removed expected suites environments evidence criticality gap covers flags tests].freeze
  # Suites whose results have no file: their names are unique.
  WITHOUT_FILE = %w[node_test smoke verification].freeze
  FORMATS = (%w[rspec vitest] + WITHOUT_FILE).freeze
  SCENARIO_ID = /\A[A-Z][A-Z0-9]*-\d{3}\z/
  KEYS = {
    feature: %w[id title owner criticality covers scenarios],
    covers: %w[routes services workers flags modules],
    scenario: %w[id expected required_suites cases gaps],
    case: %w[id suite file name environments flags],
    gap: %w[suite reason owner expires]
  }.freeze

  Change = Struct.new(:id, :change, :detail) do
    def [](key) = key.is_a?(String) ? super(key.to_sym) : super
    def values_at(*keys) = keys.map { |key| self[key] }
    def to_h = super.transform_keys(&:to_s)
  end

  attr_reader :features, :suites, :overrides, :areas, :explanations

  # files: { path in the repository => content }
  def initialize(files)
    @features = files.select { |path, _| path.start_with?(FEATURES) }.sort.to_h { |path, text| [ File.basename(path, ".yml"), parse(path, text) ] }
    raise Error, "there are no features in #{FEATURES}" if @features.empty?

    @suites = mapping(files, SUITES, "suites")
    @explanations = Array(parse(CHANGES, files[CHANGES] || "changes: []")["changes"])
    manifest = parse(OVERRIDES, files[OVERRIDES] || "{}")
    raise Error, "#{OVERRIDES}: an entry of classes is not a mapping" unless Array(manifest["classes"]).all?(Hash)
    raise Error, "#{OVERRIDES}: not_in_effect is not a mapping" unless Array(manifest["classes"]).filter_map { |entry| entry["not_in_effect"] }.all?(Hash)

    @overrides = Array(manifest["classes"]).to_h { |entry| [ "#{entry['class']} < #{entry['module']}", entry ] }
                                           .merge(mapping(files, OVERRIDES, "files").to_h { |path, tests| [ path, file_entry(tests) ] })
    @areas = mapping(files, AREAS, "areas")
  end

  # Every scenario by ID, with its "feature", "owner" and "criticality".
  def scenarios
    @scenarios ||= features.flat_map { |id, feature| list(feature, "scenarios").map { |entry| entry.merge("feature" => id, "owner" => feature["owner"], "criticality" => feature["criticality"]) } }
                           .to_h { |entry| [ entry["id"], entry ] }
  end

  # Every case, with its "scenario" and the environments it is expected in.
  def cases
    scenarios.values.flat_map do |scenario|
      list(scenario, "cases").map { |entry| entry.merge("scenario" => scenario["id"], "environments" => entry["environments"] || environments(entry["suite"])) }
    end
  end

  def gaps(today: Date.today)
    scenarios.values.flat_map do |scenario|
      list(scenario, "gaps").map do |gap|
        { "scenario" => scenario["id"], "feature" => scenario["feature"], "suite" => gap["suite"], "reason" => gap["reason"],
          "owner" => gap["owner"] || scenario["owner"], "expires" => gap["expires"].to_s, "expired" => gap["expires"].is_a?(Date) && gap["expires"] < today }
      end
    end
  end

  def environments(suite) = list(suites[suite] || {}, "environments").map { |entry| entry["name"] }

  # What the features cover of one kind: { "drafted_statuses#index" => ["drafts"] }
  def covered(kind)
    features.each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |(id, feature), found|
      covers(feature, kind).each { |name| found[name] << id }
    end
  end

  # Mistakes in the registry itself. Nothing here depends on test results.
  def problems(today: Date.today)
    suites.flat_map { |id, suite| suite_problems(id, suite) } + features.flat_map { |id, feature| feature_problems(id, feature) } + duplicates + references + exception_problems + explanation_problems
  end

  # What `head` requires less than `base`, or proves in another way.
  def self.changes(base, head)
    features = base.features.flat_map do |id, old|
      now = head.features[id]
      next [ Change.new(id, "removed", "the feature and its scenarios") ] unless now

      found = []
      ranks = [ old, now ].map { |feature| CRITICALITY.index(feature["criticality"]) || CRITICALITY.size }
      found << Change.new(id, "criticality", "#{old['criticality']} to #{now['criticality']}") if ranks[1] > ranks[0]
      lost = KEYS[:covers].flat_map { |kind| base.covers(old, kind) - head.covers(now, kind) }
      found << Change.new(id, "covers", "no longer covers #{lost.join(', ')}") if lost.any?
      found
    end
    # A feature that is gone with all its scenarios is one change.
    gone = (base.features.keys - head.features.keys).select { |id| base.scenarios.none? { |scenario, old| old["feature"] == id && head.scenarios.key?(scenario) } }
    kept = base.scenarios.reject { |_, scenario| gone.include?(scenario["feature"]) }
    features + kept.flat_map { |id, old| scenario_changes(base, head, id, old) } + suite_changes(base, head) + override_changes(base, head) +
      area_changes(base, head) + explanation_changes(base, head) + gaps_of_new_scenarios(base, head)
  end

  # The IDs of the scenarios that were added, changed in any way, and removed.
  def self.difference(base, head)
    old, now = [ base, head ].map { |registry| registry.scenarios.transform_values { |entry| entry.except("feature", "owner") } }
    { "added" => now.keys - old.keys, "changed" => (old.keys & now.keys).reject { |id| old[id] == now[id] }, "removed" => old.keys - now.keys }
  end

  # The changes without an explanation in config/feature_changes.yml. One that
  # the base has already explained an earlier change.
  def self.unexplained(base, head)
    fresh = (head.explanations - base.explanations).map { |entry| entry.values_at("id", "change") }
    changes(base, head).reject { |change| fresh.include?([ change.id, change.change ]) }
  end

  def self.scenario_changes(base, head, id, old)
    now = head.scenarios[id]
    return [ Change.new(id, "removed", old["expected"]) ] unless now

    found = []
    found << Change.new(id, "expected", "#{old['expected']} -> #{now['expected']}") if old["expected"] != now["expected"]
    ranks = [ old, now ].map { |entry| CRITICALITY.index(entry["criticality"]) || CRITICALITY.size }
    if old["feature"] != now["feature"] && ranks[1] > ranks[0]
      found << Change.new(id, "criticality", "moved from #{old['feature']} (#{old['criticality']}) to #{now['feature']} (#{now['criticality']})")
    end
    suites = Array(old["required_suites"]) - Array(now["required_suites"])
    found << Change.new(id, "suites", "no longer needs #{suites.join(', ')}") if suites.any?
    before = base.list(old, "gaps").to_h { |gap| [ gap["suite"], gap ] }
    kept, added = head.list(now, "gaps").partition { |gap| before.key?(gap["suite"]) }
    later = kept.select { |gap| gap["expires"].to_s > before[gap["suite"]]["expires"].to_s || gap["reason"] != before[gap["suite"]]["reason"] }
    found << Change.new(id, "gap", gap_list(later)) if later.any?
    found << new_gaps(id, added, [ old, now ]) if added.any?

    current = head.cases.to_h { |entry| [ entry["id"], entry ] }
    found + base.cases.select { |entry| entry["scenario"] == id && !suites.include?(entry["suite"]) }.flat_map do |entry|
      case_changes(entry, current[entry["id"]], base.environments(entry["suite"]) - head.environments(entry["suite"]))
    end
  end

  def self.gaps_of_new_scenarios(base, head)
    (head.scenarios.keys - base.scenarios.keys).filter_map do |id|
      gaps = head.list(head.scenarios[id], "gaps")
      new_gaps(id, gaps, [ head.scenarios[id] ]) if gaps.any?
    end
  end

  # What is critical has to be tested. "exemption" isn't one of CHANGE_KINDS, so
  # that no entry can explain it.
  def self.new_gaps(id, gaps, scenarios)
    Change.new(id, scenarios.any? { |entry| entry["criticality"] == "critical" } ? "exemption" : "gap", gap_list(gaps))
  end

  def self.gap_list(gaps) = gaps.map { |gap| "#{gap['suite']} until #{gap['expires']}" }.join(", ")

  # gone: the environments that the whole suite lost, which is a change of the suite.
  def self.case_changes(old, now, gone)
    id = old["id"]
    return [ Change.new(id, "removed", old["name"]) ] unless now

    found = []
    link = %w[suite file name]
    found << Change.new(id, "evidence", "#{old.values_at(*link).compact.join(' ')} -> #{now.values_at(*link).compact.join(' ')}") if old.values_at(*link) != now.values_at(*link)
    lost = old["environments"] - now["environments"] - gone
    found << Change.new(id, "environments", "no longer in #{lost.join(', ')}") if lost.any? && old["suite"] == now["suite"]
    found << Change.new(id, "flags", "#{old['flags']} -> #{now['flags']}") if old["flags"] != now["flags"]
    found
  end

  def self.suite_changes(base, head)
    base.suites.flat_map do |suite, old|
      now = head.suites[suite] || {}
      lost = base.environments(suite) - head.environments(suite)
      found = lost.any? ? [ Change.new(suite, "environments", "no longer runs in #{lost.join(', ')}") ] : []
      next found if now.empty?

      different = %w[format files standalone].reject { |key| old[key] == now[key] }
      later = head.list(now, "environments").to_h { |entry| [ entry["name"], entry ] }
      base.list(old, "environments").each do |entry|
        current = later[entry["name"]] or next
        different.concat(%w[artifact report identity summary job features].reject { |key| entry[key].nil? || entry[key] == current[key] }.map { |key| "#{key} of #{entry['name']}" })
      end
      different.any? ? found << Change.new(suite, "evidence", "another #{different.join(', ')}") : found
    end
  end

  # An override that is gone needs no test. That the list is complete is
  # checked by spec/compatibility/override_tests_spec.rb.
  def self.override_changes(base, head)
    base.overrides.flat_map do |id, old|
      now = head.overrides[id] or next []
      found = []
      found << Change.new(id, "flags", "applies when #{now['applies_when']}") if now["applies_when"] && now["applies_when"] != old["applies_when"]
      areas = Array(old["scenarios"]) - Array(now["scenarios"])
      found << Change.new(id, "covers", "no longer belongs to #{areas.join(', ')}") if areas.any?
      found << Change.new(id, "gap", exception(now)) if longer_exception?(old, now)
      lost = tests(old).reject { |file, text| tests(now).include?([ file, text ]) || tests(now).include?([ file, "all" ]) }
      found << Change.new(id, "tests", "no longer needs #{lost.map { |test| test.join(': ') }.join(', ')}") if lost.any?
      found
    end + (head.overrides.keys - base.overrides.keys).select { |id| longer_exception?({}, head.overrides[id]) }.map { |id| Change.new(id, "gap", exception(head.overrides[id])) }
  end

  # Whether an override may be without effect that had to work, for longer or for
  # another reason than before.
  def self.longer_exception?(old, now)
    before, after = [ old, now ].map { |entry| entry["not_in_effect"] }
    return false if after.nil?

    before.nil? || after["expires"].to_s > before["expires"].to_s || after["reason"] != before["reason"]
  end

  def self.exception(override) = "may be without effect until #{override.dig('not_in_effect', 'expires')}"

  def self.area_changes(base, head)
    base.areas.filter_map do |name, old|
      lost = Array(old["scenarios"]) - Array((head.areas[name] || {})["scenarios"])
      Change.new(name, "covers", "the area no longer needs #{lost.join(', ')}") if lost.any?
    end
  end

  # They are the record of what was agreed, and of the IDs that are used up. Not
  # one of CHANGE_KINDS, so that no other entry can explain it.
  def self.explanation_changes(base, head)
    (base.explanations - head.explanations).grep(Hash).map { |entry| Change.new(entry["id"], "explanation", "the entry about #{entry['change']} is gone") }
  end

  # [[file, "part of the example's name" or "all"]]
  def self.tests(override)
    (override["tests"] || {}).flat_map { |file, names| Array(names).map { |name| [ file, name ] } }
  end

  private_class_method :scenario_changes, :case_changes, :suite_changes, :override_changes, :area_changes, :explanation_changes,
                       :gaps_of_new_scenarios, :new_gaps, :gap_list, :longer_exception?, :exception

  def list(entry, key)
    value = entry[key]
    value.is_a?(Array) ? value.grep(Hash) : []
  end

  # routes: { controller: [actions] } gives "controller#action".
  def covers(feature, kind)
    value = (feature["covers"].is_a?(Hash) ? feature["covers"] : {})[kind]
    return Array(value) unless value.is_a?(Hash)

    value.flat_map { |controller, actions| Array(actions).map { |action| "#{controller}##{action}" } }
  end

  private

  def parse(path, text)
    data = YAML.safe_load(text, permitted_classes: [ Date ])
    raise Error, "#{path} is not a mapping" unless data.is_a?(Hash)

    data
  rescue Psych::Exception => e
    raise Error, "#{path} can't be read: #{e.message.lines.first.strip}"
  end

  def mapping(files, path, key)
    data = parse(path, files[path] || "{}")[key] || {}
    raise Error, "#{path}: #{key} is not a mapping" unless data.is_a?(Hash)

    data.each { |name, entry| raise Error, "#{path}: #{name} is not a mapping" unless entry.is_a?(Hash) }
  end

  # A file of config/override_tests.yml is { spec => names }, and may name its
  # scenarios next to the specs.
  def file_entry(tests)
    { "tests" => tests.reject { |key, _| key == "scenarios" }, "scenarios" => tests["scenarios"] }
  end

  def suite_problems(id, suite)
    found = FORMATS.include?(suite["format"]) ? [] : [ "#{id}: unknown format #{suite['format']}" ]
    found << "#{id}: there are no environments" if environments(id).empty?
    found + list(suite, "environments").select { |entry| entry.values_at("artifact", "report", "job").any? { |value| blank?(value) } }
                                       .map { |entry| "#{id}: #{entry['name']} needs an artifact, a report and a job" }
  end

  # #list leaves these out.
  def odd_entries(label, entry, *keys)
    keys.select { |key| Array(entry[key]).any? { |value| !value.is_a?(Hash) } }.map { |key| "#{label}: an entry of #{key} is not a mapping" }
  end

  def feature_problems(id, feature)
    found = unknown(id, feature, :feature)
    found << "#{id}: id must be #{id}, like its file" unless feature["id"] == id
    found << "#{id}: owner is missing" if blank?(feature["owner"])
    found << "#{id}: criticality must be one of #{CRITICALITY.join(', ')}" unless CRITICALITY.include?(feature["criticality"])
    found.concat(unknown("#{id}: covers", feature["covers"], :covers)) if feature["covers"].is_a?(Hash)
    found.concat(odd_entries(id, feature, "scenarios"))
    entries = list(feature, "scenarios")
    found << "#{id}: there are no scenarios" if entries.empty?
    found + entries.flat_map { |scenario| scenario_problems(scenario) }
  end

  def scenario_problems(scenario)
    id = scenario["id"]
    return [ "#{id.inspect} is not an ID like DRAFT-001" ] unless id.to_s.match?(SCENARIO_ID)

    required = Array(scenario["required_suites"])
    entries = list(scenario, "cases")
    gaps = list(scenario, "gaps")
    found = unknown(id, scenario, :scenario) + odd_entries(id, scenario, "cases", "gaps")
    found << "#{id}: expected is missing" if blank?(scenario["expected"])
    found << "#{id}: required_suites is empty" if required.empty?
    found.concat((required - suites.keys).map { |suite| "#{id}: unknown suite #{suite}" })
    (required & suites.keys).each do |suite|
      found << "#{id}: #{suite} has no case and no gap" if (entries + gaps).none? { |entry| entry["suite"] == suite }
    end
    found + entries.flat_map { |entry| case_problems(id, required, entry) } + gaps.flat_map { |gap| gap_problems(id, required, gap) }
  end

  def case_problems(scenario, required, entry)
    id = entry["id"]
    found = unknown(id, entry, :case)
    found << "#{id} must start with #{scenario}. and end with a number" unless id.to_s.match?(/\A#{scenario}\.\d+\z/)
    found << "#{id}: name is missing" if blank?(entry["name"])
    found << "#{id}: environments is empty" if entry["environments"] == []
    return found << "#{id}: #{entry['suite']} is not a required suite" unless required.include?(entry["suite"])

    suite = suites[entry["suite"]] or return found
    unless WITHOUT_FILE.include?(suite["format"])
      file = entry["file"]
      found << "#{id}: file is missing" if blank?(file)
      fits = Array(suite["files"]).any? { |pattern| File.fnmatch?(pattern, file.to_s, File::FNM_PATHNAME | File::FNM_EXTGLOB) }
      found << "#{id}: #{file} is not a file of #{entry['suite']}" unless blank?(file) || fits
    end
    found + (Array(entry["environments"]) - environments(entry["suite"])).map { |name| "#{id}: #{entry['suite']} has no environment #{name}" }
  end

  def gap_problems(scenario, required, gap)
    label = "#{scenario}: the gap of #{gap['suite']}"
    found = unknown(label, gap, :gap)
    found << "#{label} is for a suite that isn't required" unless required.include?(gap["suite"])
    found << "#{label} needs a reason" if blank?(gap["reason"])
    found << "#{label} needs a date in expires" unless gap["expires"].is_a?(Date)
    found
  end

  def duplicates
    entries = features.values.flat_map { |feature| list(feature, "scenarios") }
    ids = entries.map { |scenario| scenario["id"] } + entries.flat_map { |scenario| list(scenario, "cases") }.map { |entry| entry["id"] }
    ids.compact.tally.select { |_, count| count > 1 }.keys.map { |id| "#{id} is defined more than once" }
  end

  def references
    { OVERRIDES => overrides, AREAS => areas }.flat_map do |path, entries|
      entries.flat_map do |name, entry|
        (Array(entry["scenarios"]) - scenarios.keys).map { |id| "#{path}: #{name}: unknown scenario #{id}" }
      end
    end
  end

  def exception_problems
    overrides.filter_map do |name, entry|
      known = entry["not_in_effect"] or next
      "#{OVERRIDES}: #{name}: not_in_effect needs a reason and a date in expires" if blank?(known["reason"]) || !known["expires"].is_a?(Date)
    end
  end

  def explanation_problems
    explanations.flat_map do |entry|
      entry = {} unless entry.is_a?(Hash)
      unless !blank?(entry["id"]) && CHANGE_KINDS.include?(entry["change"]) && !blank?(entry["reason"])
        next [ "#{CHANGES}: #{entry['id']}: a change needs an id, a change (#{CHANGE_KINDS.join(', ')}) and a reason" ]
      end
      next [] unless entry["change"] == "removed" && known?(entry["id"])

      [ "#{CHANGES}: #{entry['id']} was removed, and an ID must not be used again" ]
    end
  end

  def known?(id) = scenarios.key?(id) || features.key?(id) || cases.any? { |entry| entry["id"] == id }

  def unknown(label, entry, kind) = (entry.keys - KEYS.fetch(kind)).map { |key| "#{label}: unknown key #{key}" }

  def blank?(value) = value.to_s.strip.empty?
end
