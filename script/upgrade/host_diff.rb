# frozen_string_literal: true

require "json"
require "open3"
require "prism"
require_relative "../../lib/newsmast_mastodon/install_manifest"
require_relative "../../lib/newsmast_mastodon/install_instructions"

# Checks a candidate host tree against the official upstream commit it was
# generated from, under the host modification policy in
# docs/internal/mastodon-upgrade/RUNBOOK.md: the host may differ from the
# upstream tag only by the generated artifacts of installing this gem.
#
# Read-only. bin/check-host-diff is the command-line entry point.
module HostDiff
  REGULAR = "100644"
  SYMLINK = "120000"
  GEM_NAME = "newsmast_mastodon"
  SCHEMA = "db/schema.rb"
  LOCALE = "app/javascript/mastodon/locales/en.json"
  MODEL = %r{\Aapp/models/.+\.rb\z}
  # annotaterb's block in a model file: the heading and the comment lines
  # after it, with the blank line that follows.
  ANNOTATION = /^# == Schema Information\n(?:#.*\n)*\n?/

  class Error < StandardError; end

  # One difference between the candidate and the upstream commit. mode is
  # nil for a deleted file; old_mode is nil for a new one.
  Change = Struct.new(:path, :status, :old_mode, :new_mode, keyword_init: true)

  Result = Struct.new(:violations, :notices) do
    def ok? = violations.empty?
  end

  # Read-only access to a Git work tree: never takes the index lock or
  # refreshes stat information.
  class Tree
    attr_reader :root

    def initialize(root)
      @root = File.expand_path(root)
      raise Error, "#{root} is not a Git work tree" unless git("rev-parse", "--is-inside-work-tree").strip == "true"
    end

    def resolve(ref)
      git("rev-parse", "--verify", "--quiet", "#{ref}^{commit}").strip
    rescue Error
      raise Error, "#{ref} does not resolve to a commit in #{root}"
    end

    # The ID a tag ref holds, not peeled: the tag object's for an annotated
    # tag, the commit's for a lightweight one.
    def tag_object(tag)
      git("rev-parse", "--verify", "--quiet", "refs/tags/#{tag}").strip
    end

    def tag?(ref)
      git("show-ref", "--verify", "--quiet", "refs/tags/#{ref}")
      true
    rescue Error
      false
    end

    # Every difference between the work tree and commit: committed, staged,
    # unstaged and untracked (not ignored) files, deletions, mode and type
    # changes.
    def changes(commit)
      tracked = git("diff", "--raw", "-z", "--no-renames", "--no-ext-diff", "--ignore-submodules=none", commit).split("\0")
      changes = tracked.each_slice(2).map do |meta, path|
        old_mode, new_mode, _old, _new, status = meta.delete_prefix(":").split(" ")
        Change.new(path: path, status: status[0], old_mode: blank_mode(old_mode), new_mode: blank_mode(new_mode))
      end
      git("ls-files", "-z", "--others", "--exclude-standard").split("\0").each do |path|
        changes << Change.new(path: path, status: "A", old_mode: nil, new_mode: worktree_mode(path))
      end
      changes.sort_by(&:path)
    end

    def read_commit(commit, path)
      git("cat-file", "blob", "#{commit}:#{path}")
    rescue Error
      nil
    end

    def read(path)
      full = File.join(root, path)
      return File.readlink(full) if File.symlink?(full)

      File.file?(full) ? File.binread(full) : nil
    end

    private

    def blank_mode(mode) = mode.nil? || mode.match?(/\A0+\z/) ? nil : mode

    def worktree_mode(path)
      full = File.join(root, path)
      return SYMLINK if File.symlink?(full)

      File.executable?(full) ? "100755" : REGULAR
    end

    def git(*args)
      out, err, status = Open3.capture3({ "GIT_OPTIONAL_LOCKS" => "0" }, "git", "--no-optional-locks", "-C", root, *args,
                                        binmode: true)
      raise Error, "git #{args.first} failed in #{root}: #{err.strip}" unless status.success?

      out
    end
  end

  # The gem files the installer copies, from the working checkout
  # (development) or from a release tag (release).
  class GemSource
    # revision is the commit the tag points to, which the files are read
    # from; tag_object is the ID of the tag itself.
    attr_reader :root, :tag, :revision, :tag_object

    def initialize(root, tag: nil)
      @root = File.expand_path(root)
      @tag = tag
      return unless tag

      @tree = Tree.new(@root)
      raise Error, "#{tag} is not a tag in #{@root}" unless @tree.tag?(tag)

      @revision = @tree.resolve(tag)
      @tag_object = @tree.tag_object(tag)
    end

    def read(path)
      return @tree.read_commit(@revision, path) if @tag

      full = File.join(root, path)
      File.file?(full) ? File.binread(full) : nil
    end

    def chewy_files
      if @tag
        out, _err, _status = Open3.capture3("git", "-C", root, "ls-tree", "--name-only", @revision,
                                            "#{NewsmastMastodon::InstallManifest::CHEWY_SOURCE}/")
        out.split("\n").select { |p| p.end_with?(".rb") }.map { |p| File.basename(p) }
      else
        Dir.glob(File.join(root, NewsmastMastodon::InstallManifest::CHEWY_SOURCE, "*.rb")).map { |f| File.basename(f) }
      end
    end
  end

  module_function

  # mode: :development or :release. upstream: ->(path) { content at the
  # upstream commit or nil }. candidate: ->(path) { content in the candidate
  # or nil }. reference: optional { changes:, read: } for a second clean
  # generation from the same upstream commit and gem.
  def check(changes:, upstream:, candidate:, gem:, mode:, reference: nil)
    violations = []
    notices = []
    manifest = NewsmastMastodon::InstallManifest
    copies = manifest.entries(gem.chewy_files).to_h { |entry| [ entry.target, entry ] }

    changes.each do |change|
      violations.concat(check_change(change, copies, upstream, candidate, gem, mode, notices))
    end

    changed = changes.to_h { |c| [ c.path, c ] }
    copies.each do |target, entry|
      next if changed.key?(target)

      expected = manifest.installed_content(entry, gem.read(entry.source).to_s)
      next if candidate.call(target) == expected

      violations << [ target, "is not what newsmast_mastodon:install writes; run the installer" ]
    end
    violations << [ manifest::MARKER, "is missing: run bin/rails newsmast_mastodon:install" ] unless changed.key?(manifest::MARKER)
    violations << [ "Gemfile", "does not add newsmast_mastodon" ] unless changed.key?("Gemfile")
    # A release host must resolve the engine from the tag even if the
    # lockfile happens to equal upstream's.
    if mode == :release && !changed.key?("Gemfile.lock")
      violations.concat(check_lockfile(candidate.call("Gemfile.lock").to_s, gem, mode, notices))
    end

    if reference
      violations.concat(compare_reference(changes, reference, candidate))
    else
      notices << "Generated files (#{[ 'Gemfile.lock', SCHEMA, LOCALE, 'model annotations' ].join(', ')}) were not " \
                 "compared with a second clean generation. Pass --reference to do so."
    end

    Result.new(violations.map { |path, reason| "#{path}: #{reason}" }, notices)
  end

  def check_change(change, copies, upstream, candidate, gem, mode, notices)
    path = change.path
    if [ change.old_mode, change.new_mode ].include?(SYMLINK)
      return [ [ path, "symlinks may not be added, removed or changed in the host" ] ]
    end
    return [ [ path, "deletes an upstream file" ] ] if change.new_mode.nil?

    expected_mode = change.old_mode || REGULAR
    if change.new_mode != expected_mode
      return [ [ path, "mode is #{change.new_mode}, expected #{expected_mode}" ] ]
    end

    content = candidate.call(path).to_s
    manifest = NewsmastMastodon::InstallManifest
    if (entry = copies[path])
      expected = manifest.installed_content(entry, gem.read(entry.source).to_s)
      return [] if content == expected

      [ [ path, "differs from what newsmast_mastodon:install writes (a hand edit, or a stale override)" ] ]
    elsif path == manifest::MARKER
      manifest.marker?(content) ? [] : [ [ path, "is not the marker newsmast_mastodon:install writes" ] ]
    elsif path == "Gemfile"
      check_gemfile(upstream.call(path).to_s, content, gem, mode, notices)
    elsif path == "Gemfile.lock"
      check_lockfile(content, gem, mode, notices)
    elsif path == SCHEMA
      []
    elsif path == LOCALE
      JSON.parse(content)
      []
    elsif path.match?(MODEL) && !change.old_mode.nil?
      if strip_annotation(content) == strip_annotation(upstream.call(path).to_s)
        []
      else
        [ [ path, "changes model code; only the schema annotation may change" ] ]
      end
    else
      [ [ path, "is not a generated artifact of installing the gem; move the change into the gem" ] ]
    end
  rescue JSON::ParserError
    [ [ path, "is not valid JSON" ] ]
  end

  # The Gemfile may differ from upstream only by one top-level
  # `gem "newsmast_mastodon", ...` entry.
  def check_gemfile(upstream_text, text, gem, mode, notices)
    result = Prism.parse(text)
    return [ [ "Gemfile", "does not parse: #{result.errors.map(&:message).join('; ')}" ] ] unless result.success?

    calls = gem_calls(result.value)
    return [ [ "Gemfile", "has #{calls.size} newsmast_mastodon entries, expected one" ] ] unless calls.size == 1

    # Only a statement of its own in the file's body is sure to run: not one
    # in a block, a condition or an expression such as `false && gem ...`.
    call = calls.first
    unless result.value.statements.body.include?(call)
      return [ [ "Gemfile", "the newsmast_mastodon entry must be a top-level statement of its own" ] ]
    end

    # Remove only the call itself, so anything else on its line still counts
    # as a change.
    bytes = text.b
    rest = bytes.byteslice(0, call.location.start_offset) + bytes.byteslice(call.location.end_offset..)
    unless significant(rest.force_encoding(text.encoding).lines) == significant(upstream_text.lines)
      return [ [ "Gemfile", "changes more than the newsmast_mastodon entry" ] ]
    end

    options = gem_options(call)
    if mode == :release
      expected = { "git" => NewsmastMastodon::InstallInstructions::REPOSITORY, "tag" => gem.tag }
      unless options == expected && call.arguments.arguments.size == 2
        return [ [ "Gemfile", "release pins must be exactly #{NewsmastMastodon::InstallInstructions.gemfile_pin(gem.tag.delete_prefix('v'))}" ] ]
      end
    elsif (options.keys & %w[path branch ref github]).any?
      notices << "Gemfile uses #{(options.keys & %w[path branch ref github]).join(', ')} for newsmast_mastodon: development only."
    end
    []
  end

  # In release mode the lockfile must resolve the engine to the release tag
  # from the approved repository. Bundler locks what `git rev-parse <tag>`
  # prints, without peeling it: the tag object's ID for an annotated tag, which
  # every release tag is. The commit's ID is accepted too, in case another
  # Bundler version peels the tag; both name the same code.
  def check_lockfile(text, gem, mode, notices)
    sections = text.split(/\n(?=\S)/)
    path_section = sections.find { |s| s.start_with?("PATH") && s.match?(/^    #{GEM_NAME} \(/) }
    git_section = sections.find { |s| s.start_with?("GIT") && s.match?(/^    #{GEM_NAME} \(/) }

    if mode != :release
      notices << "Gemfile.lock resolves newsmast_mastodon from a local path: development only." if path_section
      return []
    end

    return [ [ "Gemfile.lock", "resolves newsmast_mastodon from a local path" ] ] if path_section
    return [ [ "Gemfile.lock", "has no GIT source for newsmast_mastodon" ] ] unless git_section

    field = ->(name) { git_section[/^  #{name}: (\S+)$/, 1] }
    errors = []
    if field.call("remote") != NewsmastMastodon::InstallInstructions::REPOSITORY
      errors << [ "Gemfile.lock", "newsmast_mastodon remote is #{field.call('remote').inspect}, not the approved repository" ]
    end
    errors << [ "Gemfile.lock", "newsmast_mastodon tag is #{field.call('tag').inspect}, not #{gem.tag}" ] if field.call("tag") != gem.tag
    unless [ gem.tag_object, gem.revision ].include?(field.call("revision"))
      errors << [ "Gemfile.lock", "newsmast_mastodon revision #{field.call('revision').inspect} is not #{gem.tag}'s " \
                                  "tag object #{gem.tag_object} or commit #{gem.revision}" ]
    end
    %w[branch ref].each { |name| errors << [ "Gemfile.lock", "newsmast_mastodon must not use #{name}:" ] if field.call(name) }
    version = git_section[/^    #{GEM_NAME} \(([^)]+)\)/, 1]
    errors << [ "Gemfile.lock", "resolves newsmast_mastodon #{version}, not #{gem.tag.delete_prefix('v')}" ] if version != gem.tag.delete_prefix("v")
    errors
  end

  # Generated files must match a second clean generation byte for byte (the
  # install marker's timestamp aside), and both must change the same files.
  def compare_reference(changes, reference, candidate)
    candidate_paths = changes.reject { |c| c.new_mode.nil? }.map(&:path)
    reference_paths = reference.fetch(:changes).reject { |c| c.new_mode.nil? }.map(&:path)
    marker = NewsmastMastodon::InstallManifest::MARKER

    (candidate_paths | reference_paths).sort.filter_map do |path|
      next if path == marker

      ours = candidate.call(path)
      theirs = reference.fetch(:read).call(path)
      if !candidate_paths.include?(path)
        [ path, "the clean reference generation changes it, but the candidate doesn't" ]
      elsif !reference_paths.include?(path)
        [ path, "the clean reference generation doesn't change it" ]
      elsif ours != theirs
        [ path, "differs from the clean reference generation" ]
      end
    end
  end

  def gem_calls(node, found = [])
    if node.is_a?(Prism::CallNode) && node.receiver.nil? && node.name == :gem
      first = node.arguments&.arguments&.first
      found << node if first.is_a?(Prism::StringNode) && first.unescaped == GEM_NAME
    end
    node.compact_child_nodes.each { |child| gem_calls(child, found) }
    found
  end

  # Keyword options of a gem call, as strings ({ "git" => "...", ... }).
  # Values that aren't plain strings are kept as their source.
  def gem_options(call)
    hash = call.arguments.arguments.find { |arg| arg.is_a?(Prism::KeywordHashNode) }
    return {} unless hash

    hash.elements.to_h do |assoc|
      key = assoc.key.respond_to?(:unescaped) ? assoc.key.unescaped : assoc.key.slice
      value = assoc.value.is_a?(Prism::StringNode) ? assoc.value.unescaped : assoc.value.slice
      [ key.to_s, value ]
    end
  end

  def significant(lines) = lines.map(&:rstrip).reject(&:empty?)

  def strip_annotation(text) = text.gsub(ANNOTATION, "")
end
