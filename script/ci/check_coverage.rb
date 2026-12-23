# frozen_string_literal: true

# The focused regressions and Mastodon's own suite, for the `regressions` and
# `host-core*` jobs of .github/workflows/upgrade-verification.yml.
#
#   ruby script/ci/check_coverage.rb tests --suite engine|upstream [--previous] --to X.Y.Z
#       Prints the spec files to run, one per line. --previous: only those
#       that must fail on the previous Mastodon.
#
#   ruby script/ci/check_coverage.rb regressions --dir DIR --upstream CHECKOUT \
#       --from X.Y.Z --to X.Y.Z --gem-version X.Y.Z.N [--evidence-dir OUT]
#       DIR holds {previous,candidate}/{engine,upstream}/ with results.json,
#       identity.json and exit-code. CHECKOUT is a Mastodon clone with both tags.
#
#   ruby script/ci/check_coverage.rb host-core --dir DIR --to X.Y.Z --gem-version X.Y.Z.N [--evidence-dir OUT]
#       DIR holds one numbered directory per process of run_host_core.rb, and
#       workers.json. Mastodon's browser tests and the gem's must be among them.
#       When several jobs shared the suite, DIR holds one such directory per job.
#
#   ruby script/ci/check_coverage.rb host-core-part (same options)
#       Checks what one of those jobs ran, but not that the suite is complete.
#       The job fails with its tests, so re-running failed jobs repeats them.
#
# Exit status: 0 passed, 1 failed, 2 invalid invocation or configuration, 3
# blocked: tests didn't run, which is not a pass.

require "fileutils"
require "json"
require "optparse"
require "yaml"
require_relative "check_spec_results"
require_relative "run_host_core"
require_relative "../upgrade/coverage_check"
require_relative "../upgrade/impact_matrix"

