# frozen_string_literal: true

# Adds one sample of a host's health to a file: the web server, Sidekiq's
# queues and failures, migrations and the search server. The operator runs it
# on the host, twice before a deployment and at least twice after it:
#
#   RAILS_ENV=production bin/rails runner /path/to/deployment_health.rb health.jsonl
#
# It asks the host's public address for /health. Where the host can't reach
# that, set HEALTH_URL to the web server's own, such as
# http://localhost:3000/health.
#
# It changes nothing on the host and writes no secrets, posts or account
# names, so it may run in production. `deployment_decision.rb check` compares
# the samples.

require "json"
require "net/http"
require "sidekiq/api"
require "time"

output = ARGV.fetch(0) { abort "Usage: bin/rails runner deployment_health.rb OUTPUT.jsonl" }

# A part that doesn't answer is a finding, not a reason to stop.
attempt = lambda do |&block|
  block.call
rescue StandardError => e
  e.class.name
end

web = Rails.configuration.x
stats = Sidekiq::Stats.new
processes = Sidekiq::ProcessSet.new.to_a
sample = {
  "schema_version" => 1,
  "recorded_at" => Time.now.utc.iso8601,
  "web_domain" => web.web_domain,
  "mastodon_version" => Mastodon::Version.to_s,
  "gem_version" => Gem.loaded_specs["newsmast_mastodon"]&.version.to_s,
  "web_health" => attempt.call do
    uri = URI(ENV.fetch("HEALTH_URL", "#{web.use_https ? 'https' : 'http'}://#{web.web_domain}/health"))
    Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", open_timeout: 10, read_timeout: 10) { |http| http.get(uri.path).code.to_i }
  end,
  "pending_migrations" => ActiveRecord::Base.connection_pool.migration_context.open.pending_migrations.size,
  "search" => (attempt.call { Chewy.client.cluster.health["status"] } if Chewy.enabled?),
  "sidekiq" => {
    "processes" => processes.size,
    "missing_queues" => Admin::SystemCheck::SidekiqProcessCheck::SIDEKIQ_QUEUES - processes.flat_map { |process| process["queues"] },
    "processed" => stats.processed,
    "failed" => stats.failed,
    "retries" => stats.retry_size,
    "dead" => stats.dead_size,
    "queues" => Sidekiq::Queue.all.sort_by(&:name).to_h { |queue| [ queue.name, { "size" => queue.size, "latency" => queue.latency.round(1) } ] }
  }
}

File.open(output, "a") { |file| file.puts(JSON.generate(sample)) }
puts "Added a sample of #{sample['web_domain']}: /health answered #{sample['web_health']}, #{processes.size} Sidekiq processes, " \
     "#{stats.enqueued} jobs waiting, #{stats.retry_size} to retry, #{stats.dead_size} dead."
