# frozen_string_literal: true

# Records which Mastodon and which newsmast_mastodon a staging host has
# installed. The operator runs it on that host, after deploying and restarting
# web and Sidekiq, with the environment the services use:
#
#   RAILS_ENV=production bin/rails runner /path/to/deployed_revision.rb revision.json
#
# script/staging/run_smoke_checks.rb compares the file with the approved
# deployment. It only reads, and writes no secrets. It describes the installed
# code: a process that wasn't restarted may still run older code.

require "json"
require "open3"
require "time"

output = ARGV.fetch(0) { abort "Usage: bin/rails runner deployed_revision.rb OUTPUT.json" }

# The commit the image was built from, or the checkout's. Nil when neither is known.
host_revision = Mastodon::Version.source_commit.presence
if host_revision.nil?
  commit, status = Open3.capture2e("git", "-C", Rails.root.to_s, "rev-parse", "--verify", "HEAD")
  host_revision = commit.strip if status.success?
end

spec = Gem.loaded_specs["newsmast_mastodon"] || abort("newsmast_mastodon is not installed in this host")
source = Bundler.load.specs["newsmast_mastodon"].first.source
gem_source =
  case source
  when Bundler::Source::Git
    { "type" => "git", "uri" => source.uri.to_s.sub(%r{//[^/@]+@}, "//"), "tag" => source.options["tag"],
      "revision" => source.options["revision"] || source.revision }
  when Bundler::Source::Path then { "type" => "path" }
  else { "type" => "other" }
  end

channel_host = !Object.new.extend(NonChannelHelper).is_non_channel?
facts = {
  "schema_version" => 1,
  "recorded_at" => Time.now.utc.iso8601,
  "rails_env" => Rails.env.to_s,
  "local_domain" => Rails.configuration.x.local_domain,
  "web_domain" => Rails.configuration.x.web_domain,
  "mastodon_version" => Mastodon::Version.to_s,
  "host_revision" => host_revision,
  "gem_version" => spec.version.to_s,
  "gem_source" => gem_source,
  "files_installed" => Rails.root.join(".newsmast_mastodon_installed").exist?,
  "pending_migrations" => ActiveRecord::Base.connection_pool.migration_context.open.pending_migrations.size,
  # What decides which checks apply.
  "features" => {
    "search_server" => Chewy.enabled?,
    "channel_login" => channel_host,
    "local_feed" => Setting.local_live_feed_access.to_s
  }
}

File.write(output, "#{JSON.pretty_generate(facts)}\n")
puts "Recorded Mastodon #{facts['mastodon_version']} with newsmast_mastodon #{facts['gem_version']} on #{facts['web_domain']}."
