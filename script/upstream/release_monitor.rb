# frozen_string_literal: true

require "digest"
require "json"

# What upstream Mastodon has released since the version this gem targets.
# Pure logic over GitHub API data (releases and tags of the upstream
# repository); bin/check-upstream-releases fetches it. Nothing here writes
# anywhere: write_release_issues.rb writes the issues described here.
#
# An incomplete feed (a failed or truncated API read) never produces an
# all-clear result.
module ReleaseMonitor
  STABLE = /\Av(\d+)\.(\d+)\.(\d+)\z/
  PRERELEASE = /\Av(\d+)\.(\d+)\.(\d+)-[0-9A-Za-z.-]+\z/
  ISSUE_KEY_PREFIX = "newsmast-mastodon-upgrade"
  BEGIN_MARK = "<!-- release-monitor:begin (generated; edits here are replaced) -->"
  END_MARK = "<!-- release-monitor:end -->"

  class ConfigError < StandardError; end

  module_function

  # config: the parsed config/upstream_releases.yml.
  def load_config(config)
    raise ConfigError, "config: expected version 1" unless config.is_a?(Hash) && config["version"] == 1

    repository = config["repository"].to_s
    raise ConfigError, "config: repository must be owner/name" unless repository.match?(%r{\A[\w.-]+/[\w.-]+\z})

    lines = ->(key) { Array(config[key]).map(&:to_s) }
    (lines.call("tracked_lines") + lines.call("maintenance_lines")).each do |line|
      raise ConfigError, "config: #{line.inspect} is not a MAJOR.MINOR line" unless line.match?(/\A\d+\.\d+\z/)
    end
    raise ConfigError, "config: tracked_lines is empty" if lines.call("tracked_lines").empty?
    overlap = lines.call("tracked_lines") & lines.call("maintenance_lines")
    raise ConfigError, "config: #{overlap.join(', ')} both tracked and maintenance" if overlap.any?

    { "repository" => repository, "tracked_lines" => lines.call("tracked_lines"),
      "maintenance_lines" => lines.call("maintenance_lines") }
  end

  # releases, tags: arrays from the GitHub API (or nil when unavailable).
  # current: the Mastodon version the gem targets now ("4.7.7").
  # snapshot: { tag => commit } recorded by an earlier run, to spot moved tags.
  # errors: why the feed is incomplete (failed reads, truncated pages).
  def evaluate(releases:, tags:, config:, current:, snapshot: {}, errors: [])
    errors = Array(errors).dup
    errors << "the releases feed is unavailable" if releases.nil?
    errors << "the tags feed is unavailable" if tags.nil?
    releases = Array(releases).reject { |r| r["draft"] }
    tags = Array(tags)
    tag_commits = tags.to_h { |t| [ t["name"], t.dig("commit", "sha") ] }
    release_by_tag = releases.to_h { |r| [ r["tag_name"], r ] }
    current_version = Gem::Version.new(current)

    stable = (tag_commits.keys | release_by_tag.keys).grep(STABLE).sort_by { |tag| version(tag) }
    prereleases = (tag_commits.keys | release_by_tag.keys).grep(PRERELEASE).sort_by { |tag| version(tag) }
                                                       .select { |tag| version(tag) > current_version }
    tracked = config["tracked_lines"]
    newer = stable.select { |tag| version(tag) > current_version }

    candidates = newer.select { |tag| tracked.include?(line(tag)) }
    target = candidates.last
    intermediate = target ? candidates[0...-1] : []
    untracked_lines = newer.map { |tag| line(tag) }.uniq.reject { |l| tracked.include?(l) || config["maintenance_lines"].include?(l) }
                           .select { |l| Gem::Version.new(l) > Gem::Version.new(line("v#{current}")) }

    maintenance = config["maintenance_lines"].filter_map do |l|
      latest = stable.select { |tag| line(tag) == l }.last
      { "line" => l, "latest" => latest, "release" => release_entry(latest, release_by_tag, tag_commits) } if latest
    end

    flags = []
    (candidates + maintenance.map { |m| m["latest"] }).uniq.each do |tag|
      release = release_by_tag[tag]
      if release.nil?
        flags << flag("missing_release", tag, "#{tag} is tagged but has no GitHub release (no release notes yet)")
      elsif release["body"].to_s.strip.empty?
        flags << flag("missing_notes", tag, "#{tag} has a GitHub release with empty notes")
      end
      flags << flag("release_without_tag", tag, "#{tag} has a release but no tag in the feed") unless tag_commits.key?(tag)
      flags << flag("prerelease_marked", tag, "#{tag} is a stable version but its release is marked prerelease") if release&.dig("prerelease")
    end
    snapshot.to_h.each do |tag, commit|
      next unless tag_commits.key?(tag) && tag_commits[tag] != commit

      flags << flag("tag_moved", tag, "#{tag} now points to #{tag_commits[tag]}, not #{commit} as recorded on an earlier run")
    end
    untracked_lines.each do |l|
      flags << flag("untracked_line", "v#{l}", "Mastodon #{l} has stable releases but is not in tracked_lines; review config/upstream_releases.yml")
    end

    status =
      if errors.any? then "incomplete"
      elsif flags.any? { |f| f["kind"] == "tag_moved" } then "review"
      elsif target || flags.any? then "action"
      else "up_to_date"
      end

    {
      "schema_version" => 1,
      "repository" => config["repository"],
      "current" => current,
      "status" => status,
      "target" => target && release_entry(target, release_by_tag, tag_commits),
      "intermediate" => intermediate.map { |tag| release_entry(tag, release_by_tag, tag_commits) },
      "maintenance" => maintenance,
      "prereleases" => prereleases,
      "flags" => flags,
      "errors" => errors,
      "issue_key" => target && issue_key(target),
      # Tag targets to compare with on the next run.
      "snapshot" => tag_commits.select { |tag, _| tag.match?(STABLE) && (tracked + config["maintenance_lines"]).include?(line(tag)) }
                               .sort.to_h
    }
  end

  def version(tag) = Gem::Version.new(tag.delete_prefix("v").sub("-", ".pre."))

  def line(tag) = tag.delete_prefix("v").split(".").first(2).join(".")

  def flag(kind, tag, message) = { "kind" => kind, "tag" => tag, "message" => message }

  def release_entry(tag, release_by_tag, tag_commits)
    release = release_by_tag[tag]
    { "tag" => tag, "commit" => tag_commits[tag], "url" => release&.dig("html_url"),
      "published_at" => release&.dig("published_at"), "notes" => !release.to_h["body"].to_s.strip.empty?,
      "security" => security?(release.to_h["body"]) }
  end

  # Whether release notes mention a security fix.
  def security?(body) = body.to_s.match?(/\bsecurity\b|\bCVE-\d{4}-\d+|\bGHSA-[\w-]+/i)

  # One stable key per upgrade target, so a replayed feed updates the same
  # issue instead of opening another.
  def issue_key(target) = "#{ISSUE_KEY_PREFIX}:#{target}"

  def issue_title(report) = "Upgrade to Mastodon #{report.dig('target', 'tag')&.delete_prefix('v')}"

  # The issues a report asks for: one for the upgrade target, and one for each
  # newer release line that nobody decided on yet. None from an incomplete
  # feed, which may name the wrong target.
  def issues(report)
    return [] if report["errors"].any?

    target = { "key" => report["issue_key"], "title" => issue_title(report), "text" => markdown(report) } if report["target"]
    lines = report["flags"].select { |f| f["kind"] == "untracked_line" }.map do |f|
      line = f["tag"].delete_prefix("v")
      { "key" => "#{ISSUE_KEY_PREFIX}:line-#{line}", "title" => "Decide whether to support Mastodon #{line}", "text" => <<~MARKDOWN }
        ## Mastodon #{line} is released

        [`#{report['repository']}`](https://github.com/#{report['repository']}/releases) has stable releases on the #{line} line, which this
        gem doesn't follow. It targets Mastodon #{report['current']}.

        To follow it, add `"#{line}"` to `tracked_lines` in `config/upstream_releases.yml`. The monitor then opens an issue for the upgrade.
        Close this issue once that is decided.

      MARKDOWN
    end
    [ target, *lines ].compact
  end

  # The issue body for a report: the generated section between markers,
  # with everything outside it (human notes) kept from the existing body.
  # GitHub's editor saves Windows line endings, which are not a change.
  def issue_body(report, existing = nil, issue: { "key" => report["issue_key"], "text" => markdown(report) })
    existing = existing.to_s.gsub("\r\n", "\n")
    generated = "#{BEGIN_MARK}\n<!-- #{issue['key']} -->\n#{issue['text']}#{END_MARK}"
    return "#{generated}\n\n## Notes\n\n_Add notes below this line; the monitor keeps them._\n" if existing.empty?

    pattern = /#{Regexp.escape(BEGIN_MARK)}.*?#{Regexp.escape(END_MARK)}/m
    existing.match?(pattern) ? existing.sub(pattern) { generated } : "#{generated}\n\n#{existing}"
  end

  def markdown(report)
    md = +"## Upstream Mastodon releases (#{report['repository']})\n\n"
    md << "Gem targets Mastodon #{report['current']}. Status: **#{report['status']}**.\n\n"
    if report["errors"].any?
      md << "**The feed is incomplete, so this is not an all-clear:**\n\n#{report['errors'].map { |e| "- #{e}\n" }.join}\n"
    end
    if (target = report["target"])
      md << "### Upgrade target: #{entry_line(target)}\n\n"
      md << "Issue key: `#{report['issue_key']}`\n\n"
      if report["intermediate"].any?
        md << "Intermediate releases (read each one's notes and upgrade steps):\n\n"
        report["intermediate"].each { |e| md << "- #{entry_line(e)}\n" }
        md << "\n"
      end
    elsif report["errors"].any?
      md << "Newer releases are unknown until the feed can be read.\n\n"
    else
      md << "No newer stable release on the tracked lines.\n\n"
    end
    if report["flags"].any?
      md << "### Needs human review\n\n#{report['flags'].map { |f| "- #{f['message']}\n" }.join}\n"
    end
    if report["maintenance"].any?
      md << "### Maintenance lines (not upgrade targets)\n\n"
      report["maintenance"].each { |m| md << "- #{m['line']}: #{entry_line(m['release'])}\n" }
      md << "\n"
    end
    md << "Prereleases ignored: #{report['prereleases'].join(', ')}\n\n" if report["prereleases"].any?
    md
  end

  def entry_line(entry)
    parts = [ entry["url"] ? "[#{entry['tag']}](#{entry['url']})" : entry["tag"] ]
    parts << "commit `#{entry['commit'][0, 12]}`" if entry["commit"]
    parts << "published #{entry['published_at']}" if entry["published_at"]
    parts << (entry["notes"] ? "notes" : "**no notes**")
    parts << "**mentions security fixes**" if entry["security"]
    parts.join(", ")
  end
end
