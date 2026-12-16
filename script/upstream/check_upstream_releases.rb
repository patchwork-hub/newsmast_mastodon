# frozen_string_literal: true

require "json"
require "open3"
require "optparse"
require "yaml"
require_relative "release_monitor"

# bin/check-upstream-releases: reports what upstream Mastodon has released
# since the version this gem targets. Report-only: it reads the upstream
# repository through the gh CLI and writes nothing remote.
module CheckUpstreamReleases
  OK = 0
  REVIEW = 1
  INVALID = 2
  INCOMPLETE = 3

  class ApiError < StandardError; end

  # Reads every page of a GitHub list endpoint through `gh api`, retrying
  # transient failures. Stops at max_pages, which counts as a truncated feed.
  class GhClient
    PER_PAGE = 100

    def initialize(repository, max_pages: 20, attempts: 3, sleeper: ->(seconds) { sleep(seconds) })
      @repository = repository
      @max_pages = max_pages
      @attempts = attempts
      @sleeper = sleeper
    end

    def list(resource, query = "")
      items = []
      (1..@max_pages).each do |page|
        batch = get("repos/#{@repository}/#{resource}?#{query}per_page=#{PER_PAGE}&page=#{page}")
        raise ApiError, "#{resource} page #{page} is not a list" unless batch.is_a?(Array)

        items.concat(batch)
        return items if batch.size < PER_PAGE
      end
      raise ApiError, "#{resource}: more than #{@max_pages} pages; the feed was truncated"
    end

    private

    def get(path)
      attempt = 0
      begin
        attempt += 1
        out, err, status = Open3.capture3("gh", "api", "-H", "Accept: application/vnd.github+json", path)
        raise ApiError, "gh api #{path} failed: #{err.strip.lines.first.to_s.strip}" unless status.success?

        JSON.parse(out)
      rescue ApiError, JSON::ParserError, SystemCallError => e
        raise ApiError, e.message if attempt >= @attempts

        @sleeper.call(2**attempt)
        retry
      end
    end
  end

  module_function

  def run(argv, out: $stdout, err: $stderr, client: nil, gem_root: File.expand_path("../..", __dir__))
    options = parse(argv)
    config = ReleaseMonitor.load_config(YAML.safe_load_file(options[:config] || File.join(gem_root, "config/upstream_releases.yml")))
    current = options[:current] || gemspec_target(gem_root) or raise OptionParser::InvalidArgument, "no current Mastodon version"
    snapshot = options[:snapshot] && File.file?(options[:snapshot]) ? JSON.parse(File.read(options[:snapshot])) : {}

    client ||= GhClient.new(config["repository"])
    errors = []
    fetch = lambda do |resource|
      client.list(resource)
    rescue ApiError => e
      errors << e.message
      nil
    end
    report = ReleaseMonitor.evaluate(releases: fetch.call("releases"), tags: fetch.call("tags"), config: config,
                                     current: current, snapshot: snapshot, errors: errors)

    File.write(options[:json], "#{JSON.pretty_generate(report)}\n") if options[:json]
    File.write(options[:write_snapshot], "#{JSON.pretty_generate(report['snapshot'])}\n") if options[:write_snapshot] && report["errors"].empty?
    File.write(options[:issue_preview], issue_preview(report)) if options[:issue_preview] && report["target"]
    out.puts ReleaseMonitor.markdown(report)

    case report["status"]
    when "incomplete" then INCOMPLETE
    when "review" then REVIEW
    else OK
    end
  rescue OptionParser::ParseError, ReleaseMonitor::ConfigError, JSON::ParserError, Psych::Exception, Errno::ENOENT => e
    err.puts "check-upstream-releases: #{e.message}"
    INVALID
  end

  def parse(argv)
    options = {}
    OptionParser.new do |o|
      o.banner = "Usage: bin/check-upstream-releases [options]"
      o.on("--current VERSION", "Mastodon version the gem targets (default: the gemspec's)") do |v|
        raise OptionParser::InvalidArgument, v unless v.match?(/\A\d+\.\d+\.\d+\z/)

        options[:current] = v
      end
      o.on("--config PATH", "Release lines (default: config/upstream_releases.yml)") { |v| options[:config] = v }
      o.on("--snapshot PATH", "Tag targets recorded by an earlier run") { |v| options[:snapshot] = v }
      o.on("--write-snapshot PATH", "Record tag targets for the next run (only from a complete feed)") { |v| options[:write_snapshot] = v }
      o.on("--json PATH", "Also write the report as JSON") { |v| options[:json] = v }
      o.on("--issue-preview PATH", "Write the upgrade issue that the release monitor would open to PATH (nothing remote)") { |v| options[:issue_preview] = v }
    end.parse!(argv)
    raise OptionParser::NeedlessArgument, argv.join(" ") unless argv.empty?

    options
  end

  def gemspec_target(gem_root)
    spec = Gem::Specification.load(File.join(gem_root, "newsmast_mastodon.gemspec"))
    spec&.metadata&.fetch("mastodon_version_requirement", nil)
  end

  def issue_preview(report)
    "Issue (preview only, nothing was written)\nKey: #{report['issue_key']}\nTitle: #{ReleaseMonitor.issue_title(report)}\n\n" \
      "#{ReleaseMonitor.issue_body(report)}"
  end
end
