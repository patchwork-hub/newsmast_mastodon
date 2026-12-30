# frozen_string_literal: true

require "digest"
require "open3"
require "tempfile"
require_relative "ci_evidence"
require_relative "../upgrade/host_diff"

# The handoff of a released gem to the Mastodon host: is the release complete,
# and which single patch takes the host's snapshot branch to it. Used by
# script/release/prepare_host_pin.rb. Never writes to a remote.
module HostPin
  RELEASE_WORKFLOW = ".github/workflows/release.yml"
  HOST_REPO = "patchwork-hub/patchwork-mastodon"
  UPSTREAM_REPO = "mastodon/mastodon"

  class Error < StandardError; end

  Patch = Struct.new(:text, :tree, :paths, :kept, keyword_init: true) do
    def sha256 = Digest::SHA256.hexdigest(text)
  end

  module_function

  def line(tag) = tag[/\Av(\d+\.\d+\.\d+)\.\d+\z/, 1] || raise(Error, "#{tag} is not vX.Y.Z.N")

  def branch(tag) = "patchwork-mastodon-#{line(tag)}"

  # The tag as GitHub has it now: it must be annotated and carry a signature
  # that GitHub verifies. client: CheckCiEvidence::GhClient.
  def resolve_tag(client, tag)
    ref = client.get("git/ref/tags/#{tag}").fetch("object")
    raise Error, "#{tag} is a lightweight tag; releases are signed annotated tags" unless ref["type"] == "tag"

    object = client.get("git/tags/#{ref.fetch('sha')}")
    verification = object["verification"] || {}
    raise Error, "GitHub can't verify the signature on #{tag} (#{verification['reason'] || 'unknown'})" unless verification["verified"] == true
    raise Error, "#{tag} points to a #{object.dig('object', 'type')}, not a commit" unless object.dig("object", "type") == "commit"

    { "tag" => tag, "tag_object" => ref.fetch("sha"), "commit" => object.dig("object", "sha") }
  end

  # The newest `Verify release tag` run for exactly this tag and commit. Its
  # jobs include the CI evidence, the GitHub Release and the merge into main.
  def release_run(runs, tag:, commit:, repo:)
    run = Array(runs).select do |r|
      r["path"].to_s.split("@").first == RELEASE_WORKFLOW && r["event"] == "push" && r["head_branch"] == tag &&
        r["head_sha"] == commit && r.dig("repository", "full_name") == repo
    end.max_by { |r| [ r["run_number"].to_i, r["run_attempt"].to_i ] }
    raise Error, "#{RELEASE_WORKFLOW} has no run for #{tag} at #{commit}" unless run
    raise Error, "The release workflow for #{tag} is still #{run['status']}: #{run['html_url']}" unless run["status"] == "completed"
    raise Error, "The release workflow for #{tag} concluded #{run['conclusion'].inspect}: #{run['html_url']}" unless run["conclusion"] == "success"

    run
  end

  # The patch that gives `base` (the host's snapshot branch, or the upstream
  # commit when there is no branch yet) the generated files of `candidate`.
  # Other changes on the branch stay and are listed, so a reviewer sees them.
  def patch(tree:, upstream:, base:, gem:)
    git(tree.root, "merge-base", "--is-ancestor", upstream, base) { raise Error, "The host branch isn't based on the upstream commit #{upstream}" }
    changes = tree.changes(upstream)
    generated = changes.map(&:path)
    stale, kept = (changed_paths(tree.root, upstream, base) - generated).partition { |path| generated_path?(tree, upstream, base, path, gem) }

    Tempfile.create("host-pin-index") do |index|
      env = { "GIT_INDEX_FILE" => index.path }
      File.delete(index.path)
      git(tree.root, "read-tree", base, env: env)
      changes.each do |change|
        blob = git(tree.root, "hash-object", "-w", "--no-filters", "--", change.path).strip
        git(tree.root, "update-index", "--add", "--cacheinfo", "#{change.new_mode},#{blob},#{change.path}", env: env)
      end
      stale.each { |path| restore(tree.root, upstream, path, env) }
      result = git(tree.root, "write-tree", env: env).strip
      Patch.new(text: git(tree.root, "diff", "--binary", "--full-index", "--no-renames", "--no-ext-diff", "--no-textconv", base, result),
                tree: result, paths: changed_paths(tree.root, base, result), kept: kept)
    end
  end

  # Whether a file that only the branch changes came from an earlier
  # installation (the gem no longer writes it), rather than from a person.
  def generated_path?(tree, upstream, base, path, gem)
    return true if [ "Gemfile", "Gemfile.lock", HostDiff::SCHEMA, HostDiff::LOCALE, NewsmastMastodon::InstallManifest::MARKER ].include?(path)
    return true if NewsmastMastodon::InstallManifest.entries(gem.chewy_files).any? { |entry| entry.target == path }
    return false unless path.match?(HostDiff::MODEL)

    HostDiff.strip_annotation(tree.read_commit(base, path).to_s) == HostDiff.strip_annotation(tree.read_commit(upstream, path).to_s)
  end

  def restore(root, commit, path, env)
    entry = git(root, "ls-tree", "-z", commit, "--", path).delete_suffix("\0")
    if entry.empty?
      git(root, "update-index", "--force-remove", "--", path, env: env)
    else
      mode, _type, blob = entry.split("\t").first.split(" ")
      git(root, "update-index", "--add", "--cacheinfo", "#{mode},#{blob},#{path}", env: env)
    end
  end

  def changed_paths(root, from, to)
    git(root, "diff", "--name-only", "-z", "--no-renames", from, to).split("\0")
  end

  def git(root, *args, env: {})
    out, err, status = Open3.capture3(env, "git", "-C", root, *args, binmode: true)
    unless status.success?
      yield if block_given?
      raise Error, "git #{args.first} failed in #{root}: #{err.strip}"
    end
    out
  end

  def description(release, patch, base:, run_url: nil)
    tag = release.fetch("tag")
    gem_url = "https://github.com/#{release.fetch('repo')}"
    <<~MARKDOWN
      Pins `newsmast_mastodon` #{tag} on Mastodon v#{line(tag)}.

      ## Release

      - Gem: [#{tag}](#{gem_url}/releases/tag/#{tag}), commit [`#{release.fetch('commit')[0, 12]}`](#{gem_url}/commit/#{release.fetch('commit')}), signed tag object `#{release.fetch('tag_object')[0, 12]}`
      - [Release workflow](#{release.fetch('release_run')}) and [CI for the released commit](#{release.fetch('ci_run')})
      - Upstream: [Mastodon v#{line(tag)}](https://github.com/#{UPSTREAM_REPO}/releases/tag/v#{line(tag)})
      #{"- [Run that prepared this patch](#{run_url})\n" if run_url}
      ## What was checked

      - The tag still points to the released commit, and GitHub verifies its signature.
      - Two clean installations into the upstream tag gave the same files, and they differ from upstream only by what installing the gem generates (`bin/check-host-diff --release`).
      - The gem's specs passed in that host with this exact pin.

      ## Changed files

      #{patch.paths.map { |path| "- `#{path}`" }.join("\n")}
      #{kept_section(patch.kept)}
      ## Before deploying

      Staging, production and rollback stay operator decisions. Nothing here deploys or merges.
      Base: `#{base}`. Patch SHA-256: `#{patch.sha256}`.
    MARKDOWN
  end

  def kept_section(kept)
    return "" if kept.empty?

    <<~MARKDOWN

      ## Other changes on the branch

      These files differ from upstream and don't come from the gem. The patch leaves them alone, but the host modification policy doesn't allow them:

      #{kept.map { |path| "- `#{path}`" }.join("\n")}
    MARKDOWN
  end

  # How a maintainer turns the patch into a signed commit and a draft PR.
  def instructions(tag, patch, base:, existing:)
    target = branch(tag)
    work = "pin-newsmast-mastodon-#{tag}"
    start = existing ? "git fetch origin #{target}" : "git fetch https://github.com/#{UPSTREAM_REPO}.git tag v#{line(tag)}"
    create = existing ? "" : "git push origin #{base}:refs/heads/#{target}   # the new, clean snapshot branch\n"
    <<~MARKDOWN
      # Apply the host pin for #{tag}

      In a clone of `#{HOST_REPO}`, with this folder's path in `$HANDOFF`:

      ```bash
      echo "#{patch.sha256}  $HANDOFF/host.patch" | shasum -a 256 -c
      #{start}
      #{create}git switch -c #{work} #{base}
      git apply --index --whitespace=nowarn "$HANDOFF/host.patch"
      test "$(git write-tree)" = #{patch.tree} && git commit -S -m "Pin newsmast_mastodon #{tag}"
      git push origin #{work}
      gh pr create --repo #{HOST_REPO} --draft --base #{target} --head #{work} --title "Pin newsmast_mastodon #{tag}" --body-file "$HANDOFF/pr.md"
      ```

      If `#{target}` has moved since, run the workflow again instead of resolving conflicts by hand.
    MARKDOWN
  end
end