module CheckCoverage
  ROOT = File.expand_path("../..", __dir__)
  EXIT = { "passed" => 0, "failed" => 1, "blocked" => 3 }.freeze
  COMMANDS = { "tests" => %i[suite to], "regressions" => %i[dir upstream from to gem_version], "host-core" => %i[dir to gem_version],
               "host-core-part" => %i[dir to gem_version] }.freeze
  BROWSER_RUNS = { RunHostCore::BROWSER => "Mastodon's", RunHostCore::GEM_BROWSER => "The gem's" }.freeze
  CONFIG_ERRORS = [ OptionParser::ParseError, CoverageTests::Error, CoverageCheck::PolicyError, ImpactMatrix::Error,
                    Errno::ENOENT, Psych::Exception, Date::Error ].freeze

  module_function

  def run(argv, env: ENV, out: $stdout, root: ROOT)
    command, options = parse(argv)
    config = load_config(root, options)
    return print_tests(config, options, out) if command == "tests"

    result = command == "regressions" ? regressions(config, options, root) : host_core(config, options, part: command == "host-core-part")
    write_evidence(command, options, result, env) if options[:evidence_dir]
    report(command, result, out, env)
    EXIT.fetch(result.verdict)
  rescue *CONFIG_ERRORS => e
    out.puts "::error::#{e.message}"
    2
  end

  def parse(argv)
    options = {}
    command, *rest = OptionParser.new do |o|
      %i[dir upstream from to gem_version evidence_dir].each { |name| o.on("--#{name.to_s.tr('_', '-')} VALUE") { |value| options[name] = value } }
      o.on("--suite SUITE", CoverageTests::SUITES) { |value| options[:suite] = value }
      o.on("--previous") { options[:previous] = true }
      o.on("--today DATE") { |value| options[:today] = Date.iso8601(value) }
    end.parse(argv)
    raise OptionParser::InvalidArgument, "expected #{COMMANDS.keys.join(', ')}" unless COMMANDS.key?(command) && rest.empty?

    missing = COMMANDS.fetch(command).select { |name| options[name].to_s.empty? }
    raise OptionParser::MissingArgument, missing.map { |name| "--#{name.to_s.tr('_', '-')}" }.join(", ") if missing.any?
    %i[from to].each { |name| raise OptionParser::InvalidArgument, "--#{name} #{options[name]}" unless options[name].nil? || options[name].match?(/\A\d+\.\d+\.\d+\z/) }

    [ command, options ]
  end

  def load_config(root, options)
    reviewed = "docs/internal/mastodon-upgrade/reports/impact-#{options[:to]}.yml"
    unless File.file?(File.join(root, reviewed))
      raise CoverageTests::Error, "#{reviewed} is missing: list the release's advisories, fixes and the tests that cover them " \
                                  "(docs/internal/mastodon-upgrade/impact-decisions.example.yml)"
    end
    load = ->(path) { YAML.safe_load_file(File.join(root, path), permitted_classes: [ Date ]) || {} }
    areas = CoverageTests.load_areas(load.call("config/upgrade_coverage.yml"))
    decisions = load.call(reviewed)
    known = CoverageCheck.load_policy(load.call("config/upgrade_policy.yml"))
    tests = CoverageTests.all(areas, decisions)
    CoverageCheck.check_exceptions(known, tests)
    { areas: areas, decisions: decisions, known: known, tests: tests }
  end

  def print_tests(config, options, out)
    tests = config[:tests].select { |test| test.suite == options[:suite] && (!options[:previous] || test.fails_with) }
    out.puts tests.map(&:file).uniq.sort
    0
  end

  def regressions(config, options, root)
    versions = { "previous" => options[:from], "candidate" => options[:to] }
    runs = versions.to_h do |side, _version|
      [ side, CoverageTests::SUITES.to_h { |suite| [ suite, read_run(File.join(options[:dir], side, suite)) ] } ]
    end
    needed = { "previous" => config[:tests].select(&:fails_with), "candidate" => config[:tests] }
    findings = versions.flat_map do |side, version|
      needed[side].map(&:suite).uniq.flat_map do |suite|
        CoverageCheck.usable("Mastodon #{version}", suite, runs[side][suite], mastodon_version: version, gem_version: options[:gem_version])
      end
    end
    # Results of the wrong versions, or of a broken run, prove nothing.
    return Verification::Result.new(findings, [], base_summary(options, runs)) if findings.any?

    previous_findings, outcomes = CoverageCheck.previous(config[:tests], runs["previous"])
    findings.concat(previous_findings)
    CoverageTests::SUITES.each do |suite|
      failed, = CoverageCheck.failures("Mastodon #{options[:to]}", suite, runs["candidate"][suite], known: config[:known], today: options[:today] || Date.today)
      findings.concat(failed)
    end
    matrix = ImpactMatrix.build(upstream: ImpactMatrix::Upstream.new(options[:upstream]), from: options[:from], to: options[:to], gem_root: root,
                                decisions: config[:decisions], areas: config[:areas], excused: config[:known],
                                evidence: runs["candidate"].transform_values(&:report))
    findings.concat(matrix_findings(matrix))
    Verification::Result.new(findings, [], base_summary(options, runs).merge("previous" => outcomes, "matrix" => matrix))
  end

  # Every row needs tests that ran, or a reviewed note that an advisory or fix
  # doesn't apply. A verdict decided by hand is not evidence.
  def matrix_findings(matrix)
    matrix["rows"].filter_map do |row|
      if row["verdict"] != "compatible"
        Verification.failed("Unresolved coverage row #{row['id']} (#{row['verdict']}): #{row['evidence']}")
      elsif row["decision"] && !row["tested"]
        Verification.failed("Coverage row #{row['id']} was decided by hand without tests. List tests that ran for it.")
      end
    end
  end

  def host_core(config, options, part: false)
    workers, findings = read_workers(options[:dir], part: part)
    if workers.empty?
      return Verification::Result.new([ Verification.blocked("Mastodon's own suite did not run") ], [], base_summary(options, {}))
    end

    notices = []
    runs = workers.to_h { |worker| [ worker["name"], worker["dir"] ? read_run(File.join(worker["dir"], worker["name"])) : nil ] }
    runs.each do |name, run|
      findings.concat(CoverageCheck.usable("Process #{name}", "upstream", run, mastodon_version: options[:to], gem_version: options[:gem_version]))
    end
    browser, specs = workers.partition { |worker| BROWSER_RUNS.key?(worker["name"]) }
    findings << Verification.blocked("Mastodon's own specs did not run") if specs.empty? && !part
    findings.concat(browser_findings(workers, runs, only: (browser.map { |worker| worker["name"] } if part)))
    merged = CoverageCheck::Run.new(report: { "examples" => runs.values.flat_map { |run| Array(run&.report&.fetch("examples", nil)) } })
    failed, unused, excused = CoverageCheck.failures("Mastodon #{options[:to]}", "upstream", merged, known: config[:known],
                                                                                                     today: options[:today] || Date.today, complete: findings.empty? && !part)
    findings.concat(failed)
    notices.concat(unused)
    summary = base_summary(options, "candidate" => { "upstream" => merged })
    summary.merge!("processes" => runs.size, "spec_files" => workers.flat_map { |worker| worker["files"] }.uniq.size, "known_failures" => excused)
    Verification::Result.new(findings, notices, summary)
  end

  # The processes of the job in dir, or of every job with a directory in it.
  # "dir" is where a process left its results, nil when no job says it ran it.
  def read_workers(dir, part: false)
    lists = [ dir, *Dir.children(dir).sort.map { |name| File.join(dir, name) } ].filter_map do |path|
      list = CheckSpecResults.read_json(File.join(path, "workers.json"))
      list.map { |worker| worker.merge("dir" => (path unless worker["elsewhere"])) } if list.is_a?(Array)
    end
    lists = lists.first(1).map { |list| list.select { |worker| worker["dir"] } } if part

    findings = []
    workers = lists.flatten(1).group_by { |worker| worker["name"] }.map do |name, entries|
      findings << Verification.failed("The jobs disagree about the files of process #{name}") if entries.map { |entry| entry["files"] }.uniq.size > 1
      entries.find { |entry| entry["dir"] } || entries.first
    end
    [ workers, findings ]
  rescue Errno::ENOENT
    [ [], [] ]
  end

  # Mastodon leaves these tests out by default, so that they ran has to be shown:
  # each file needs an example that wasn't skipped. None of the gem's may be.
  # only: the runs to check, for a job that has just one of them.
  def browser_findings(workers, runs, only: nil)
    BROWSER_RUNS.slice(*(only || BROWSER_RUNS.keys)).flat_map do |name, whose|
      worker = workers.find { |entry| entry["name"] == name }
      next [ Verification.blocked("#{whose} browser tests did not run") ] unless worker

      pending, ran = Array(runs.fetch(name)&.report&.fetch("examples", nil)).partition { |example| example["status"] == "pending" }
      missing = worker["files"] - ran.map { |example| CoverageCheck.path(example) }
      findings = missing.any? ? [ Verification.blocked("No browser test ran in #{missing.join(', ')}") ] : []
      pending = [] unless name == RunHostCore::GEM_BROWSER
      findings + pending.map { |example| Verification.blocked("The browser test #{example['full_description'].inspect} was skipped") }
    end
  end

  def read_run(dir)
    code = File.join(dir, "exit-code")
    CoverageCheck::Run.new(report: CheckSpecResults.read_json(File.join(dir, "results.json")),
                           identity: CheckSpecResults.read_json(File.join(dir, "identity.json")),
                           exit_code: File.file?(code) ? Integer(File.read(code).strip, exception: false) : nil)
  end

  def base_summary(options, runs)
    { "from" => options[:from], "identity" => { "mastodon_version" => options[:to], "gem_version" => options[:gem_version] },
      "counts" => runs.transform_values { |suites| suites.transform_values { |run| CoverageCheck.counts(run) } } }.compact
  end

  def write_evidence(command, options, result, env)
    target = options[:evidence_dir]
    FileUtils.mkdir_p(target)
    write = lambda do |name, text|
      FileUtils.mkdir_p(File.dirname(File.join(target, name)))
      File.write(File.join(target, name), CheckSpecResults.redact(text, env))
    end
    summary = { "check" => command, "verdict" => result.verdict, "findings" => result.findings.map(&:to_h), "notices" => result.notices }.merge(result.summary)
    write.call("summary.json", "#{JSON.pretty_generate(summary)}\n")
    write.call("impact.md", ImpactMatrix.markdown(result.summary["matrix"])) if result.summary["matrix"]
    Dir.glob("**/{*.json,*.log,exit-code}", base: options[:dir]).each do |name|
      # Not the summary of a part next to this one.
      next if name == "summary.json"

      write.call(name, File.read(File.join(options[:dir], name), encoding: "UTF-8").scrub)
    end
  end

  def report(command, result, out, env)
    headline = "#{command == 'regressions' ? 'Focused regressions' : "Mastodon's own suite"}: #{result.verdict}"
    lines = result.findings.map { |finding| "#{finding.status}: #{finding.message}".tr("\n", " ") }
    result.notices.each { |notice| out.puts "::notice::#{notice}" }
    annotations(lines).each { |text| out.puts "::error::#{text.gsub('%', '%25').gsub("\n", '%0A')}" }
    lines.each { |line| out.puts line }
    outcomes = Array(result.summary["previous"]).map { |entry| "Previous Mastodon: #{entry['test']}: #{entry['outcome']}" }
    out.puts outcomes
    out.puts JSON.generate(result.summary["counts"]), headline

    path = env["GITHUB_STEP_SUMMARY"]
    return if path.to_s.empty?

    text = "### #{headline}\n\n#{(lines + outcomes).map { |line| "- #{line}\n" }.join}\n"
    text << ImpactMatrix.markdown(result.summary["matrix"]) if result.summary["matrix"]
    File.write(path, text, mode: "a")
  end

  # GitHub keeps ten error annotations of a step, with 4 KB of text each, so
  # share them between the lines. The log has every line in full.
  def annotations(lines, size: 3500, count: 9)
    lines.map { |line| line.length > 260 ? "#{line[0, 260]}..." : line }.each_with_object([]) do |line, texts|
      if texts.any? && texts.last.bytesize + line.bytesize < size then texts.last << "\n" << line
      else texts << +line
      end
    end.first(count)
  end
end

exit CheckCoverage.run(ARGV.dup) if $PROGRAM_NAME == __FILE__
