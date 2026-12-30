# frozen_string_literal: true

require "time"
require_relative "smoke_client"

module StagingSmoke
  # Compares the samples that deployment_health.rb took before a deployment
  # with those taken after it.
  class HealthTrend
    # Two samples on each side give a failure rate for each.
    SAMPLES = 2
    # Samples from longer ago say little about the host before this deployment.
    BASELINE_AGE = 24 * 60 * 60
    # How long to look at the host before calling the deployment good.
    OBSERVED = 30 * 60
    # Remote servers that are down always make some jobs fail or wait, so a
    # value counts only when it is high and has at least doubled.
    FAILURE_RATE = 0.05
    LATENCY = 60
    GROWTH = 2

    def initialize(samples, deployed_at:, now:)
      samples = Array(samples)
      raise Error, "The health file must hold samples of deployment_health.rb" unless samples.all? { |sample| sample.is_a?(Hash) && sample["schema_version"] == 1 && sample["sidekiq"].is_a?(Hash) }

      @deployed_at = deployed_at
      dated = samples.map { |sample| [ Time.iso8601(sample["recorded_at"].to_s), sample ] }.sort_by(&:first)
      @before = dated.select { |at, _| at < deployed_at && deployed_at - at <= BASELINE_AGE }
      @after = dated.select { |at, _| at >= deployed_at && at <= now + (5 * 60) }
    rescue ArgumentError
      raise Error, "A health sample has no valid recorded_at"
    end

    def last_at = @after.last&.first

    def problems(web_domain:, mastodon_version:)
      errors = []
      errors << "Health: #{@before.size} samples from the day before the deployment, at least #{SAMPLES} are needed" if @before.size < SAMPLES
      errors << "Health: #{@after.size} samples since the deployment, at least #{SAMPLES} are needed" if @after.size < SAMPLES
      errors << "Health: the last sample must be at least #{OBSERVED / 60} minutes after the deployment" if last_at && last_at - @deployed_at < OBSERVED
      others = (@before + @after).map { |_, sample| sample["web_domain"] }.uniq - [ web_domain ]
      return errors << "Health: samples come from #{others.join(', ')}, not from #{web_domain}" if others.any?

      errors += state_problems(@after.last.last, mastodon_version) if @after.any?
      errors += trend_problems if @before.size >= SAMPLES && @after.size >= SAMPLES
      errors
    end

    private

    # How the host is now, whatever it was before.
    def state_problems(sample, mastodon_version)
      sidekiq = sample["sidekiq"]
      errors = []
      errors << "The web server's /health answered #{sample['web_health'].inspect}" unless sample["web_health"] == 200
      errors << "The running code is Mastodon #{sample['mastodon_version']}, expected #{mastodon_version}" unless sample["mastodon_version"].to_s.sub(/\+.*\z/, "") == mastodon_version
      errors << "#{sample['pending_migrations'].inspect} migrations are pending" unless sample["pending_migrations"] == 0
      errors << "No Sidekiq process is running" if sidekiq["processes"].to_i.zero?
      errors << "No Sidekiq process works on: #{sidekiq['missing_queues'].join(', ')}" if Array(sidekiq["missing_queues"]).any?
      errors << "The search server's status is #{sample['search']}" unless [ nil, "green", "yellow" ].include?(sample["search"])
      errors
    end

    def trend_problems
      errors = []
      before = rate(@before)
      after = rate(@after)
      if after.nil?
        errors << "Sidekiq finished no jobs since the deployment, or its counters were reset"
      elsif after > FAILURE_RATE && after > before.to_f * GROWTH
        errors << "#{percent(after)} of the jobs failed since the deployment; before it was #{before ? percent(before) : 'unknown'}"
      end
      latencies(@after.last.last).each do |queue, seconds|
        usual = @before.map { |_, sample| latencies(sample)[queue].to_f }.max
        errors << "The #{queue} queue is #{seconds.round} seconds behind; before the deployment it was at most #{usual.round}" if seconds > LATENCY && seconds > usual * GROWTH
      end
      errors
    end

    # The share of jobs that failed between the first and the last sample.
    def rate(samples)
      first, last = samples.values_at(0, -1).map { |_, sample| sample["sidekiq"] }
      processed = last["processed"].to_i - first["processed"].to_i
      failed = last["failed"].to_i - first["failed"].to_i
      processed.positive? && !failed.negative? ? failed.fdiv(processed) : nil
    end

    def latencies(sample) = (sample.dig("sidekiq", "queues") || {}).transform_values { |queue| queue["latency"].to_f }
    def percent(share) = "#{(share * 100).round(1)}%"
  end
end
