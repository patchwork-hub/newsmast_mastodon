# frozen_string_literal: true

# Waits until a server has nothing left to do, and writes what it has stored.
# script/federation/run_federation_checks.rb runs it on each server:
#
#   bin/rails runner server_state.rb OUTPUT.json AUTHOR_USERNAME AUTHOR_DOMAIN
#
# It reads the database, because an API can hide what is there: deleted posts,
# or posts that this reader may not see.

require "json"
require "sidekiq/api"

module ServerState
  LIMIT = 90
  # Sidekiq reports what its threads do every 10 seconds, so an idle server has
  # to stay idle for longer than that.
  IDLE = 12

  module_function

  def busy = Sidekiq::Queue.all.sum(&:size) + Sidekiq::WorkSet.new.size + waiting(Sidekiq::ScheduledSet.new).size

  # Deliveries that wait for later. Clean-up jobs may wait.
  def waiting(set) = set.map(&:display_class).grep(/\AActivityPub::/)

  def drained?
    deadline = clock + LIMIT
    idle_since = nil
    processed = nil
    while clock < deadline
      now = Sidekiq::Stats.new.processed
      idle_since = nil unless busy.zero? && now == processed
      idle_since ||= clock if busy.zero?
      processed = now
      return true if idle_since && clock - idle_since >= IDLE

      sleep 0.5
    end
    false
  end

  def clock = Process.clock_gettime(Process::CLOCK_MONOTONIC)

  def posts(account)
    Status.unscoped.where(account: account).order(:id).map do |status|
      { "uri" => ActivityPub::TagManager.instance.uri_for(status), "text" => status.text, "deleted" => status.deleted_at.present?, "boost" => status.reblog_of_id.present?, "local_only" => status.local_only }
    end
  end

  def media(account)
    MediaAttachment.where(account: account).order(:id).map { |one| { "description" => one.description, "remote_url" => one.remote_url } }
  end
end

output, username, domain = ARGV
abort "Usage: bin/rails runner server_state.rb OUTPUT.json USERNAME DOMAIN" unless output && username && domain
drained = ServerState.drained?
account = Account.find_by(username: username, domain: domain == Rails.configuration.x.local_domain ? nil : domain)
File.write(output, JSON.pretty_generate(
  "drained" => drained,
  "sidekiq" => Sidekiq::ProcessSet.new.size,
  "retrying" => ServerState.waiting(Sidekiq::RetrySet.new),
  "author" => !account.nil?,
  "posts" => account ? ServerState.posts(account) : [],
  "media" => account ? ServerState.media(account) : []
))
