# frozen_string_literal: true

# Measures CI from the runs that GitHub keeps: how long developers wait, where
# the time goes, and whether the tests' frontend build was reused.
#
#   ruby script/ci/performance_report.rb --repo OWNER/NAME [--per-cohort 20] [--max-runs 150] [--since 2026-12-23] [--json PATH]
#
# Read-only: it only reads the API, through the gh CLI. Prints Markdown.
# docs/ci/performance.md says what each number means.
#
# Exit status: 0 complete, 2 invalid invocation, 3 a run could not be read, so
# the numbers are incomplete.

require "json"
require "optparse"
require "time"
require_relative "verification_scope"
require_relative "../upstream/check_upstream_releases"

module PerformanceReport
  WORKFLOW = "ci.yml"
  COHORTS = [ "Code pull requests", "Documentation pull requests", "Release pushes" ].freeze
  UNSORTED = "Other runs"
  FINISHED = %w[success failure timed_out].freeze
  FAILED = %w[failure timed_out].freeze
  GATE = "ci-ok"
  # The first job that runs the gem's features in a real Mastodon. Most request
  # specs are pending in the standalone `test` jobs, so those don't count.
  FEATURES = "host-integration"
  # The steps of upgrade-verification.yml around .github/actions/test-frontend.
  BUILD_STEP = "Build the frontend for the tests"
  REUSED_STEP = "Reused the saved frontend build"
  CACHES = %w[cold warm mixed unrecorded].freeze
  METRICS = { "feedback" => "First feedback", "total" => "Until `ci-ok`", "security" => "Until the last security check", "job_seconds" => "Job time" }.freeze
  # GitHub reports what CodeQL found only on pull requests.
  PULL_REQUEST_ONLY = %w[CodeQL].freeze

  module_function

  # --- One attempt of a run ---

  # run: from the API, of this attempt. jobs: of this attempt. checks: the check
  # runs of its commit. required: the names of the required security checks.
  def measure(run, jobs, checks, required:)
    attempt = run["run_attempt"].to_i
    # A partial re-run also lists the jobs that it kept from the attempt before.
    jobs = jobs.select { |job| job["run_attempt"].to_i == attempt }
    start = Time.iso8601(attempt > 1 ? run["run_started_at"] : run["created_at"])
    required -= PULL_REQUEST_ONLY unless run["event"] == "pull_request"
    # A re-run of this workflow doesn't run the security checks again.
    required = [] if attempt > 1
    security = security_checks(checks, required, start)
    rows = jobs.map { |job| job_row(job) }
    {
      "workflow" => run["name"], "run_id" => run["id"], "attempt" => attempt, "event" => run["event"], "branch" => run["head_branch"],
      "sha" => run["head_sha"], "url" => run["html_url"], "created_at" => run["created_at"], "conclusion" => run["conclusion"],
      "cohort" => cohort(run, jobs), "cache" => cache(rows), "jobs" => rows,
      "required_checks" => { GATE => jobs.find { |job| job["name"] == GATE }&.fetch("conclusion") }.merge(security.transform_values { |check| check&.fetch("conclusion") }),
      "feedback" => feedback(jobs, start), "total" => elapsed(jobs.find { |job| job["name"] == GATE }, start),
      "security" => (security.values.map { |check| elapsed(check, start) }.max if security.any? && security.values.all?),
      "job_seconds" => rows.sum { |row| row["run"].to_i }
    }
  end

  def job_row(job)
    ran = FINISHED.include?(job["conclusion"])
    {
      "name" => job["name"], "family" => job["name"].sub(/ \(.*\)\z/, ""), "conclusion" => job["conclusion"],
      # From when the jobs it needs were done until a runner took it.
      "queue" => (seconds(job["created_at"], job["started_at"]) if ran),
      "run" => (seconds(job["started_at"], job["completed_at"]) if ran),
      "frontend" => frontend(job)
    }
  end

  # "hit" or "miss", nil for a job that doesn't use the build, and "unrecorded"
  # when the run is older than the step that records it, or never got there.
  def frontend(job)
    build, reused = [ BUILD_STEP, REUSED_STEP ].map { |name| Array(job["steps"]).find { |step| step["name"] == name } }
    return if build.nil?
    return "unrecorded" unless build["conclusion"] == "success" && reused

    { "success" => "hit", "skipped" => "miss" }.fetch(reused["conclusion"], "unrecorded")
  end

  def cache(rows)
    outcomes = rows.filter_map { |row| row["frontend"] }.uniq
    return if outcomes.empty?
    return "unrecorded" if outcomes.include?("unrecorded")

    outcomes.size > 1 ? "mixed" : { "hit" => "warm", "miss" => "cold" }.fetch(outcomes.first)
  end

  def cohort(run, jobs)
    return COHORTS[2] if run["event"] == "push" && run["head_branch"].to_s.match?(VerificationScope::RELEASE_BRANCH)
    return UNSORTED unless run["event"] == "pull_request" && jobs.any? { |job| job["name"] == "verification-scope" && job["conclusion"] == "success" }

    verification = jobs.select { |job| job["name"].to_s.start_with?("upgrade-verification") }
    return UNSORTED if verification.empty?

    verification.all? { |job| job["conclusion"] == "skipped" } ? COHORTS[1] : COHORTS[0]
  end

  # Until a developer knows something: the first failed job, or the gem's
  # features passed in a real Mastodon.
  def feedback(jobs, start)
    useful = jobs.select { |job| job["name"] != GATE && (FAILED.include?(job["conclusion"]) || (job["name"] == FEATURES && job["conclusion"] == "success")) }
    useful.filter_map { |job| elapsed(job, start) }.min
  end

  # name => its first result for this run. A later one is a re-run, or belongs
  # to a scheduled run on the same commit.
  def security_checks(checks, required, start)
    required.to_h do |name|
      own = checks.select { |check| check["name"] == name && check["completed_at"] && Time.iso8601(check["started_at"]) >= start - 60 }
      [ name, own.min_by { |check| Time.iso8601(check["completed_at"]) } ]
    end
  end

  def elapsed(entry, start) = entry && entry["completed_at"] && [ (Time.iso8601(entry["completed_at"]) - start).round, 0 ].max

  def seconds(from, to) = from && to && [ (Time.iso8601(to) - Time.iso8601(from)).round, 0 ].max

  # --- All of them ---

  # The runs whose times can be compared: they passed, at the first attempt.
  def comparable(attempts) = attempts.select { |row| row["attempt"] == 1 && row["conclusion"] == "success" }

  def full?(attempts, cohort, size) = comparable(attempts.select { |row| row["cohort"] == cohort }).size >= size

  def summarize(attempts)
    COHORTS.to_h do |name|
      rows = attempts.select { |row| row["cohort"] == name }
      good = comparable(rows)
      times = { "all" => good }.merge(CACHES.to_h { |cache| [ cache, good.select { |row| row["cache"] == cache } ] }).reject { |cache, group| cache != "all" && group.empty? }
      jobs = good.flat_map { |row| row["jobs"] }.select { |job| job["run"] }.group_by { |job| job["family"] }
      [ name, {
        "runs" => rows.map { |row| row["run_id"] }.uniq.size,
        "first_attempts" => rows.select { |row| row["attempt"] == 1 }.map { |row| row["conclusion"] }.tally,
        "retries" => rows.count { |row| row["attempt"] > 1 },
        "times" => times.transform_values { |group| METRICS.keys.to_h { |metric| [ metric, stats(group.map { |row| row[metric] }) ] } },
        "jobs" => jobs.transform_values { |group| %w[queue run].to_h { |metric| [ metric, stats(group.map { |job| job[metric] }) ] } },
        "required_checks" => rows.flat_map { |row| row["required_checks"].to_a }.group_by(&:first).transform_values { |pairs| pairs.map { |pair| pair.last || "missing" }.tally }
      } ]
    end
  end

  def stats(values)
    sorted = values.compact.sort
    return { "n" => 0 } if sorted.empty?

    middle = sorted.size / 2
    median = sorted.size.odd? ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2.0
    # Nearest rank, so always a time that was measured.
    { "n" => sorted.size, "median" => median.round, "p95" => sorted[(0.95 * sorted.size).ceil - 1] }
  end

  # job => outcomes, of every attempt.
  def reuse(attempts)
    attempts.flat_map { |row| row["jobs"] }.select { |job| job["frontend"] }.group_by { |job| job["name"] }.transform_values { |jobs| jobs.map { |job| job["frontend"] }.tally }
  end

  # --- The report ---

  def markdown(report)
    attempts = report["attempts"]
    dates = attempts.map { |row| row["created_at"] }.minmax
    lines = [ "# CI performance", "" ]
    report["errors"].each { |error| lines << "> **Incomplete:** #{error}" << "" }
    return "#{lines.push('No completed runs were found.').join("\n")}\n" if attempts.empty?

    lines << "#{attempts.map { |row| row['run_id'] }.uniq.size} completed CI runs from #{dates.first} to #{dates.last}. " \
             "Times are median / p95 of runs that passed at the first attempt. With fewer than 20 of them, p95 is the slowest one." << ""
    lines.concat(table([ "Runs", "All", "Passed", "Failed", "Cancelled", "Retries" ], report["cohorts"].map do |name, cohort|
      first = cohort["first_attempts"]
      [ name, cohort["runs"], first["success"].to_i, FAILED.sum { |result| first[result].to_i }, first["cancelled"].to_i, cohort["retries"] ]
    end))
    others = attempts.count { |row| row["cohort"] == UNSORTED }
    lines << "#{others} attempts are not in a group: manual runs, pushes to main, and pull requests that stopped before their scope was known." << "" if others.positive?
    report["cohorts"].each { |name, cohort| lines.concat(cohort_markdown(name, cohort)) }
    lines.concat([ "## Reuse of the tests' frontend build", "" ])
    lines.concat(table([ "Job", "Hits", "Misses", "Not recorded" ], reuse(attempts).sort.map { |job, outcomes| [ "`#{job}`", *%w[hit miss unrecorded].map { |outcome| outcomes[outcome].to_i } ] }))
    "#{lines.join("\n").strip}\n"
  end

  def cohort_markdown(name, cohort)
    lines = [ "## #{name}", "" ]
    return lines.push("No comparable runs.", "") if cohort["jobs"].empty?

    lines.concat(table([ "Frontend build", "Runs", *METRICS.values ], cohort["times"].map do |cache, times|
      size = times["total"]["n"]
      [ cache, size, *times.values.map { |stats| cell(stats, size) } ]
    end))
    lines.concat(table([ "Job", "Runs", "Waiting for a runner", "Running" ], cohort["jobs"].sort_by { |_family, times| -times["run"]["median"] }.map do |family, times|
      [ "`#{family}`", times["run"]["n"], cell(times["queue"]), cell(times["run"]) ]
    end))
    lines.concat(table([ "Required check", "Results, all attempts" ], cohort["required_checks"].map { |check, results| [ "`#{check}`", results.map { |result, count| "#{result} #{count}" }.join(", ") ] }))
  end

  def table(header, rows) = [ header, header.map { "---" }, *rows ].map { |row| "| #{row.join(' | ')} |" }.push("")

  def cell(stats, size = stats["n"])
    return "–" if stats["n"].zero?

    "#{duration(stats['median'])} / #{duration(stats['p95'])}#{" (#{stats['n']} runs)" unless stats['n'] == size}"
  end

  def duration(seconds) = seconds < 60 ? "#{seconds}s" : format("%dm %02ds", *seconds.divmod(60))

  # --- Reading the API ---

  # Newest first, until every cohort has enough comparable runs. A cohort takes
  # no more after that, so its counts cover the same period as its times.
  def collect(client, options, required)
    attempts = []
    errors = []
    each_run(client, options) do |run|
      rows = read(client, options[:repo], run, required)
      cohort = rows.first["cohort"]
      next if cohort != UNSORTED && full?(attempts, cohort, options[:per_cohort])

      attempts.concat(rows)
      break if COHORTS.all? { |cohort| full?(attempts, cohort, options[:per_cohort]) }
    rescue CheckUpstreamReleases::ApiError => e
      errors << "run #{run['id']}: #{e.message}"
    end
    [ attempts, errors ]
  rescue CheckUpstreamReleases::ApiError => e
    [ attempts, errors << e.message ]
  end

  def each_run(client, options, &)
    query = "status=completed#{"&created=%3E%3D#{options[:since]}" if options[:since]}"
    pages(client, "repos/#{options[:repo]}/actions/workflows/#{WORKFLOW}/runs?#{query}", "workflow_runs").first(options[:max_runs]).each(&)
  end

  # A re-run replaces the run in the list, so its first attempt is read too. All
  # attempts are in the cohort of the first one that has a scope.
  def read(client, repo, run, required)
    path = "repos/#{repo}/actions/runs/#{run['id']}/attempts"
    checks = pages(client, "repos/#{repo}/commits/#{run['head_sha']}/check-runs?filter=all", "check_runs").to_a
    last = run["run_attempt"].to_i
    rows = (1..last).map do |number|
      attempt = number == last ? run : client.get("#{path}/#{number}")
      measure(attempt, pages(client, "#{path}/#{number}/jobs?", "jobs").to_a, checks, required: required)
    end
    cohort = rows.map { |row| row["cohort"] }.find { |name| name != UNSORTED } || UNSORTED
    rows.each { |row| row["cohort"] = cohort }
  end

  def pages(client, path, key)
    Enumerator.new do |items|
      (1..).each do |page|
        batch = client.get("#{path}#{'&' unless path.end_with?('?')}per_page=100&page=#{page}")
        batch = batch.is_a?(Hash) && batch[key]
        raise CheckUpstreamReleases::ApiError, "#{path}: no #{key} in the answer" unless batch.is_a?(Array)

        batch.each { |item| items << item }
        break if batch.size < 100
      end
    end.lazy
  end

  def required_security_checks(root = File.expand_path("../..", __dir__))
    rules = JSON.parse(File.read(File.join(root, ".github/rulesets/release-branches-security.json")))["rules"]
    rules.find { |rule| rule["type"] == "required_status_checks" }.dig("parameters", "required_status_checks").map { |check| check["context"] }
  end

  def run(argv, env: ENV, out: $stdout, err: $stderr, client: nil)
    options = parse(argv, env)
    attempts, errors = collect(client || CheckUpstreamReleases::GhClient.new(options[:repo]), options, required_security_checks)
    report = { "repository" => options[:repo], "errors" => errors, "cohorts" => summarize(attempts), "frontend_reuse" => reuse(attempts), "attempts" => attempts }
    File.write(options[:json], "#{JSON.pretty_generate(report)}\n") if options[:json]
    out.puts markdown(report)
    errors.empty? ? 0 : 3
  rescue OptionParser::ParseError => e
    err.puts "performance_report: #{e.message}"
    2
  end

  def parse(argv, env)
    options = { repo: env["GH_REPO"], per_cohort: 20, max_runs: 150 }
    rest = OptionParser.new do |o|
      o.on("--repo OWNER/NAME") { |value| options[:repo] = value }
      o.on("--per-cohort COUNT", Integer) { |value| options[:per_cohort] = value }
      o.on("--max-runs COUNT", Integer) { |value| options[:max_runs] = value }
      o.on("--since DATE", /\A\d{4}-\d\d-\d\d\z/) { |value| options[:since] = value }
      o.on("--json PATH") { |value| options[:json] = value }
    end.parse(argv)
    raise OptionParser::NeedlessArgument, rest.join(" ") if rest.any?
    raise OptionParser::MissingArgument, "--repo (or GH_REPO)" unless options[:repo].to_s.match?(%r{\A[\w.-]+/[\w.-]+\z})
    raise OptionParser::InvalidArgument, "counts must be positive" unless options.values_at(:per_cohort, :max_runs).all?(&:positive?)

    options
  end
end

exit PerformanceReport.run(ARGV) if $PROGRAM_NAME == __FILE__
