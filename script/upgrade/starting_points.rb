# frozen_string_literal: true

# Picks the releases that the database upgrade is rehearsed from, for the
# database job in .github/workflows/upgrade-verification.yml:
#
# - what script/upgrade/previous_release.rb picks: releases for an earlier
#   Mastodon, for an upgrade of Mastodon;
# - the newest release for the same Mastodon, for an update of only this gem; and
# - every release that config/deployed_releases.yml says is deployed.
#
#   ruby script/upgrade/starting_points.rb --target 4.7.7 --candidate COMMIT [--tag vX.Y.Z.N]
#
# Prints a JSON array of { tag, gem_version, mastodon_version, revision, commit,
# roles }. A release has one entry, with every role it has. --tag rehearses that
# release only. Exit status: 0, or 2 when there is nothing to rehearse from or a
# deployed release can't be what the list says.

require "date"
require "json"
require "optparse"
require "yaml"
require_relative "previous_release"

module StartingPoints
  DEPLOYMENTS = "config/deployed_releases.yml"
  KEYS = %w[name gem_tag gem_commit mastodon_version confirmed_by confirmed_on].freeze
  COMMIT = /\A\h{40}\z/

  class Error < StandardError; end

  Selection = Struct.new(:points, :notices)

  module_function

  # releases: every release, see .releases. upstream: the tags that
  # PreviousRelease picked. deployments: the entries of DEPLOYMENTS. A release
  # for the same Mastodon must be an ancestor of the candidate, because a later
  # one can have migrations that the candidate doesn't know.
  def select(releases:, upstream:, deployments:, target:, candidate:, only: nil, today: Date.today)
    check(deployments, releases, today)
    notices = []
    roles = Hash.new { |hash, tag| hash[tag] = [] }
    upstream.each_with_index { |tag, index| roles[tag] << (index.zero? ? "previous_release" : "maintenance_line") }

    known = releases.to_h { |release| [ release["tag"], release ] }
    same = releases.select { |release| release["mastodon_version"] == target && release["commit"] != candidate && release["ancestor"] }.max_by { |release| Gem::Version.new(release["gem_version"]) }
    same ? roles[same["tag"]] << "same_mastodon" : notices << "There is no earlier release for Mastodon #{target}, so an update of only the gem isn't rehearsed."

    notices << "No deployed release is confirmed in #{DEPLOYMENTS}, so no result says anything about a deployment." if deployments.empty?
    deployments.each do |deployment|
      reason = not_applicable(deployment, known.fetch(deployment["gem_tag"]), target, candidate)
      reason ? notices << reason : roles[deployment["gem_tag"]] << "deployed:#{deployment['name']}"
    end

    points = only ? [ requested(known[only], only, roles, target, candidate) ] : roles.map { |tag, names| known.fetch(tag).merge("roles" => names) }
    Selection.new(points.map { |point| point.except("ancestor") }, notices)
  end

  def not_applicable(deployment, release, target, candidate)
    name, version = deployment["name"], release["mastodon_version"]
    return "#{name} already has this commit, so there is nothing to rehearse for it." if deployment["gem_commit"] == candidate
    return "#{name} runs Mastodon #{version}, which is newer than #{target}, so it can't be upgraded to this commit." if newer?(version, target)

    "#{name} runs #{release['tag']}, which this commit doesn't contain, so it can't be upgraded to this commit." if version == target && !release["ancestor"]
  end

  def requested(release, tag, roles, target, candidate)
    raise Error, "#{tag} is not a release for Mastodon #{target} or earlier" if release.nil? || newer?(release["mastodon_version"], target)
    raise Error, "#{tag} is this commit, so there is nothing to rehearse" if release["commit"] == candidate

    raise Error, "this commit doesn't contain #{tag}, so it can't be upgraded to this commit" if release["mastodon_version"] == target && !release["ancestor"]

    release.merge("roles" => [ "requested", *roles.fetch(tag, []) ])
  end

  def newer?(version, target) = Gem::Version.new(version) > Gem::Version.new(target)

  # A wrong entry must not become evidence about a deployment.
  def check(deployments, releases, today)
    raise Error, "#{DEPLOYMENTS}: an entry is not a mapping" unless deployments.all?(Hash)

    deployments.each do |entry|
      name = entry["name"]
      raise Error, "#{DEPLOYMENTS}: name must be lowercase letters, numbers and dashes, not #{name.inspect}" unless name.to_s.match?(/\A[a-z0-9-]+\z/)

      problem = problem(entry, releases.find { |release| release["tag"] == entry["gem_tag"] }, today)
      raise Error, "#{name}: #{problem}" if problem
    end
    twice = deployments.map { |entry| entry["name"] }.tally.find { |_, count| count > 1 }
    raise Error, "#{twice.first} is listed twice in #{DEPLOYMENTS}" if twice
  end

  def problem(entry, release, today)
    tag, commit, mastodon = entry.values_at("gem_tag", "gem_commit", "mastodon_version")
    unknown = entry.keys - KEYS
    if unknown.any? then "unknown key #{unknown.join(', ')}"
    elsif entry["confirmed_by"].to_s.strip.empty? then "confirmed_by is missing"
    # One day of grace: the runner's clock is in UTC.
    elsif !entry["confirmed_on"].is_a?(Date) || entry["confirmed_on"] > today + 1 then "confirmed_on must be a date that isn't in the future"
    elsif !commit.to_s.match?(COMMIT) then "gem_commit must be a full commit ID"
    elsif release.nil? then "#{tag} is not a release tag (vX.Y.Z.N) of this repository"
    elsif release["commit"] != commit then "#{tag} is commit #{release['commit']}, not #{commit}"
    elsif release["mastodon_version"] != mastodon.to_s then "#{tag} is for Mastodon #{release['mastodon_version']}, not #{mastodon}"
    end
  end

  def run(argv, root: File.expand_path("../..", __dir__), out: $stdout, err: $stderr)
    options = {}
    OptionParser.new do |o|
      o.on("--target VERSION") { |value| options[:target] = value }
      o.on("--candidate COMMIT", COMMIT) { |value| options[:candidate] = value }
      o.on("--tag TAG") { |value| options[:only] = value unless value.strip.empty? }
    end.parse!(argv)
    %i[target candidate].each { |name| raise OptionParser::MissingArgument, "--#{name}" unless options[name] }

    found = resolve(root, **options)
    found.notices.each { |notice| err.puts "::notice::#{notice}" }
    out.puts JSON.generate(found.points)
    0
  rescue OptionParser::ParseError, Error, PreviousRelease::Error, Errno::ENOENT, Psych::Exception => e
    err.puts "::error::#{e.message}"
    2
  end

  # read: returns a file of the repository. before: ignores later tags.
  def resolve(root, target:, candidate:, only: nil, before: nil, read: ->(path) { File.read(File.join(root, path)) })
    releases = releases(root, candidate, before)
    lines = Array(YAML.safe_load(read.call("config/upstream_releases.yml"))["maintenance_lines"])
    upstream = PreviousRelease.select(tags: releases.map { |release| release["tag"] }, target: target, maintenance_lines: lines).map { |release| release["tag"] }
    select(releases: releases, upstream: upstream, deployments: deployments(read.call(DEPLOYMENTS)), target: target, candidate: candidate, only: only)
  end

  # The revision is what Bundler locks for `tag:`: for an annotated tag, which
  # every release is, the tag object. The commit is what it points to.
  def releases(root, candidate, before = nil)
    contained = PreviousRelease.git(root, "tag", "--list", "v*", "--merged", candidate).split
    PreviousRelease.git(root, "tag", "--list", "v*", "--format=%(refname:strip=2) %(creatordate:unix)").lines.filter_map do |line|
      tag, created = line.split
      match = PreviousRelease::TAG.match(tag) or next
      next if before && created.to_i > before.to_i

      revision, commit = [ "", "^{commit}" ].map { |suffix| PreviousRelease.git(root, "rev-parse", "--verify", "refs/tags/#{tag}#{suffix}").strip }
      { "tag" => tag, "gem_version" => tag.delete_prefix("v"), "mastodon_version" => match[1], "revision" => revision, "commit" => commit, "ancestor" => contained.include?(tag) }
    end
  end

  def deployments(text)
    data = YAML.safe_load(text, permitted_classes: [ Date ])
    entries = data["deployments"] if data.is_a?(Hash)
    raise Error, "#{DEPLOYMENTS} has no list of deployments" unless entries.is_a?(Array)

    entries
  end
end

exit StartingPoints.run(ARGV.dup) if $PROGRAM_NAME == __FILE__
