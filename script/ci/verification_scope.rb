# frozen_string_literal: true

# Decides whether CI runs the upgrade verification and the staging smoke
# rehearsal (the `upgrade-verification` and `staging-smoke` jobs of
# .github/workflows/ci.yml): many jobs that an unrelated pull request
# shouldn't wait for.
#
#   CHANGED_FILES="$(git diff --name-only ...)" EVENT_NAME=pull_request \
#     TARGET_BRANCH=mastodon-4.7.7 ruby script/ci/verification_scope.rb
#
# Appends `applies=true|false` to GITHUB_OUTPUT, and `frontend_reuse=true|false`
# for the `frontend-reuse` job (see FRONTEND_REUSE). The verification is skipped
# only when a rule below says so; anything unknown runs it. ci-ok accepts the skip only together
# with this answer (script/ci/required_jobs.rb), and a push to a release branch
# is never skipped, because releases need its results.

module VerificationScope
  RELEASE_BRANCH = /\Amastodon-\d+\.\d+\.\d+\z/

  # Files that can't change what the verification installs, runs or checks.
  UNRELATED = [
    %r{\A(?!spec/|app/|lib/)(?:[^/]+/)*[^/]+\.md\z},
    %r{\A\.github/(?:ISSUE_TEMPLATE/|prompts/|CODEOWNERS\z|labels\.yml\z|dependabot\.yml\z|rulesets/)},
    %r{\A\.github/workflows/(?:add-to-project|ci-performance|deliberate-faults|mastodon-release-monitor|security)\.yml\z},
    %r{\A\.(?:agents|claude)/}
  ].freeze

  # What the reuse of the tests' frontend build depends on: the action and its
  # key, the installer, and the workflows that use them.
  FRONTEND_REUSE = [
    %r{\A\.github/actions/},
    %r{\A\.github/workflows/(?:ci|frontend-reuse|upgrade-verification)\.yml\z},
    %r{\Ascript/ci/(?:frontend_reuse|frontend_page|use_local_gem_in_host|verification_scope)\.rb\z},
    %r{\Alib/tasks/},
    %r{\Alib/newsmast_mastodon/install},
    %r{\Anewsmast_mastodon\.gemspec\z}
  ].freeze

  Decision = Struct.new(:applies, :reason)

  module_function

  def decide(event_name:, target_branch:, changed_files:)
    return Decision.new(true, "a #{event_name} run always verifies") unless %w[push pull_request].include?(event_name)
    unless target_branch.to_s.match?(RELEASE_BRANCH)
      return Decision.new(false, "#{target_branch} is not a mastodon-X.Y.Z branch; the release was verified on its own branch") if target_branch == "main"

      return Decision.new(true, "#{target_branch.inspect} is not a known branch")
    end
    return Decision.new(true, "every push to a release branch is verified") if event_name == "push"
    return Decision.new(true, "the changed files are not known") if changed_files.empty?

    related = changed_files.reject { |path| UNRELATED.any? { |pattern| path.match?(pattern) } }
    return Decision.new(false, "only documentation and repository settings changed") if related.empty?

    Decision.new(true, "#{related.first(3).join(', ')}#{" and #{related.size - 3} more" if related.size > 3} changed")
  end

  # Not on a push, or on the way to main: both bring what a pull request already
  # tested, and the workflow has a schedule of its own.
  def frontend_reuse?(event_name:, target_branch:, changed_files:)
    return false if event_name == "push" || (event_name == "pull_request" && target_branch == "main")
    return true unless event_name == "pull_request" && changed_files.any?

    changed_files.any? { |path| FRONTEND_REUSE.any? { |pattern| path.match?(pattern) } }
  end

  def run(env: ENV, out: $stdout)
    event_name = env.fetch("EVENT_NAME")
    changed_files = env.fetch("CHANGED_FILES", "").lines.map(&:strip).reject(&:empty?)
    decision = decide(event_name: event_name, target_branch: env.fetch("TARGET_BRANCH"), changed_files: changed_files)
    reuse = frontend_reuse?(event_name: event_name, target_branch: env.fetch("TARGET_BRANCH"), changed_files: changed_files)
    out.puts "Upgrade verification and staging rehearsal #{decision.applies ? 'run' : 'are skipped'}: #{decision.reason}."
    out.puts "The check of the reused frontend build #{reuse ? 'runs' : 'is skipped'}."
    File.write(env["GITHUB_OUTPUT"], "applies=#{decision.applies}\nfrontend_reuse=#{reuse}\n", mode: "a") unless env["GITHUB_OUTPUT"].to_s.empty?
    0
  end
end

exit VerificationScope.run if $PROGRAM_NAME == __FILE__
