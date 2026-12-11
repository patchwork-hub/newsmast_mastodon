# frozen_string_literal: true

# Method-level drift detection for the methods that newsmast_mastodon
# *replaces* in host Mastodon classes.
#
# `config/initializers/prepend_concerns.rb` prepends gem modules onto host
# classes. A prepended method that never calls `super` replaces the upstream
# method completely, so an upstream fix inside that method (security fixes
# included) is silently dropped on a Mastodon bump. File-level drift
# (`bin/check-override-drift`) does not see this, because the upstream file
# is not copied, only shadowed at runtime.
#
# This module:
#   * discovers every such replacing method from the gem source (no host needed);
#   * hashes the matching upstream method body in a host checkout;
#   * compares it with the baseline recorded in config/method_baselines.yml.
#
# Used by bin/check-method-drift and spec/compatibility/method_baselines_spec.rb.
# Dev tooling only: it is not part of the packaged gem.

require "digest"
require "prism"
require "yaml"

module MethodDrift
  GEM_ROOT       = File.expand_path("../..", __dir__)
  INITIALIZER    = File.join(GEM_ROOT, "config/initializers/prepend_concerns.rb")
  MANIFEST_PATH  = File.join(GEM_ROOT, "config/method_baselines.yml")
  SOURCE_GLOBS   = %w[app/**/*.rb lib/**/*.rb].freeze

  # Where upstream Mastodon keeps a class, tried in order. The first file that
  # exists in the host and defines the method wins.
  UPSTREAM_DIRS = %w[
    app/models app/models/concerns app/controllers app/services app/serializers
    app/lib app/validators app/workers app/policies app/presenters lib
  ].freeze

  # Constant segments whose file names do not follow `underscore`.
  INFLECTIONS = { "OAuth" => "oauth", "REST" => "rest", "ActivityPub" => "activitypub" }.freeze

  MANIFEST_HEADER = <<~HEADER
    # Baselines for upstream Mastodon methods that newsmast_mastodon *replaces*:
    # methods defined in a module prepended by config/initializers/prepend_concerns.rb
    # that never call `super`. Upstream changes inside these methods do not
    # reach the running app, so every upstream change must be reviewed and, if
    # needed, ported into the gem copy.
    #
    #   bin/check-method-drift <host_root>            # check (CI gate)
    #   bin/check-method-drift <host_root> --update   # re-record after porting
    #
    # `upstream: false` marks a gem-only method (no upstream definition when the
    # baseline was recorded). The check fails if upstream starts defining it,
    # because the gem would then silently shadow new upstream behaviour.
    # Entries are generated: edit only by running --update.
  HEADER

  Override = Struct.new(:host_class, :gem_module, :method_name, keyword_init: true) do
    def key
      "#{host_class}##{method_name}"
    end
  end

  module_function

  # [[host_class, gem_module], ...] for every `.prepend(...)` in the initializer.
  def prepends
    Prism.parse_file(INITIALIZER).value.then { |tree| collect_calls(tree) }
  end

  def collect_calls(node, acc = [])
    if node.is_a?(Prism::CallNode) && node.name == :prepend && node.receiver && node.arguments&.arguments&.size == 1
      target = node.receiver
      arg    = node.arguments.arguments.first
      acc << [ target.slice, arg.slice ] if constant?(target) && constant?(arg)
    end
    node.compact_child_nodes.each { |child| collect_calls(child, acc) }
    acc
  end

  def constant?(node)
    node.is_a?(Prism::ConstantReadNode) || node.is_a?(Prism::ConstantPathNode)
  end

  # { "Full::Module::Name" => [Prism::ModuleNode, ...] } across gem sources.
  def gem_modules
    @gem_modules ||= begin
      index = Hash.new { |h, k| h[k] = [] }
      SOURCE_GLOBS.flat_map { |glob| Dir[File.join(GEM_ROOT, glob)] }.each do |file|
        index_modules(Prism.parse_file(file).value, [], index)
      end
      index
    end
  end

  def index_modules(node, nesting, index)
    case node
    when Prism::ModuleNode, Prism::ClassNode
      name = (nesting + [ node.constant_path.slice ]).join("::")
      index[name] << node
      node.body && node.body.compact_child_nodes.each { |child| index_modules(child, [ name ], index) }
      return
    end
    node.compact_child_nodes.each { |child| index_modules(child, nesting, index) }
  end

  # Resolve a module reference from the initializer the way Ruby would at the
  # top level: try it as written, then inside NewsmastMastodon.
  def resolve_module(name)
    [ name, "NewsmastMastodon::#{name}" ].find { |candidate| gem_modules.key?(candidate) }
  end

  # Every prepended instance method that does not call `super`, sorted by key.
  # `def self.x` in a prepended module (e.g. `self.prepended`) is a module hook,
  # not an override of the host class, so it is skipped.
  def discover_overrides
    prepends.flat_map do |host_class, module_ref|
      resolved = resolve_module(module_ref)
      next [] unless resolved

      gem_modules[resolved].flat_map do |mod|
        direct_defs(mod).select { |defn| defn.receiver.nil? && !calls_super?(defn) }.map do |defn|
          Override.new(host_class: host_class, gem_module: resolved, method_name: defn.name.to_s)
        end
      end
    end.uniq(&:key).sort_by(&:key)
  end

  # `def`s in the module body itself (not in nested classes, modules or blocks
  # such as `included do`/`class_methods do`).
  def direct_defs(mod)
    return [] unless mod.body

    mod.body.body.select { |stmt| stmt.is_a?(Prism::DefNode) } +
      mod.body.body.grep(Prism::CallNode).flat_map do |call|
        # `private def foo`
        Array(call.arguments&.arguments).grep(Prism::DefNode)
      end
  end

  def calls_super?(node)
    return true if node.is_a?(Prism::SuperNode) || node.is_a?(Prism::ForwardingSuperNode)

    node.compact_child_nodes.any? { |child| calls_super?(child) }
  end

  # Candidate upstream files for a host class, relative to the host root.
  def candidate_files(host_class)
    path = host_class.split("::").map { |seg| INFLECTIONS.fetch(seg) { underscore(seg) } }.join("/")
    UPSTREAM_DIRS.map { |dir| "#{dir}/#{path}.rb" }
  end

  def underscore(word)
    word.gsub(/([A-Z\d]+)([A-Z][a-z])/, '\1_\2').gsub(/([a-z\d])([A-Z])/, '\1_\2').downcase
  end

  # Finds the upstream definition of an override in a host checkout.
  # Returns [relative_file, sha256] or nil when upstream does not define it.
  def upstream_digest(host_root, override, hint = nil)
    files = ([ hint ] + candidate_files(override.host_class)).compact.uniq
    files.each do |rel|
      file = File.join(host_root, rel)
      next unless File.file?(file)

      defs = find_defs(Prism.parse_file(file).value, override)
      next if defs.empty?

      return [ rel, Digest::SHA256.hexdigest(defs.map { |d| normalize(d.slice) }.join("\n")) ]
    end
    nil
  end

  def find_defs(node, override, acc = [])
    if node.is_a?(Prism::DefNode) && node.receiver.nil? && node.name.to_s == override.method_name
      acc << node
    end
    node.compact_child_nodes.each { |child| find_defs(child, override, acc) }
    acc
  end

  # Trailing whitespace and indentation changes are not behaviour changes.
  def normalize(source)
    source.lines.map(&:strip).reject(&:empty?).join("\n")
  end

  def load_manifest
    return [] unless File.exist?(MANIFEST_PATH)

    YAML.safe_load_file(MANIFEST_PATH).fetch("methods", [])
  end

  def write_manifest(entries)
    File.write(MANIFEST_PATH, MANIFEST_HEADER + YAML.dump("methods" => entries))
  end

  # Re-records every discovered override against the host checkout.
  def record(host_root)
    previous = load_manifest.to_h { |entry| [ entry["key"], entry ] }
    discover_overrides.map do |override|
      found = upstream_digest(host_root, override, previous.dig(override.key, "upstream_file"))
      {
        "key"             => override.key,
        "gem_module"      => override.gem_module,
        "upstream"        => !found.nil?,
        "upstream_file"   => found&.first,
        "baseline_sha256" => found&.last
      }
    end
  end

  # Returns a hash of problem lists; all empty means no drift.
  def check(host_root)
    manifest   = load_manifest.to_h { |entry| [ entry["key"], entry ] }
    discovered = discover_overrides
    problems   = { drift: [], removed: [], new_upstream: [], untracked: [], stale: [] }

    discovered.each do |override|
      entry = manifest[override.key]
      unless entry
        problems[:untracked] << override.key
        next
      end

      found = upstream_digest(host_root, override, entry["upstream_file"])
      if entry["upstream"]
        if found.nil?
          problems[:removed] << "#{override.key} (was in #{entry['upstream_file']})"
        elsif found.last != entry["baseline_sha256"]
          problems[:drift] << "#{override.key} (#{found.first})"
        end
      elsif found
        problems[:new_upstream] << "#{override.key} (#{found.first})"
      end
    end

    problems[:stale] = manifest.keys - discovered.map(&:key)
    problems
  end
end
