# frozen_string_literal: true

# Reads what the suites of config/feature_suites.yml reported, from the
# artifacts of one CI run, into one form. It keeps the name, the status and the
# duration of a test, never its output or its failure message, which can hold
# data of the test's accounts.
#
# Standard library only.

require "json"

module FeatureEvidence
  # file is nil for a suite whose results are only named.
  # status: passed, failed, skipped, or what a smoke check reported.
  Observation = Struct.new(:file, :name, :status, :seconds)

  # observations is nil when there is no usable report. revision: the commits
  # and versions that ran. job: name, url and attempt.
  Environment = Struct.new(:suite, :name, :observations, :revision, :services, :job, :problems, keyword_init: true)

  REVISION = %w[gem_commit mastodon_commit gem_version mastodon_version ruby_version].freeze
  SKIPPED = %w[pending skipped todo disabled].freeze
  NODE_RESULT = /\A\s*([✔✖﹣]) (.+) \((\d+(?:\.\d+)?)ms\)( # .*)?\z/
  NODE_STATUS = { "✔" => "passed", "✖" => "failed", "﹣" => "skipped" }.freeze

  module_function

  # dir: one directory per artifact. run: the "id", "attempt", "url" and
  # "commit" of the CI run. jobs: its jobs, from GitHub's API.
  # Returns { [suite, environment] => Environment }
  def load(suites, dir:, run:, jobs: [])
    jobs = latest(jobs)
    suites.flat_map do |suite, config|
      Array(config["environments"]).map { |entry| [ [ suite, entry["name"] ], environment(suite, config["format"], entry, dir, run, jobs) ] }
    end.to_h
  end

  # GitHub lists a job once for each attempt.
  def latest(jobs) = attempts(jobs).values.map(&:last)

  def attempts(jobs) = entries(jobs).group_by { |job| job["name"] }.transform_values { |list| list.sort_by { |job| job["run_attempt"].to_i } }

  # The jobs that failed in an attempt before they passed. A test that passes
  # only sometimes looks like this. One that hangs ends as cancelled.
  def retried(jobs)
    attempts(jobs).filter_map do |name, list|
      failed = list.select { |job| %w[failure timed_out cancelled].include?(job["conclusion"]) }
      next unless list.last["conclusion"] == "success" && failed.any?

      { "job" => name, "failed" => failed.map { |job| job["run_attempt"] }, "passed" => list.last["run_attempt"], "url" => failed.last["html_url"] }
    end
  end

  def environment(suite, format, entry, dir, run, jobs)
    root = File.join(dir, entry["artifact"].to_s)
    problems = []
    data = report(root, entry, format, problems)
    identity = json(find(root, entry["identity"]))
    problems.concat(objections(root, format, entry, data, identity, run, jobs)) if data
    Environment.new(suite: suite, name: entry["name"], observations: data && observations(format, data), problems: problems,
                    revision: revision(data, identity), services: services(data) || Array(entry["services"]), job: job(entry["job"], run, jobs))
  rescue StandardError => e
    # One odd report must not cost the others theirs.
    Environment.new(suite: suite, name: entry["name"], observations: nil, problems: [ "#{entry['artifact']} can't be used (#{e.class})" ],
                    revision: {}, services: [], job: job(entry["job"], run, jobs))
  end

  def report(root, entry, format, problems)
    paths = files(root, entry["report"])
    if paths.size != 1
      problems << (paths.empty? ? "#{entry['artifact']} has no #{entry['report']}: the job didn't run or stopped early" : "#{entry['artifact']} has #{paths.size} files like #{entry['report']}")
      return
    end
    data = format == "node_test" ? File.read(paths.first, encoding: "UTF-8").scrub : json(paths.first)
    problems << "#{entry['artifact']}: #{entry['report']} can't be read" if data.nil?
    data
  end

  # Why the results can't show that something works, although there are some. A
  # test that passed doesn't count then (FeatureCoverage), one that failed does.
  def objections(root, format, entry, data, identity, run, jobs)
    artifact = entry["artifact"]
    found = []
    if entry["summary"]
      summary = json(find(root, entry["summary"]))
      if summary.nil? || summary["verdict"].nil?
        found << "#{artifact} has no usable #{entry['summary']}"
      elsif summary["verdict"] != "passed" || Array(summary["errors"]).any?
        found << refused(artifact, summary["verdict"] == "passed" ? "errors" : summary["verdict"])
      end
    end
    found.concat(own_verdict(format, data).map { |reason| refused(artifact, reason) })
    found.concat(commit_objections(artifact, identity, run)) if entry["identity"]
    found.concat(feature_objections(artifact, entry["features"], data)) if entry["features"]
    found.concat(job_objections(artifact, entry["job"], jobs))
  end

  def refused(artifact, reason) = "#{artifact} was not accepted as evidence (#{reason})"

  # What the report says about itself.
  def own_verdict(format, data)
    case format
    when "rspec"
      [ ("errors outside of the tests" if data["errors_outside_of_examples_count"].to_i.positive?), ("no tests" if entries(data["examples"]).empty?) ].compact
    when "vitest" then data["success"] == false ? [ "failed" ] : []
    when "smoke"
      [ (data["verdict"] || "no verdict" unless data["verdict"] == "passed"), ("another deployment" if Array(data["mismatches"]).any?) ].compact
    else []
    end
  end

  def commit_objections(artifact, identity, run)
    commit = (identity || {})["gem_commit"]
    return [ "#{artifact} doesn't say which commit ran" ] if commit.nil?

    run["commit"].nil? || run["commit"] == commit ? [] : [ "#{artifact} is of #{commit}, not of #{run['commit']}" ]
  end

  # features: what the tested Mastodon must have turned on or off.
  def feature_objections(artifact, features, data)
    observed = data.is_a?(Hash) && data["revision"].is_a?(Hash) ? data["revision"]["features"] : nil
    observed = {} unless observed.is_a?(Hash)
    features.reject { |key, value| observed[key] == value }.map { |key, value| "#{artifact} ran with #{key} #{observed[key].inspect}, not #{value.inspect}" }
  end

  # A job that is run again and fails early leaves the artifact of the attempt
  # before it. FeatureReport says so when there is no list of jobs.
  def job_objections(artifact, name, jobs)
    return [] if entries(jobs).empty?

    found = entries(jobs).find { |entry| entry["name"] == name }
    return [ "#{artifact}: #{name} is not a job of this run" ] unless found

    found["conclusion"] == "success" ? [] : [ "#{artifact}: #{name} ended with #{found['conclusion'] || 'no result'}" ]
  end

  def files(root, pattern) = Dir.glob(File.join(root, pattern.to_s))

  def find(root, pattern)
    paths = pattern ? files(root, pattern) : []
    paths.first if paths.size == 1
  end

  def json(path)
    data = path && JSON.parse(File.read(path, encoding: "UTF-8"))
    data if data.is_a?(Hash)
  rescue JSON::ParserError, SystemCallError
    nil
  end

  def observations(format, data)
    case format
    when "rspec" then rspec(data)
    when "vitest" then vitest(data)
    when "node_test" then node_test(data)
    when "smoke" then entries(data["checks"]).map { |check| Observation.new(nil, check["id"], check["status"], seconds(check["seconds"])) }
    when "verification" then [ Observation.new(nil, data["check"], data["verdict"], nil) ]
    else raise ArgumentError, "unknown format #{format.inspect}"
    end
  end

  def rspec(data)
    entries(data["examples"]).map do |example|
      Observation.new(repository_path(example["file_path"]), example["full_description"], status(example["status"]), seconds(example["run_time"]))
    end
  end

  def vitest(data)
    entries(data["testResults"]).flat_map do |file|
      path = repository_path(file["name"])
      entries(file["assertionResults"]).map do |test|
        Observation.new(path, test["fullName"], status(test["status"]), test["duration"] && seconds(test["duration"].to_f / 1000))
      end
    end
  end

  # The failures are listed again at the end. A test marked as a TODO is shown
  # with its result, but Node.js doesn't count it.
  def node_test(text)
    text.lines.map(&:chomp).take_while { |line| !line.end_with?("failing tests:") }.filter_map do |line|
      match = line.match(NODE_RESULT)
      Observation.new(nil, match[2], match[4] ? "skipped" : NODE_STATUS.fetch(match[1]), seconds(match[3].to_f / 1000)) if match
    end
  end

  # The paths in a report depend on where the suite ran. This gem's tests of
  # the web app are copied into Mastodon (see `frontend` in
  # .github/workflows/upgrade-verification.yml).
  def repository_path(path)
    path = path.to_s.sub(%r{\A\./}, "").sub(%r{\A/.*?(?=/(?:spec|app/javascript)/)/}, "")
    path.sub(%r{\A.*/__tests__/(newsmast_[^/]+)\z}, 'spec/javascript/host/\1')
  end

  def status(value) = SKIPPED.include?(value) ? "skipped" : value

  def seconds(value) = value && value.to_f.round(3)

  def entries(value) = value.is_a?(Array) ? value.grep(Hash) : []

  # A smoke report records the commit of the host as host_revision.
  def revision(data, identity)
    recorded = data.is_a?(Hash) && data["revision"].is_a?(Hash) ? data["revision"] : {}
    found = REVISION.to_h { |key| [ key, (identity || {})[key] || recorded[key] ] }
    found["mastodon_commit"] ||= recorded["host_revision"]
    found["features"] = recorded["features"] if recorded["features"]
    found
  end

  def services(data)
    service = data["service"] if data.is_a?(Hash)
    [ service.values_at("distribution", "version").compact.join(" ") ] if service.is_a?(Hash)
  end

  def job(name, run, jobs)
    found = entries(jobs).find { |entry| entry["name"] == name } || {}
    { "name" => name, "url" => found["html_url"] || run["url"], "attempt" => (found["run_attempt"] || run["attempt"]).to_s }
  end
end
