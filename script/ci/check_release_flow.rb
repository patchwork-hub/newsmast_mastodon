# frozen_string_literal: true

# Checks a pull request against the release flow (docs/release-flow.md).
#
#   ruby script/ci/check_release_flow.rb BASE_REF HEAD_REF BASE_SHA [HEAD_SHA]
#
# PR_LABELS may hold the pull request's labels as a JSON array. Tags are read
# from the local clone, so check out with full history and tags.

require "json"
require "open3"
require_relative "release_flow"

base_ref, head_ref, base_sha, head_sha = ARGV
abort "usage: check_release_flow.rb BASE_REF HEAD_REF BASE_SHA [HEAD_SHA]" unless base_ref && head_ref && base_sha
head_sha ||= "HEAD"

def git(*args)
  out, err, status = Open3.capture3("git", *args)
  raise "git #{args.join(' ')} failed: #{err}" unless status.success?

  # CHANGELOG.md is UTF-8 whatever the runner's locale.
  out.force_encoding(Encoding::UTF_8)
end

def file_at(sha, path)
  git("show", "#{sha}:#{path}")
end

def version_at(sha)
  file_at(sha, "lib/newsmast_mastodon/version.rb")[/VERSION\s*=\s*"([^"]+)"/, 1]
end

# Compare against the merge base, so commits that reached the base branch after
# this branch was cut don't count as changes made here.
merge_base = git("merge-base", base_sha, head_sha).strip

result = ReleaseFlow.check(
  base_ref: base_ref,
  head_ref: head_ref,
  base_version: version_at(merge_base),
  head_version: version_at(head_sha),
  base_changelog: file_at(merge_base, "CHANGELOG.md"),
  head_changelog: file_at(head_sha, "CHANGELOG.md"),
  tags: git("tag", "--list").split("\n"),
  labels: JSON.parse(ENV.fetch("PR_LABELS", "[]"))
)

result.notices.each { |n| puts "::notice::#{n}" }
if result.ok?
  puts "Release flow: OK (#{head_ref} -> #{base_ref})"
else
  result.errors.each { |e| puts "::error::#{e}" }
  puts "See docs/release-flow.md."
  exit 1
end
