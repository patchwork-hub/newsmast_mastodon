# frozen_string_literal: true

# The commits that a suite ran with, for its evidence:
#
#   ruby gem/script/ci/revisions.rb GEM HOST > revisions.json
#
# Standard library only.

require "json"
require "open3"

module Revisions
  module_function

  def commits(gem:, host:) = { "gem_commit" => commit(gem), "mastodon_commit" => commit(host) }

  # nil unless the directory is a checkout itself: an installed gem or an
  # exported host may be inside another repository.
  def commit(dir)
    return if dir.nil? || !File.exist?(File.join(dir, ".git"))

    output, _error, status = Open3.capture3("git", "-C", dir.to_s, "rev-parse", "--verify", "HEAD")
    output.strip if status.success?
  rescue SystemCallError
    nil
  end
end

puts JSON.pretty_generate(Revisions.commits(gem: ARGV[0], host: ARGV[1])) if $PROGRAM_NAME == __FILE__
