# frozen_string_literal: true

# Release flow rules checked on every pull request (docs/release-flow.md).
# Pure logic: script/ci/check_release_flow.rb gathers the inputs from git.
module ReleaseFlow
  RELEASE_BRANCH = /\Amastodon-(\d+\.\d+\.\d+)\z/
  VERSION = /\A(\d+)\.(\d+)\.(\d+)\.(\d+)\z/
  HISTORY_EDIT_LABEL = "release-history-edit"

  Result = Struct.new(:errors, :notices) do
    def ok? = errors.empty?
  end

  module_function

  # base_ref / head_ref: branch names. *_version: NewsmastMastodon::VERSION at
  # the base and head commits. *_changelog: CHANGELOG.md text. tags: existing
  # tag names. labels: the pull request's labels.
  def check(base_ref:, head_ref:, base_version:, head_version:, base_changelog:, head_changelog:, tags:, labels: [])
    errors = []
    notices = []

    check_branch_names(base_ref, head_ref, errors)
    check_line(base_ref, head_version, errors)
    # main takes released versions from the release lines, so a pull request
    # into it may bring a version that is already tagged.
    if base_version != head_version && base_ref != "main"
      check_version_change(base_version, head_version, head_changelog, tags, errors)
    end
    check_released_history(base_changelog, head_changelog, tags, labels, errors, notices)

    Result.new(errors, notices)
  end

  def check_branch_names(base_ref, head_ref, errors)
    if base_ref.start_with?("mastodon-") && !base_ref.match?(RELEASE_BRANCH)
      errors << "This pull request targets `#{base_ref}`, which is not a release branch. " \
                "Release branches are named `mastodon-X.Y.Z` (one per Mastodon version); gem patch " \
                "levels are tags, not branches. Change the base to `#{suggested_branch(base_ref)}`."
    end

    if head_ref.start_with?("mastodon-") && !head_ref.match?(RELEASE_BRANCH)
      errors << "The source branch `#{head_ref}` starts with `mastodon-`, a prefix reserved for release " \
                "branches. Rename it with a `feat/`, `fix/`, `docs/` or `chore/` prefix and reopen the pull request."
    end
  end

  def check_line(base_ref, head_version, errors)
    line = base_ref[RELEASE_BRANCH, 1] or return
    return if line_of(head_version) == line

    errors << "`#{base_ref}` is the release branch for Mastodon #{line}, but this pull request sets " \
              "NewsmastMastodon::VERSION to #{head_version}. Versions on this branch must be #{line}.N."
  end

  def check_version_change(base_version, head_version, head_changelog, tags, errors)
    base = parse(base_version)
    head = parse(head_version)
    unless base && head
      errors << "NewsmastMastodon::VERSION must be X.Y.Z.N (base #{base_version.inspect}, head #{head_version.inspect})."
      return
    end

    if head.first(3) == base.first(3)
      expected = "#{line_of(base_version)}.#{base[3] + 1}"
      unless head_version == expected
        errors << "NewsmastMastodon::VERSION goes from #{base_version} to #{head_version}. A release on the " \
                  "same Mastodon line raises the patch level by exactly one: use #{expected}."
      end
    elsif (head.first(3) <=> base.first(3)) == -1
      errors << "NewsmastMastodon::VERSION goes back from #{base_version} to #{head_version}."
    elsif head[3] != 0
      errors << "The first release for Mastodon #{line_of(head_version)} must be #{line_of(head_version)}.0, not #{head_version}."
    end

    if tags.include?("v#{head_version}")
      errors << "v#{head_version} is already released. Use the next patch level."
    end

    unless head_changelog.match?(/^## \[#{Regexp.escape(head_version)}\] - \d{4}-\d{2}-\d{2}$/)
      errors << "A release pull request must turn Unreleased into a dated `## [#{head_version}] - YYYY-MM-DD` " \
                "entry in CHANGELOG.md."
    end

    unreleased = section(head_changelog, "Unreleased")
    if unreleased && !unreleased.strip.empty?
      errors << "CHANGELOG.md still has entries under `## [Unreleased]`. A release pull request moves them " \
                "into the #{head_version} entry."
    end
  end

  # A released version's CHANGELOG entry is the record of what that tag
  # contains, so it must not change after the tag exists.
  def check_released_history(base_changelog, head_changelog, tags, labels, errors, notices)
    changed = released_versions(tags).select do |version|
      before = section(base_changelog, version)
      before && section(head_changelog, version) != before
    end
    return if changed.empty?

    list = changed.map { |v| "`#{v}`" }.join(", ")
    if labels.include?(HISTORY_EDIT_LABEL)
      notices << "Released CHANGELOG entries changed (#{list}); allowed by the `#{HISTORY_EDIT_LABEL}` label."
    else
      errors << "This pull request changes the CHANGELOG entries of released versions (#{list}). Released " \
                "entries describe what their tag contains; add new notes under Unreleased instead. If the " \
                "edit is a deliberate correction, a maintainer can add the `#{HISTORY_EDIT_LABEL}` label."
    end
  end

  def released_versions(tags)
    tags.filter_map { |t| t.delete_prefix("v") if t.start_with?("v") && t.delete_prefix("v").match?(VERSION) }
  end

  # Text of a `## [name]` section, heading line excluded; nil when absent.
  def section(changelog, name)
    start = changelog =~ /^## \[#{Regexp.escape(name)}\][^\n]*\n/ or return nil
    rest = changelog[(start + Regexp.last_match[0].length)..]
    rest[/\A.*?(?=^## \[|\z)/m]
  end

  def parse(version)
    m = version.to_s.match(VERSION) or return nil
    m.captures.map(&:to_i)
  end

  def line_of(version)
    version.to_s.split(".").first(3).join(".")
  end

  def suggested_branch(ref)
    line = ref[/\Amastodon-v?(\d+\.\d+\.\d+)/, 1]
    line ? "mastodon-#{line}" : "the mastodon-X.Y.Z branch for your Mastodon version"
  end
end
