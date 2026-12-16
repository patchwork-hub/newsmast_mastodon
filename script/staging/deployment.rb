# frozen_string_literal: true

require "open3"
require "time"
require "uri"
require_relative "smoke_client"

module StagingSmoke
  # The deployment the operator approved, and whether the host runs it.
  class Deployment
    FIELDS = %w[environment url mastodon_version gem_tag host_revision approved_by approved_at].freeze
    LOOPBACK = %w[localhost 127.0.0.1 [::1]].freeze
    # A revision recorded longer ago may describe an earlier deployment.
    MAX_AGE = 24 * 60 * 60
    CLOCK_SKEW = 5 * 60

    attr_reader :data

    def initialize(data)
      raise Error, "The deployment file must hold a JSON object" unless data.is_a?(Hash)

      @data = data
      errors = rehearsal? ? rehearsal_errors : staging_errors
      raise Error, errors.join("\n") if errors.any?
    end

    # A checkout running on this machine, without an approval. Its report
    # says so, and never counts as a staging result.
    def rehearsal? = data["environment"] == "rehearsal"
    def url = data["url"]
    def mastodon_version = data["mastodon_version"]

    # Returns what is wrong, empty when the host runs the approved deployment.
    # revision: what deployed_revision.rb recorded on the host.
    # instance: the running host's /api/v2/instance.
    # tag_objects: the Git object IDs the approved gem tag may be locked to.
    def mismatches(revision, instance, tag_objects: [], now: Time.now)
      return [ "The recorded revision is not valid (schema_version 1 expected)" ] unless revision.is_a?(Hash) && revision["schema_version"] == 1
      unless instance.is_a?(Hash) && instance["version"]
        return [ "#{url}/api/v2/instance didn't answer with an instance#{": #{instance}" if instance.is_a?(String)}" ]
      end

      errors = []
      expect = ->(label, actual, wanted) { errors << "#{label} is #{actual.inspect}, expected #{wanted.inspect}" unless actual == wanted }
      expect.call("The running Mastodon", release(instance["version"]), mastodon_version)
      expect.call("The installed Mastodon", release(revision["mastodon_version"]), mastodon_version)
      expect.call("The recorded host's domain", revision["local_domain"], instance["domain"])
      expect.call("The recorded host's web domain", revision["web_domain"], authority)
      expect.call("Pending migrations", revision["pending_migrations"], 0)
      errors << "newsmast_mastodon:install has not run on the host" unless revision["files_installed"] == true
      errors.concat(rehearsal? ? [] : release_mismatches(revision, tag_objects, now))
    end

    private

    def staging_errors
      errors = (FIELDS - data.keys.select { |key| data[key].is_a?(String) && !data[key].strip.empty? }).map { |field| "#{field} is missing" }
      return errors if errors.any?

      errors << "environment must be \"staging\": these checks create accounts and posts" unless data["environment"] == "staging"
      errors << "url must be https://HOST without a path" unless uri&.scheme == "https" && origin?
      errors << "gem_tag must be vX.Y.Z.N for Mastodon #{mastodon_version}" unless data["gem_tag"].match?(/\Av#{Regexp.escape(mastodon_version)}\.\d+\z/)
      errors << "host_revision must be a full commit ID" unless data["host_revision"].match?(/\A\h{40}\z/)
      errors << "approved_by must name the operator, as @name" unless data["approved_by"].match?(/\A@[\w.-]+\z/)
      errors << "approved_at must be a time, such as 2026-01-31T10:00:00Z" unless approved_at
      errors
    end

    def rehearsal_errors
      errors = %w[url mastodon_version].reject { |field| data[field].is_a?(String) }.map { |field| "#{field} is missing" }
      return errors if errors.any?

      errors << "a rehearsal only runs against this machine" unless uri && origin? && LOOPBACK.include?(uri.host)
      errors
    end

    def release_mismatches(revision, tag_objects, now)
      source = revision["gem_source"].is_a?(Hash) ? revision["gem_source"] : {}
      recorded_at = time(revision["recorded_at"])
      errors = []
      errors << "The host's commit is #{revision['host_revision'].inspect}, expected #{data['host_revision']}" unless revision["host_revision"] == data["host_revision"]
      errors << "The engine is #{revision['gem_version'].inspect}, expected #{data['gem_tag'].delete_prefix('v')}" unless revision["gem_version"] == data["gem_tag"].delete_prefix("v")
      errors << "The engine comes from #{source.inspect}, not from the tag #{data['gem_tag']}" unless source["type"] == "git" && source["tag"] == data["gem_tag"]
      errors << "The engine is locked to #{source['revision'].inspect}, which isn't #{data['gem_tag']}" unless tag_objects.include?(source["revision"])
      if recorded_at.nil? || recorded_at < approved_at
        errors << "The revision was recorded before the deployment was approved; record it again"
      elsif now - recorded_at > MAX_AGE || recorded_at - now > CLOCK_SKEW
        errors << "The revision was recorded at #{revision['recorded_at']}; record it again"
      end
      errors
    end

    def approved_at = time(data["approved_at"])

    def time(value)
      Time.iso8601(value.to_s)
    rescue ArgumentError
      nil
    end

    def uri
      URI(url)
    rescue URI::InvalidURIError
      nil
    end

    def origin? = !uri.host.to_s.empty? && uri.userinfo.nil? && [ "", "/" ].include?(uri.path) && uri.query.nil? && uri.fragment.nil?
    def authority = uri.port == uri.default_port ? uri.host : "#{uri.host}:#{uri.port}"
    # Build metadata, such as +staging, isn't part of the release.
    def release(version) = version.to_s.sub(/\+.*\z/, "")
  end

  # What Bundler may lock a release tag to: the tag object or its commit.
  def self.tag_objects(gem_root, tag)
    [ "refs/tags/#{tag}", "refs/tags/#{tag}^{commit}" ].map do |ref|
      output, status = Open3.capture2e("git", "-C", gem_root, "rev-parse", "--verify", "--quiet", ref)
      raise Error, "#{gem_root} doesn't have the tag #{tag}; fetch it with: git fetch origin tag #{tag}" unless status.success?

      output.strip
    end.uniq
  end
end
