# frozen_string_literal: true

# Keeps one issue per upgrade target in this repository, from a report of
# bin/check-upstream-releases. Run by the `issues` job of the `Mastodon release
# monitor` workflow:
#   ruby script/upstream/write_release_issues.rb --report report.json [--dry-run]
#
# The repository is public, so anybody can write an issue with our key or title:
# only issues that GitHub Actions opened count. In those, only the generated
# section changes, never notes, labels or state. A closed issue is left alone
# and not opened again. If the existing issues can't all be read, nothing is
# written, so a failed read never makes a duplicate.
#
# Exit status: 0 done, 1 an issue could not be read or written, 2 invalid
# invocation or report.

require "json"
require "open3"
require "optparse"
require_relative "check_upstream_releases"
require_relative "release_monitor"

module WriteReleaseIssues
  BOT = "github-actions[bot]"
  LABEL = "mastodon-upgrade"
  STATUSES = %w[action review].freeze

  class ApiError < StandardError; end

  # Reads through the monitor's client, which reads every page or fails.
  class GhClient
    def initialize(repository)
      @repository = repository
      @reader = CheckUpstreamReleases::GhClient.new(repository, max_pages: 100)
    end

    def issues = @reader.list("issues", "state=all&").reject { |issue| issue.key?("pull_request") }

    def labels = @reader.list("labels").map { |label| label["name"] }

    def create(fields) = write("POST", "issues", fields)

    def update(number, fields) = write("PATCH", "issues/#{number}", fields)

    private

    # Not retried: a write whose answer got lost may have worked.
    def write(method, path, fields)
      out, err, status = Open3.capture3("gh", "api", "--method", method, "repos/#{@repository}/#{path}", "--input", "-",
                                        stdin_data: JSON.generate(fields))
      raise ApiError, "gh api #{method} #{path} failed: #{err.strip}" unless status.success?

      JSON.parse(out)
    end
  end

  module_function

  def run(argv, env: ENV, out: $stdout, client: nil)
    options = parse(argv, env)
    report = JSON.parse(File.read(options[:report]))
    raise OptionParser::InvalidArgument, "the report has no known schema" unless report.is_a?(Hash) && report["schema_version"] == 1
    unless STATUSES.include?(report["status"])
      out.puts "Status #{report['status']}: no issue to write."
      return 0
    end

    wanted = ReleaseMonitor.issues(report)
    if wanted.empty?
      out.puts "Nothing newer to open an issue for."
      return 0
    end

    client ||= GhClient.new(options[:repo])
    existing = client.issues.select { |issue| issue.dig("user", "login") == BOT }
    wanted.each { |issue| out.puts "- #{sync(client, issue, existing, report, options[:dry_run])}" }
    0
  rescue ApiError, CheckUpstreamReleases::ApiError => e
    out.puts "::error::#{e.message}"
    1
  rescue OptionParser::ParseError, JSON::ParserError, SystemCallError => e
    out.puts "::error::#{e.message}"
    2
  end

  def parse(argv, env)
    options = { repo: env["GH_REPO"] }
    OptionParser.new do |o|
      o.on("--report PATH", "The --json report of bin/check-upstream-releases") { |v| options[:report] = v }
      o.on("--dry-run", "Read the existing issues and say what would be written") { options[:dry_run] = true }
    end.parse!(argv)
    raise OptionParser::MissingArgument, "--report" unless options[:report]
    raise OptionParser::MissingArgument, "GH_REPO" if options[:repo].to_s.empty?

    options
  end

  def sync(client, issue, existing, report, dry_run)
    found = find(existing, issue)
    return create(client, issue, report, dry_run) unless found

    name = "#{issue['title']} (#{found['html_url']})"
    return "#{name}: closed, left as it is" if found["state"] == "closed"

    body = ReleaseMonitor.issue_body(report, found["body"], issue: issue)
    return "#{name}: up to date" if body == found["body"].to_s.gsub("\r\n", "\n")
    return "#{name}: would be updated" if dry_run

    client.update(found.fetch("number"), "body" => body)
    "#{name}: updated"
  end

  def create(client, issue, report, dry_run)
    return "#{issue['title']}: would be opened" if dry_run

    labels = client.labels & [ LABEL ] # only if the repository has it
    created = client.create("title" => issue["title"], "body" => ReleaseMonitor.issue_body(report, issue: issue), "labels" => labels)
    "#{issue['title']} (#{created['html_url']}): opened"
  end

  # By key, or by title when somebody removed the generated section.
  def find(existing, issue)
    mark = "<!-- #{issue['key']} -->"
    existing.find { |candidate| candidate["body"].to_s.include?(mark) } || existing.find { |candidate| candidate["title"] == issue["title"] }
  end
end

exit WriteReleaseIssues.run(ARGV.dup) if $PROGRAM_NAME == __FILE__
