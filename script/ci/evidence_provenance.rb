# frozen_string_literal: true

# Records where a CI job's evidence comes from, as provenance.json next to it:
# the run and its attempt, the workflow, the job, and the commits that were
# tested. Every job of a release's evidence runs it right before the upload:
#
#   ARTIFACT=verification-frontend ruby script/ci/evidence_provenance.rb \
#     --dir DIR --artifact "$ARTIFACT" --gem GEM [--host MASTODON]
#
# script/release/check_ci_evidence.rb refuses evidence without it, or from
# another run, attempt, job or commit than it should be from.
#
# Exit status: 0 written, or there are no results to vouch for; 2 a wrong call,
# or not in GitHub Actions. Standard library only.

require "json"
require "optparse"
require_relative "revisions"

module EvidenceProvenance
  FILE = "provenance.json"
  FORMAT = 1
  # mastodon_commit is null for a job without Mastodon. ruby_version is the Ruby
  # that the job set up, which runs this script too.
  FIELDS = %w[format artifact repository workflow event ref commit run_id run_attempt job gem_commit gem_version mastodon_commit ruby_version].freeze

  module_function

  def run(argv, env: ENV, out: $stdout)
    options = {}
    OptionParser.new do |o|
      %i[dir artifact gem host].each { |name| o.on("--#{name} VALUE") { |value| options[name] = value } }
    end.parse!(argv)
    missing = %i[dir artifact gem].select { |name| options[name].to_s.empty? }
    raise OptionParser::MissingArgument, missing.map { |name| "--#{name}" }.join(", ") if missing.any?

    unless Dir.exist?(options[:dir])
      out.puts "::warning::#{options[:artifact]} has no results, so it gets no provenance."
      return 0
    end
    File.write(File.join(options[:dir], FILE), "#{JSON.pretty_generate(facts(options, env))}\n")
    out.puts "Recorded the provenance of #{options[:artifact]}."
    0
  rescue OptionParser::ParseError, KeyError, ArgumentError, SystemCallError => e
    out.puts "::error::#{e.message}"
    2
  end

  # In a reusable workflow, GITHUB_WORKFLOW_REF is the workflow that called it.
  def facts(options, env)
    repository = env.fetch("GITHUB_REPOSITORY")
    revisions = Revisions.commits(gem: options[:gem], host: options[:host])
    {
      "format" => FORMAT, "artifact" => options[:artifact], "repository" => repository,
      "workflow" => env.fetch("GITHUB_WORKFLOW_REF").split("@").first.delete_prefix("#{repository}/"),
      "event" => env.fetch("GITHUB_EVENT_NAME"), "ref" => env.fetch("GITHUB_REF"), "commit" => env.fetch("GITHUB_SHA"),
      "run_id" => Integer(env.fetch("GITHUB_RUN_ID")), "run_attempt" => Integer(env.fetch("GITHUB_RUN_ATTEMPT")), "job" => env.fetch("GITHUB_JOB"),
      "gem_commit" => revisions["gem_commit"],
      "gem_version" => File.read(File.join(options[:gem], "lib/newsmast_mastodon/version.rb"))[/VERSION = "([^"]+)"/, 1],
      "mastodon_commit" => revisions["mastodon_commit"], "ruby_version" => RUBY_VERSION
    }
  end
end

exit EvidenceProvenance.run(ARGV.dup) if $PROGRAM_NAME == __FILE__
