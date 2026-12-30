# frozen_string_literal: true

# Fails when code or behaviour changed without a CHANGELOG.md entry.
#
#   BASE_SHA=... LABELS='["no-changelog"]' ruby script/ci/changelog_policy.rb
#
# Compares HEAD with its merge base with BASE_SHA. LABELS holds the pull
# request's labels as a JSON array. Used by the `changelog-policy` job and, so
# that a pull request without an entry doesn't start the long jobs, by
# `verification-scope`. Standard library only.

require "json"
require "open3"

module ChangelogPolicy
  CODE = %r{\A(?:app/|lib/|bin/|db/|spec/|Gemfile|newsmast_mastodon\.gemspec|Rakefile|\.github/workflows)}
  LABEL = "no-changelog"
  NO_COMMIT = "0" * 40

  module_function

  # The changed code files that ask for an entry which isn't there.
  def missing_for(changed_files:, labels:)
    return [] if labels.include?(LABEL) || changed_files.include?("CHANGELOG.md")

    changed_files.grep(CODE)
  end

  def run(env: ENV, out: $stdout)
    labels = env["LABELS"].to_s.empty? ? [] : JSON.parse(env["LABELS"])
    if labels.include?(LABEL)
      out.puts "Skipped: the pull request is labelled #{LABEL}."
      return 0
    end

    base = env["BASE_SHA"].to_s
    if base.empty? || base == NO_COMMIT
      out.puts "No previous commit to compare against."
      return 0
    end

    diff, error, status = Open3.capture3("git", "diff", "--name-only", "#{base}...HEAD")
    unless status.success?
      out.puts "::error::Can't tell what changed since #{base}: #{error.strip}"
      return 2
    end

    missing = missing_for(changed_files: diff.lines(chomp: true), labels: labels)
    if missing.empty?
      out.puts "Changelog policy: OK"
      return 0
    end

    out.puts "::error::CHANGELOG.md must be updated when code or behaviour changes. Add an entry under Unreleased, or the #{LABEL} label."
    out.puts "Changed code files:", missing
    1
  end
end

exit ChangelogPolicy.run if $PROGRAM_NAME == __FILE__
