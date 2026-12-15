# frozen_string_literal: true

# Picks the released engine versions an upgrade is rehearsed from, for the
# database job in .github/workflows/upgrade-verification.yml:
#
# - the newest release for an earlier Mastodon version (the usual upgrade), and
# - the newest release of the newest maintenance line in
#   config/upstream_releases.yml. Consecutive Mastodon patch releases often
#   change no schema at all (4.7.6 to 4.7.7 didn't), so without it the job
#   could pass without running one migration.
#
#   ruby script/upgrade/previous_release.rb --target 4.7.7 [--tag vX.Y.Z.N]
#
# Prints a JSON array of { tag, gem_version, mastodon_version, revision }. --tag
# rehearses that release only. Exit status: 0, or 2 when there is nothing to
# rehearse from (never an empty list).

require "json"
require "open3"
require "optparse"
require "yaml"

module PreviousRelease
  # Signed release tags only. Older three-part tags predate the release flow.
  TAG = /\Av(\d+\.\d+\.\d+)\.(\d+)\z/

  class Error < StandardError; end

  module_function

  def select(tags:, target:, maintenance_lines:, only: nil)
    raise Error, "#{target.inspect} is not a Mastodon version (X.Y.Z)" unless target.to_s.match?(/\A\d+\.\d+\.\d+\z/)

    goal = Gem::Version.new(target)
    releases = tags.filter_map do |tag|
      match = TAG.match(tag)
      next unless match && Gem::Version.new(match[1]) < goal

      { "tag" => tag, "gem_version" => tag.delete_prefix("v"), "mastodon_version" => match[1] }
    end.sort_by { |release| Gem::Version.new(release["gem_version"]) }

    if only
      chosen = releases.find { |release| release["tag"] == only }
      raise Error, "#{only} is not a release tag for a Mastodon version before #{target}" unless chosen

      return [ chosen ]
    end
    raise Error, "no release tag (vX.Y.Z.N) for a Mastodon version before #{target}" if releases.empty?

    line = maintenance_lines.map(&:to_s).select { |l| Gem::Version.new(l) < Gem::Version.new(minor(target)) }
                            .sort_by { |l| Gem::Version.new(l) }.reverse
                            .find { |l| releases.any? { |r| minor(r["mastodon_version"]) == l } }
    older = releases.reverse.find { |release| minor(release["mastodon_version"]) == line }
    [ releases.last, older ].compact.uniq
  end

  def minor(version) = version.split(".").first(2).join(".")

  def run(argv, root: File.expand_path("../..", __dir__), out: $stdout, err: $stderr)
    options = {}
    OptionParser.new do |o|
      o.on("--target VERSION") { |v| options[:target] = v }
      o.on("--tag TAG") { |v| options[:only] = v unless v.strip.empty? }
    end.parse!(argv)

    config = YAML.safe_load_file(File.join(root, "config/upstream_releases.yml"))
    releases = select(tags: git(root, "tag", "--list", "v*").split, target: options[:target],
                      maintenance_lines: Array(config["maintenance_lines"]), only: options[:only])
    # What Bundler locks for `tag:`. For an annotated tag, which every release
    # is, that is the tag object and not the commit it points to.
    releases.each { |release| release["revision"] = git(root, "rev-parse", "--verify", "refs/tags/#{release['tag']}").strip }
    out.puts JSON.generate(releases)
    0
  rescue OptionParser::ParseError, Error, Errno::ENOENT, Psych::Exception => e
    err.puts "::error::#{e.message}"
    2
  end

  def git(root, *args)
    output, error, status = Open3.capture3("git", "-C", root, *args)
    raise Error, "git #{args.first} failed: #{error.strip}" unless status.success?

    output
  end
end

exit PreviousRelease.run(ARGV.dup) if $PROGRAM_NAME == __FILE__
