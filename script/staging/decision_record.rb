# frozen_string_literal: true

require "date"
require "time"
require_relative "deployment"
require_relative "health_trend"

module StagingSmoke
  # The operators' record of one release on its way to production: what they
  # checked by hand, the backup, the rollback plan and their decisions. Finds
  # what is still missing. It can't fill anything in or decide.
  class DecisionRecord
    STAGES = %w[staging production deployed].freeze
    RESULTS = %w[passed failed not_applicable].freeze
    # A backup older than this at the go decision misses too much to go back to.
    BACKUP_AGE = 24 * 60 * 60
    PERSON = /\A@[\w.-]+\z/
    COMMIT = /\A\h{40}\z/

    # What a person looks at after the production deployment. The smoke checks
    # create accounts and posts, so they never run there.
    AFTER_DEPLOYMENT = [
      "An existing account can sign in on the web, and the home feed loads",
      "The mobile apps can sign in and load the home feed",
      "A post with an image by a team account appears in its feed and on another server",
      "Search finds an account and a hashtag",
      "The admin dashboard shows no system check warning"
    ].freeze

    # A new record for a passed staging report, with everything left to fill in.
    def self.template(smoke, digest)
      entry = { "result" => "", "note" => "", "by" => "", "at" => "" }
      decision = { "decision" => "", "note" => "", "by" => "", "at" => "" }
      checks = ->(titles) { titles.map { |title| { "check" => title }.merge(entry) } }
      {
        "schema_version" => 1,
        "smoke_report_sha256" => digest,
        "deployment" => smoke["deployment"].slice("url", "mastodon_version", "gem_tag", "host_revision"),
        "manual_checks" => checks.call(smoke["manual"]),
        "staging_decision" => decision,
        "restore_rehearsal" => entry,
        "production" => { "url" => "", "host_revision" => "" },
        "production_backup" => entry,
        "rollback" => { "owner" => "", "gem_tag" => "", "host_revision" => "", "steps" => [] },
        "restart_steps" => [],
        "production_decision" => decision,
        "after_deployment" => { "deployed_at" => "", "checks" => checks.call(AFTER_DEPLOYMENT), "web_errors" => entry, "outcome" => decision }
      }
    end

    # What makes a report unusable for a record, empty when nothing does.
    def self.report_problems(smoke)
      return [ "It isn't a report of run_smoke_checks.rb" ] unless smoke.is_a?(Hash) && smoke["schema_version"] == 1 && smoke["deployment"].is_a?(Hash)
      return [ "It is from a rehearsal on a local host, not from staging" ] unless smoke["kind"] == "staging"

      checks = Array(smoke["checks"])
      errors = []
      errors << "The deployment didn't match: #{smoke['mismatches'].join('; ')}" if Array(smoke["mismatches"]).any?
      checks.reject { |check| %w[passed not_applicable].include?(check["status"]) }.each { |check| errors << "#{check['title']}: #{check['status']}" }
      errors << "Its verdict is #{smoke['verdict'].inspect}" if errors.empty? && (smoke["verdict"] != "passed" || checks.empty?)
      errors << "It doesn't list the checks to do by hand" unless smoke["manual"].is_a?(Array) && smoke["manual"].any?
      Deployment.new(smoke["deployment"])
      errors
    rescue Error => e
      [ *errors, *e.message.lines(chomp: true) ]
    end

    attr_reader :data, :smoke

    # revision: deployed_revision.rb's file from production. health: the
    # samples of deployment_health.rb. Only the last stage needs them.
    def initialize(data, smoke, digest:, revision: nil, health: nil, now: Time.now)
      raise Error, "The record must come from `deployment_decision.rb start` (schema_version 1)" unless data.is_a?(Hash) && data["schema_version"] == 1

      raise Error, "The report must come from run_smoke_checks.rb" unless smoke.is_a?(Hash)

      @data = data
      @smoke = smoke
      @digest = digest
      @revision = revision
      @health = health
      @now = now
    end

    # Each part that the stage needs, with what is missing or wrong in it. A
    # later stage includes the earlier ones: it can't make up for them.
    def parts(stage)
      parts = { "Smoke checks" => smoke_problems }
      # The rest is judged against this report, so it must be usable.
      return parts if parts["Smoke checks"].any?

      parts["Checks by hand"] = check_problems("manual_checks", data["manual_checks"], smoke["manual"], after: deployed_on_staging)
      parts["Staging decision"] = decision_problems("staging_decision", "go", after: [ time(smoke["checked_at"]), *times(data["manual_checks"]) ])
      parts.merge!(production_parts) unless stage == "staging"
      parts.merge!(deployed_parts) if stage == "deployed"
      parts
    end

    def rollback_owner = dig("rollback", "owner").to_s

    # Not a reason to stop, but worth a look before deciding.
    def notices
      staging = smoke.dig("deployment", "host_revision")
      production = dig("production", "host_revision")
      return [] if blank?(production) || production == staging

      [ "Production will run the host commit #{production}; staging was checked with #{staging}. Review the difference." ]
    end

    private

    def smoke_problems
      return [ "The report isn't the one this record was started for. Start a new record" ] unless data["smoke_report_sha256"] == @digest

      self.class.report_problems(smoke) +
        (data["deployment"].is_a?(Hash) ? data["deployment"] : {}).filter_map { |key, value| "deployment.#{key} differs from the report" unless smoke["deployment"][key] == value }
    end

    def production_parts
      decided = [ time(dig("staging_decision", "at")), time(dig("restore_rehearsal", "at")), time(dig("production_backup", "at")) ]
      {
        "Restore rehearsal" => entry_problems("restore_rehearsal", data["restore_rehearsal"], results: %w[passed]),
        "Production backup" => backup_problems,
        "Production host" => host_problems,
        "Rollback plan" => rollback_problems,
        "Restart steps" => steps_problems("restart_steps", data["restart_steps"]),
        "Production decision" => decision_problems("production_decision", "go", after: decided)
      }
    end

    def deployed_parts
      deployed_at = time(dig("after_deployment", "deployed_at"))
      start = time_problems("after_deployment.deployed_at", dig("after_deployment", "deployed_at"), [ time(dig("production_decision", "at")) ])
      checks = dig("after_deployment", "checks")
      errors = dig("after_deployment", "web_errors")
      trend = deployed_at ? HealthTrend.new(@health, deployed_at: deployed_at, now: @now) : nil
      {
        "Deployment" => start + revision_problems(deployed_at),
        "Health, errors and queues" => (trend ? trend.problems(web_domain: production_domain, mastodon_version: smoke.dig("deployment", "mastodon_version")) : []) +
          entry_problems("after_deployment.web_errors", errors, results: %w[passed], after: deployed_at),
        "Checks after the deployment" => check_problems("after_deployment.checks", checks, AFTER_DEPLOYMENT, after: deployed_at),
        "Outcome" => decision_problems("after_deployment.outcome", "keep", after: [ *times(checks), time(errors.is_a?(Hash) && errors["at"]), trend&.last_at ])
      }
    end

    def check_problems(name, entries, expected, after:)
      entries = Array(entries).grep(Hash)
      missing = expected - entries.map { |entry| entry["check"] }
      missing.map { |title| "#{name} no longer lists: #{title}" } +
        entries.flat_map { |entry| entry_problems(entry["check"].to_s, entry, after: after) }
    end

    # One thing that a person checked: what came out, who did it and when.
    def entry_problems(name, entry, results: %w[passed not_applicable], after: nil)
      return [ "#{name} is missing" ] unless entry.is_a?(Hash)
      return [ "#{name}: not done yet" ] if blank?(entry["result"])
      return [ "#{name}: the result must be #{RESULTS.join(', ')}" ] unless RESULTS.include?(entry["result"])
      return [ "#{name}: #{entry['result'].tr('_', ' ')}#{": #{entry['note']}" unless blank?(entry['note'])}" ] unless results.include?(entry["result"])

      errors = person_problems(name, entry["by"]) + time_problems("#{name}: at", entry["at"], [ after ])
      errors << "#{name}: the note must say #{entry['result'] == 'passed' ? 'what was checked, or link to it' : "why it doesn't apply"}" if blank?(entry["note"])
      errors
    end

    def decision_problems(name, wanted, after:)
      decision = dig(*name.split("."))
      return [ "#{name} is missing" ] unless decision.is_a?(Hash)
      return [ "#{name}: no decision yet" ] if blank?(decision["decision"])
      return [ "#{name}: #{decision['decision']} by #{decision['by']}#{": #{decision['note']}" unless blank?(decision['note'])}" ] unless decision["decision"] == wanted

      person_problems(name, decision["by"]) + time_problems("#{name}: at", decision["at"], after)
    end

    def backup_problems
      errors = entry_problems("production_backup", data["production_backup"], results: %w[passed])
      taken = time(dig("production_backup", "at"))
      decided = time(dig("production_decision", "at"))
      errors << "production_backup: it was taken more than a day before the decision; take a new one" if taken && decided && decided - taken > BACKUP_AGE
      errors
    end

    def host_problems
      errors = []
      errors << "production.url must be https://HOST without a path" unless production_domain
      errors << "production.url is the staging host" if production_domain && dig("production", "url").to_s.chomp("/") == smoke.dig("deployment", "url").chomp("/")
      errors << "production.host_revision must be the full ID of the commit to deploy" unless dig("production", "host_revision").to_s.match?(COMMIT)
      errors
    end

    def rollback_problems
      errors = person_problems("rollback.owner", dig("rollback", "owner"))
      tag = dig("rollback", "gem_tag").to_s
      errors << "rollback.gem_tag must be the release to go back to, as vX.Y.Z.N" unless tag.match?(/\Av\d+\.\d+\.\d+\.\d+\z/)
      errors << "rollback.gem_tag is the release being deployed" if tag == smoke.dig("deployment", "gem_tag")
      errors << "rollback.host_revision must be the full ID of the commit to go back to" unless dig("rollback", "host_revision").to_s.match?(COMMIT)
      errors + steps_problems("rollback.steps", dig("rollback", "steps"))
    end

    def steps_problems(name, steps)
      steps.is_a?(Array) && steps.any? && steps.all? { |step| step.is_a?(String) && !blank?(step) } ? [] : [ "#{name} must list the steps of this release, in order" ]
    end

    # Production must run the engine that was checked on staging: the same
    # release, locked to the same Git object.
    def revision_problems(deployed_at)
      return [ "The revision file from production is missing (--revision)" ] unless @revision.is_a?(Hash) && @revision["schema_version"] == 1

      checked = smoke["revision"]
      source = ->(revision) { revision["gem_source"].is_a?(Hash) ? revision["gem_source"].values_at("type", "tag", "revision") : nil }
      errors = []
      expect = ->(label, actual, wanted) { errors << "#{label} is #{actual.inspect}, expected #{wanted.inspect}" unless actual == wanted }
      expect.call("Production's domain", @revision["web_domain"], production_domain)
      expect.call("Production's Mastodon", @revision["mastodon_version"].to_s.sub(/\+.*\z/, ""), smoke.dig("deployment", "mastodon_version"))
      expect.call("Production's host commit", @revision["host_revision"], dig("production", "host_revision"))
      expect.call("Production's engine", @revision["gem_version"], checked["gem_version"])
      expect.call("Production's engine source", source.call(@revision), source.call(checked))
      expect.call("Production's pending migrations", @revision["pending_migrations"], 0)
      errors << "newsmast_mastodon:install has not run on production" unless @revision["files_installed"] == true
      errors + time_problems("The production revision's recorded_at", @revision["recorded_at"], [ deployed_at ])
    end

    def person_problems(name, value) = value.to_s.match?(PERSON) ? [] : [ "#{name} must name a person, as \"@name\"" ]

    def time_problems(name, value, after)
      at = time(value)
      return [ "#{name} must be a time, such as 2026-01-31T10:00:00Z" ] unless at
      return [ "#{name} is in the future" ] if at - @now > Deployment::CLOCK_SKEW

      earliest = after.compact.max
      earliest && at < earliest ? [ "#{name} (#{at.utc.iso8601}) is before what it depends on (#{earliest.utc.iso8601}); do it again" ] : []
    end

    # When the operator recorded the staging host, after deploying to it.
    def deployed_on_staging = time(smoke.dig("revision", "recorded_at"))

    def production_domain
      uri = URI(dig("production", "url").to_s)
      return unless uri.is_a?(URI::HTTPS) && !uri.host.to_s.empty? && uri.userinfo.nil? && [ "", "/" ].include?(uri.path) && uri.query.nil? && uri.fragment.nil?

      uri.port == uri.default_port ? uri.host : "#{uri.host}:#{uri.port}"
    rescue URI::InvalidURIError
      nil
    end

    def times(entries) = Array(entries).grep(Hash).map { |entry| time(entry["at"]) }

    # YAML reads an unquoted time as a Time.
    def time(value)
      value.is_a?(Time) ? value : Time.iso8601(value.to_s)
    rescue ArgumentError
      nil
    end

    def dig(*keys) = keys.reduce(data) { |value, key| value.is_a?(Hash) ? value[key] : nil }
    def blank?(value) = value.to_s.strip.empty?
  end
end
