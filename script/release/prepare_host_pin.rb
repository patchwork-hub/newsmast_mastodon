# frozen_string_literal: true

# Prepares the host change for a released gem, for review (plan item E1). The
# `Prepare host pin` workflow runs both steps; see
# docs/internal/mastodon-upgrade/release.md.
#
#   ruby script/release/prepare_host_pin.rb verify --tag v4.7.7.1 --out release.json
#   ruby script/release/prepare_host_pin.rb handoff --tag v4.7.7.1 --release release.json \
#     --host CANDIDATE --reference SECOND_GENERATION --specs summary.json --out DIR [--base REF]
#
# verify: the tag is signed, its release workflow passed, the GitHub Release
# exists and CI passed on its commit. handoff: the same tag still points there,
# the host policy holds in release mode and the host specs passed; then it
# writes DIR/{host.patch,pr.md,APPLY.md,handoff.json}. --base is the host's
# snapshot branch, fetched into CANDIDATE; without it the patch is against the
# upstream tag. Reads GitHub through gh, and never writes to a remote.
#
# Exit status: 0 done, 1 not ready, 2 invalid invocation or an API error.

require "fileutils"
require "json"
require "optparse"
require_relative "check_ci_evidence"
require_relative "host_pin"

module PrepareHostPin
  GEM_REPO = "patchwork-hub/newsmast_mastodon"

  module_function

  def run(argv, env: ENV, out: $stdout, client: nil)
    command = argv.shift
    options = parse(command, argv, env)
    client ||= CheckCiEvidence::GhClient.new(options[:repo])
    command == "verify" ? verify(options, client, env, out) : handoff(options, client, env, out)
  rescue HostPin::Error, HostDiff::Error => e
    out.puts "::error::#{e.message}"
    1
  rescue OptionParser::ParseError, CheckCiEvidence::ApiError, KeyError, JSON::ParserError, SystemCallError => e
    out.puts "::error::#{e.message}"
    2
  end

  def parse(command, argv, env)
    raise OptionParser::InvalidArgument, "the command must be verify or handoff" unless %w[verify handoff].include?(command)

    options = { repo: env["GH_REPO"] || GEM_REPO, gem_root: File.expand_path("../..", __dir__) }
    OptionParser.new do |o|
      o.on("--repo OWNER/NAME") { |v| options[:repo] = v }
      o.on("--tag TAG") { |v| options[:tag] = v }
      o.on("--out PATH") { |v| options[:out] = File.expand_path(v) }
      o.on("--release FILE") { |v| options[:release] = v }
      o.on("--host DIR") { |v| options[:host] = v }
      o.on("--reference DIR") { |v| options[:reference] = v }
      o.on("--specs FILE") { |v| options[:specs] = v }
      o.on("--base REF") { |v| options[:base] = v }
      o.on("--gem-root DIR") { |v| options[:gem_root] = v }
    end.parse!(argv)
    required = command == "verify" ? %i[tag out] : %i[tag out release host reference specs]
    missing = required.select { |name| options[name].to_s.empty? }
    raise OptionParser::MissingArgument, missing.map { |name| "--#{name}" }.join(", ") if missing.any?
    raise OptionParser::InvalidArgument, "--tag #{options[:tag]} is not vX.Y.Z.N" unless options[:tag].match?(CheckCiEvidence::TAG)

    options
  end

  def verify(options, client, env, out)
    tag, repo = options.values_at(:tag, :repo)
    release = HostPin.resolve_tag(client, tag)
    commit = release["commit"]
    runs = client.get("actions/workflows/release.yml/runs?event=push&head_sha=#{commit}&per_page=100").fetch("workflow_runs")
    release_run = HostPin.release_run(runs, tag: tag, commit: commit, repo: repo)
    raise HostPin::Error, "The GitHub Release #{tag} is a draft" if client.get("releases/tags/#{tag}")["draft"]

    code = CheckCiEvidence.run([ "--repo", repo, "--tag", tag, "--expect-sha", commit ], env: env, out: out, client: client)
    return code unless code.zero?

    ci_runs = client.get("actions/runs?head_sha=#{commit}&per_page=100").fetch("workflow_runs")
    ci_run = CiEvidence.select_run(ci_runs, sha: commit, branch: "mastodon-#{HostPin.line(tag)}", repo: repo).run
    release.merge!("repo" => repo, "release_run" => release_run["html_url"], "ci_run" => ci_run["html_url"])
    FileUtils.mkdir_p(File.dirname(options[:out]))
    File.write(options[:out], JSON.pretty_generate(release))
    out.puts "Verified #{tag}: commit #{commit}, tag object #{release['tag_object']}."
    0
  end

  def handoff(options, client, env, out)
    tag = options[:tag]
    release = JSON.parse(File.read(options[:release]))
    now = HostPin.resolve_tag(client, tag)
    moved = now.reject { |key, value| release[key] == value }
    raise HostPin::Error, "#{tag} changed since it was verified: #{moved.keys.join(', ')}" if moved.any?

    host = HostDiff::Tree.new(options[:host])
    gem = HostDiff::GemSource.new(options[:gem_root], tag: tag)
    if [ gem.tag_object, gem.revision ] != release.values_at("tag_object", "commit")
      raise HostPin::Error, "#{tag} in #{options[:gem_root]} is not the tag on GitHub"
    end

    upstream = host.resolve("refs/tags/v#{HostPin.line(tag)}")
    problems = policy_problems(host, options[:reference], upstream, gem) + spec_problems(options[:specs], tag)
    if problems.any?
      problems.each { |problem| out.puts "::error::#{problem}" }
      out.puts "No handoff was written."
      return 1
    end

    base = options[:base] ? host.resolve(options[:base]) : upstream
    patch = HostPin.patch(tree: host, upstream: upstream, base: base, gem: gem)
    patch.kept.each { |path| out.puts "::warning::#{path} on the host branch differs from upstream and doesn't come from the gem. The patch leaves it alone." }
    if patch.text.empty?
      out.puts "The host branch already has #{tag}; there is nothing to hand off."
      return 0
    end
    write(options, release, patch, base, upstream, env)
    out.puts "Wrote the handoff for #{tag}: #{patch.paths.size} files against #{base}."
    0
  end

  def policy_problems(host, reference_root, upstream, gem)
    reference = HostDiff::Tree.new(reference_root)
    raise HostPin::Error, "--reference must be a second generation, not the candidate itself" if File.realpath(reference.root) == File.realpath(host.root)
    raise HostPin::Error, "--reference is based on another upstream commit" unless reference.resolve("refs/tags/v#{HostPin.line(gem.tag)}") == upstream

    HostDiff.check(changes: host.changes(upstream), upstream: ->(path) { host.read_commit(upstream, path) },
                   candidate: ->(path) { host.read(path) }, gem: gem, mode: :release,
                   reference: { changes: reference.changes(upstream), read: ->(path) { reference.read(path) } }).violations
  end

  def spec_problems(path, tag)
    summary = File.file?(path) ? JSON.parse(File.read(path)) : nil
    CiEvidence.check_summary(CiEvidence::HOST_ARTIFACT, summary, HostPin.line(tag), tag.delete_prefix("v"))
  end

  def write(options, release, patch, base, upstream, env)
    dir = options[:out]
    run_url = "#{env['GITHUB_SERVER_URL']}/#{env['GITHUB_REPOSITORY']}/actions/runs/#{env['GITHUB_RUN_ID']}" if env["GITHUB_RUN_ID"]
    FileUtils.mkdir_p(dir)
    File.binwrite(File.join(dir, "host.patch"), patch.text)
    File.write(File.join(dir, "pr.md"), HostPin.description(release, patch, base: base, run_url: run_url))
    File.write(File.join(dir, "APPLY.md"), HostPin.instructions(options[:tag], patch, base: base, existing: !options[:base].nil?))
    File.write(File.join(dir, "handoff.json"), JSON.pretty_generate(
      release.merge("upstream_commit" => upstream, "base" => base, "base_branch" => HostPin.branch(options[:tag]), "tree" => patch.tree,
                    "patch_sha256" => patch.sha256, "files" => patch.paths, "kept" => patch.kept)
    ))
  end
end

exit PrepareHostPin.run(ARGV.dup) if $PROGRAM_NAME == __FILE__
