# frozen_string_literal: true

# Brings the newest release into main through a pull request, because main
# refuses direct pushes (.github/rulesets/main.json). Run by the `sync-main` job
# of the `Verify release tag` workflow:
#   ruby script/release/sync_main.rb --tag v4.7.7.1 --sha "$GITHUB_SHA" --wait 2700
#
# The branch release-sync/<tag> points to the released commit itself, so the
# pull request holds exactly the release. Running it again continues with the
# same branch and pull request. It never merges past a rule: until GitHub
# allows the merge it waits, and then leaves the pull request to a maintainer.
#
# Exit status: 0 main has the release (or doesn't need it), 1 not merged, 2
# invalid invocation or a GitHub API error.

require "json"
require "open3"
require "optparse"

module SyncMain
  TAG = /\Av\d+(?:\.\d+){3}\z/
  GUIDE = "docs/internal/mastodon-upgrade/release.md"

  class ApiError < StandardError; end
  class NotMerged < StandardError; end

  Response = Struct.new(:body, :status, :error) do
    def ok? = error.nil?
  end

  # Talks to GitHub through the gh CLI, with the token in GH_TOKEN.
  class GhClient
    def initialize(repo)
      @repo = repo
    end

    def request(method, path, fields = {})
      args = fields.flat_map { |name, value| [ "-f", "#{name}=#{value}" ] }
      out, err, status = Open3.capture3("gh", "api", "--method", method, "repos/#{@repo}/#{path}", *args)
      body = begin
        JSON.parse(out)
      rescue JSON::ParserError
        nil
      end
      status.success? ? Response.new(body, 200) : Response.new(body, err[/HTTP (\d{3})/, 1].to_i, err.strip)
    end

    def tags
      out, err, status = Open3.capture3("gh", "api", "--paginate", "repos/#{@repo}/tags?per_page=100", "--jq", ".[].name")
      raise ApiError, "Could not list the tags: #{err.strip}" unless status.success?

      out.split("\n")
    end
  end

  module_function

  def run(argv, env: ENV, out: $stdout, client: nil, sleeper: ->(seconds) { sleep(seconds) },
          clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
    options = parse(argv, env)
    client ||= GhClient.new(options[:repo])
    tag = options[:tag]

    # A patch on an older line doesn't go to main.
    newest = client.tags.grep(TAG).max_by { |name| Gem::Version.new(name.delete_prefix("v")) }
    unless newest == tag
      out.puts "::notice::#{tag} is not the newest release (#{newest || 'none'}); main is left as it is."
      return 0
    end
    if %w[identical behind].include?(get(client, "compare/main...#{options[:sha]}").fetch("status"))
      out.puts "main already contains #{tag}."
      return 0
    end

    branch = "release-sync/#{tag}"
    prepare_branch(client, branch, options[:sha])
    pull = pull_request(client, branch, tag, options)
    out.puts "Pull request: #{pull['html_url']}"
    merge(client, pull, tag, options, out, sleeper, clock)
    client.request("DELETE", "git/refs/heads/#{branch}") # a leftover branch does no harm
    out.puts "Merged #{tag} into main."
    0
  rescue NotMerged => e
    out.puts "::error::#{e.message} See #{GUIDE}."
    1
  rescue OptionParser::ParseError, ApiError, KeyError => e
    out.puts "::error::#{e.message}"
    2
  end

  def parse(argv, env)
    options = { repo: env["GH_REPO"], wait: 0, interval: 30 }
    OptionParser.new do |o|
      o.on("--tag TAG") { |v| options[:tag] = v }
      o.on("--sha SHA") { |v| options[:sha] = v }
      o.on("--wait SECONDS", Integer) { |v| options[:wait] = v }
      o.on("--interval SECONDS", Integer) { |v| options[:interval] = v }
    end.parse!(argv)
    raise OptionParser::MissingArgument, "GH_REPO" if options[:repo].to_s.empty?
    raise OptionParser::InvalidArgument, "--tag must be vX.Y.Z.N" unless options[:tag].to_s.match?(TAG)
    raise OptionParser::InvalidArgument, "--sha must be a full 40-character commit SHA" unless options[:sha].to_s.match?(/\A\h{40}\z/)

    options
  end

  def get(client, path)
    response = client.request("GET", path)
    raise ApiError, "Could not read #{path}: #{response.error}" unless response.ok?

    response.body
  end

  def prepare_branch(client, branch, sha)
    created = client.request("POST", "git/refs", "ref" => "refs/heads/#{branch}", "sha" => sha)
    return if created.ok?

    existing = client.request("GET", "git/ref/heads/#{branch}")
    raise ApiError, "Could not create #{branch}: #{created.error}. MAIN_SYNC_TOKEN needs Contents and Workflows write." unless existing.ok?
    return if existing.body.dig("object", "sha") == sha

    raise NotMerged, "#{branch} exists but isn't at the released commit. Delete it and run this job again."
  end

  def pull_request(client, branch, tag, options)
    owner = options[:repo].split("/").first
    open = get(client, "pulls?state=open&base=main&head=#{owner}:#{branch}").first
    return open if open

    body = "Brings the release #{tag} (#{options[:sha]}) into `main`. Opened by the `Verify release tag` workflow, which " \
           "merges it as soon as GitHub allows. If it doesn't, see `#{GUIDE}`. Merge it with a merge commit, not squashed."
    created = client.request("POST", "pulls", "title" => "Merge release #{tag} into main", "head" => branch, "base" => "main", "body" => body)
    return created.body if created.ok?

    raise ApiError, "Could not open the pull request: #{created.error}. MAIN_SYNC_TOKEN needs Pull requests write."
  end

  # GitHub decides: it refuses until the rules of main are met. `sha` makes it
  # refuse too if the branch moved away from the release.
  def merge(client, pull, tag, options, out, sleeper, clock)
    path = "pulls/#{pull.fetch('number')}"
    deadline = clock.call + options[:wait]
    loop do
      merged = client.request("PUT", "#{path}/merge", "merge_method" => "merge", "sha" => options[:sha],
                                                      "commit_title" => "Merge release #{tag} into main")
      return if merged.ok?

      current = get(client, path)
      return if current["merged"] # by a maintainer, or by a request whose answer got lost

      stop = stop_reason(current, client, options[:sha])
      raise NotMerged, "#{pull['html_url']} was not merged: #{stop}." if stop
      if clock.call + options[:interval] > deadline
        raise NotMerged, "#{pull['html_url']} could not be merged in time (#{merged.error}). Merge it by hand with a merge commit."
      end

      out.puts "Not mergeable yet (#{merged.error}). Waiting #{options[:interval]}s."
      sleeper.call(options[:interval])
    end
  end

  # What waiting won't change.
  def stop_reason(pull, client, sha)
    return "it was closed" if pull["state"] == "closed"
    return "its branch is no longer at the released commit" unless pull.dig("head", "sha") == sha
    return "it conflicts with main" if pull["mergeable"] == false

    runs = get(client, "commits/#{sha}/check-runs?check_name=ci-ok&filter=latest").fetch("check_runs")
    failed = runs.find { |run| run["status"] == "completed" && run["conclusion"] != "success" }
    "ci-ok concluded #{failed['conclusion']}" if failed
  end
end

exit SyncMain.run(ARGV.dup) if $PROGRAM_NAME == __FILE__
