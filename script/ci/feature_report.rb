# frozen_string_literal: true

# Reports which features the suites of a CI run have shown to work, from the
# registry in config/features and the run's artifacts. See docs/ci/features.md.
#
#   ruby script/ci/feature_report.rb --evidence DIR --output DIR \
#     [--jobs jobs.json] [--base COMMIT] [--today DATE]
#
# --evidence has one directory per artifact, as actions/download-artifact makes
# them. --jobs is the list of the run's jobs from GitHub's API, for the links.
# --base is the commit that the pull request starts from: its registry is read
# from Git, so the pull request can't change what it is compared with.
#
# Writes feature-results.json and feature-report.md, and the page to the job's
# summary. A missing, skipped or failed test is a finding, not a failure of this
# script: script/ci/check_feature_coverage.rb decides about the findings.
#
# Exit status: 0 the report is written, 2 a wrong call or an unreadable registry.

require "fileutils"
require "json"
require "open3"
require "optparse"
require_relative "check_feature_coverage"
require_relative "check_spec_results"
require_relative "feature_coverage"
require_relative "feature_inventory"

module FeatureReport
  POLICY = "config/upgrade_policy.yml"
  HOST_INVENTORY = "spec-evidence-host/inventory.json"

  module_function

  def run(argv, env: ENV, out: $stdout)
    options = parse(argv)
    root = options[:root]
    registry = FeatureRegistry.new(files(root))
    report = build(registry, options, env)
    page = CheckSpecResults.redact(markdown(report), env)

    FileUtils.mkdir_p(options[:output])
    File.write(File.join(options[:output], "feature-results.json"), CheckSpecResults.redact("#{JSON.pretty_generate(report)}\n", env))
    File.write(File.join(options[:output], "feature-report.md"), page)
    File.write(env["GITHUB_STEP_SUMMARY"], page, mode: "a") unless env["GITHUB_STEP_SUMMARY"].to_s.empty?
    out.puts headline(report)
    report["findings"].each { |finding| out.puts CheckSpecResults.redact("- #{finding}", env) }
    0
  rescue OptionParser::ParseError, FeatureRegistry::Error, Date::Error => e
    out.puts "::error::#{e.message}"
    2
  end

  def parse(argv)
    options = { root: FeatureInventory::ROOT, today: Date.today }
    OptionParser.new do |o|
      o.on("--evidence DIR") { |value| options[:evidence] = value }
      o.on("--output DIR") { |value| options[:output] = value }
      o.on("--jobs PATH") { |value| options[:jobs] = value }
      o.on("--base COMMIT", /\A\h{40}\z/) { |value| options[:base] = value }
      o.on("--today DATE") { |value| options[:today] = Date.iso8601(value) }
      o.on("--root DIR") { |value| options[:root] = value }
    end.parse!(argv)
    %i[evidence output].each { |name| raise OptionParser::MissingArgument, "--#{name}" unless options[name] }
    options
  end

  def files(root)
    paths = Dir.glob("#{FeatureRegistry::FEATURES}*.yml", base: root) + FeatureRegistry::FILES.select { |path| File.file?(File.join(root, path)) }
    paths.to_h { |path| [ path, File.read(File.join(root, path), encoding: "UTF-8") ] }
  end

  def build(registry, options, env)
    run = run_facts(env)
    jobs = jobs(options[:jobs])
    evidence = FeatureEvidence.load(registry.suites, dir: options[:evidence], run: run, jobs: jobs)
    results = FeatureCoverage.results(registry, evidence, run)
    overrides = FeatureCoverage.overrides(registry, evidence)
    discovered = FeatureInventory.from_files(options[:root]).merge(host_inventory(options[:evidence]))
    inventory = FeatureCoverage.inventory(registry, discovered)
    baseline, changes = compare(registry, options)
    skipped = FeatureCoverage.skipped_everywhere(registry, evidence, excused(options[:root]))
    findings = registry.problems(today: options[:today]) +
               FeatureCoverage.findings(registry, evidence, results: results, overrides: overrides, inventory: inventory, changes: changes, skipped: skipped, today: options[:today])
    notices = FeatureCoverage.notices(registry, inventory, today: options[:today]) +
              FeatureEvidence.retried(jobs).map { |entry| "#{entry['job']} didn't pass in attempt #{entry['failed'].join(', ')}, but did in attempt #{entry['passed']}. Find out why: #{entry['url']}" }
    findings << "The list of the run's jobs is missing, so an artifact of an earlier attempt would not be noticed" if options[:jobs] && jobs.empty?
    findings << "The registry of the base can't be read" if baseline&.fetch("note", nil) == UNREADABLE

    { "schema_version" => 1, "run" => run, "findings" => findings, "notices" => notices, "scenarios" => FeatureCoverage.scenarios(registry, results, today: options[:today]),
      "results" => results, "gaps" => registry.gaps(today: options[:today]), "overrides" => overrides, "inventory" => inventory,
      "discovered" => discovered.slice("routes", "modules", "declared"), "baseline" => baseline }
  end

  # The skipped examples that the maintainers accepted. check_spec_results.rb
  # rejects an exception that has expired.
  def excused(root)
    path = File.join(root, POLICY)
    policy = File.file?(path) ? YAML.safe_load_file(path, permitted_classes: [ Date ]) : {}
    Array(policy.dig("suites", "host", "pending_exceptions")).map { |entry| entry.values_at("file", "description") }
  end

  # Only what a running Mastodon knows. The rest is read from this repository.
  def host_inventory(dir)
    data = FeatureEvidence.json(File.join(dir, HOST_INVENTORY)) || {}
    data.slice("routes", "modules", "declared").select { |_, list| list.is_a?(Array) && list.all? { |entry| entry.is_a?(Hash) && entry["name"].is_a?(String) } }
  end

  # jobs.json is missing or unusable when GitHub's API didn't answer. The
  # results then link the run instead.
  def jobs(path)
    data = path && JSON.parse(File.read(path, encoding: "UTF-8"))
    data.is_a?(Array) ? data : []
  rescue JSON::ParserError, SystemCallError
    []
  end

  def run_facts(env)
    id = env["GITHUB_RUN_ID"]
    url = "#{env['GITHUB_SERVER_URL']}/#{env['GITHUB_REPOSITORY']}/actions/runs/#{id}" if id
    { "id" => id, "attempt" => env["GITHUB_RUN_ATTEMPT"], "url" => url, "commit" => env["GITHUB_SHA"] }
  end

  UNREADABLE = "the base can't be read"

  # [what the report says about the base, the unexplained changes]
  def compare(registry, options)
    commit = options[:base] or return [ nil, [] ]
    files = base_files(options[:root], commit)
    return [ { "commit" => commit, "changes" => nil, "note" => UNREADABLE }, [] ] if files.nil?
    return [ { "commit" => commit, "changes" => nil, "note" => CheckFeatureCoverage::NO_REGISTRY }, [] ] if files.keys.none? { |path| path.start_with?(FeatureRegistry::FEATURES) }

    base = FeatureRegistry.new(files)
    unexplained = FeatureRegistry.unexplained(base, registry)
    changes = FeatureRegistry.changes(base, registry).map { |change| change.to_h.merge("explained" => !unexplained.include?(change)) }
    [ { "commit" => commit, "changes" => changes, "scenarios" => FeatureRegistry.difference(base, registry) }, unexplained ]
  rescue FeatureRegistry::Error
    [ { "commit" => commit, "changes" => nil, "note" => UNREADABLE }, [] ]
  end

  def base_files(root, commit)
    listed = git(root, "ls-tree", "-r", "--name-only", commit, "--", FeatureRegistry::FEATURES, *FeatureRegistry::FILES) or return
    listed.lines.map(&:chomp).to_h { |path| [ path, git(root, "show", "#{commit}:#{path}").to_s ] }
  end

  def git(root, *command)
    output, _error, status = Open3.capture3("git", "-C", root, *command)
    output.dup.force_encoding("UTF-8") if status.success?
  end

  def headline(report)
    scenarios = report["scenarios"]
    count = ->(status) { scenarios.count { |entry| entry["status"] == status } }
    "#{count.('passed')} of #{scenarios.size} scenarios passed, #{count.('failed')} failed, #{count.('incomplete')} incomplete, #{count.('gap')} with a known gap. " \
      "#{report['findings'].size} findings."
  end

  def markdown(report)
    [ "## Features", "", headline(report), "", *findings_section(report), *notices_section(report), *difference_section(report), *features_section(report), *scenarios_section(report), *results_section(report),
      *gaps_section(report), *overrides_section(report), *inventory_section(report), *baseline_section(report) ].join("\n") << "\n"
  end

  def findings_section(report)
    return [] if report["findings"].empty?

    [ "### Findings", "", *report["findings"].map { |finding| "- #{text(finding)}" }, "" ]
  end

  def notices_section(report)
    report["notices"].empty? ? [] : [ "### To look at, without blocking", "", *report["notices"].map { |notice| "- #{text(notice)}" }, "" ]
  end

  # What this pull request adds, changes and removes.
  def difference_section(report)
    found = report.dig("baseline", "scenarios") || {}
    known = report["scenarios"].to_h { |entry| [ entry["scenario"], entry ] }
    rows = found.flat_map { |kind, ids| ids.map { |id| [ id, kind, known.dig(id, "expected"), known.dig(id, "status") ] } }
    rows.empty? ? [] : [ "### Scenarios of this pull request", "", *table([ "Scenario", "Change", "Expected", "Status" ], rows) ]
  end

  def features_section(report)
    rows = report["scenarios"].group_by { |entry| entry["feature"] }.map do |feature, entries|
      [ feature, entries.first["criticality"], "#{entries.count { |entry| entry['status'] == 'passed' }} of #{entries.size}" ]
    end
    table(%w[Feature Criticality Passed], rows.sort_by { |row| [ FeatureRegistry::CRITICALITY.index(row[1]) || 9, row[0] ] })
  end

  def scenarios_section(report)
    rows = report["scenarios"].map do |entry|
      [ entry["scenario"], entry["expected"], entry["status"], "#{entry['passed']} of #{entry['cases']}", entry["gaps"].join(", ") ]
    end
    details("Scenarios", table([ "Scenario", "Expected", "Status", "Cases passed", "Gaps" ], rows))
  end

  def results_section(report)
    rows = report["results"].map do |row|
      job = row["job_url"] ? "[#{text(row['job'])}](#{row['job_url']})" : text(row["job"])
      [ row["case"], row["suite"], row["environment"], [ row["file"], row["name"] ].compact.join(": "), row["status"], Raw.new(job) ]
    end
    details("Cases", table(%w[Case Suite Environment Test Result Job], rows))
  end

  def gaps_section(report)
    rows = report["gaps"].map { |gap| gap.values_at("scenario", "suite", "reason", "owner", "expires") }
    rows.empty? ? [] : details("Known gaps", table(%w[Scenario Suite Reason Owner Expires], rows))
  end

  def overrides_section(report)
    rows = report["overrides"].map { |entry| [ entry["override"], entry["scenarios"].join(", "), entry["status"], entry["tests"].sum { |test| test["examples"] } ] }
    rows.empty? ? [] : details("Changes of Mastodon", table([ "Change", "Scenarios", "Status", "Examples that ran" ], rows))
  end

  def inventory_section(report)
    rows = report["inventory"].map do |kind, found|
      next [ kind, "not looked at", "", "" ] if found.nil?

      [ kind, found["total"], found["unclassified"].join(", "), found["unknown"].join(", ") ]
    end
    details("Inventory", table([ "Kind", "Found", "Without a feature", "Covered but gone" ], rows))
  end

  def baseline_section(report)
    baseline = report["baseline"] or return []
    heading = "Compared with #{baseline['commit'][0, 12]}"
    return [ "#{heading}: #{baseline['note']}.", "" ] if baseline["changes"].nil?
    return [ "#{heading}: nothing is required less.", "" ] if baseline["changes"].empty?

    [ "### #{heading}", "", *table(%w[ID Change Explained Detail], baseline["changes"].map { |change| [ change["id"], change["change"], change["explained"] ? "yes" : "no", change["detail"] ] }) ]
  end

  # A cell that is Markdown already.
  Raw = Struct.new(:text)

  def table(head, rows)
    [ "| #{head.join(' | ')} |", "|#{' --- |' * head.size}", *rows.map { |row| "| #{row.map { |cell| cell.is_a?(Raw) ? cell.text : text(cell) }.join(' | ')} |" }, "" ]
  end

  def details(title, lines) = [ "<details><summary>#{title}</summary>", "", *lines, "</details>", "" ]

  # GitHub notifies the owner of an @name, and a name can hold HTML.
  def text(value)
    value.to_s.gsub(/\s+/, " ").gsub(/[\\|<>`*_\[\]]/) { |char| { "<" => "&lt;", ">" => "&gt;" }.fetch(char, "\\#{char}") }.gsub("@", "@\u200B")
  end
end

exit FeatureReport.run(ARGV.dup) if $PROGRAM_NAME == __FILE__
