# frozen_string_literal: true

require "json"
require "open3"
require "prism"
require "yaml"
require_relative "coverage_tests"
require_relative "method_drift"
require_relative "../../lib/newsmast_mastodon/install_manifest"

# The impact and security coverage matrix for an upstream Mastodon range
# (RUNBOOK Phase B.5): one row per upstream change that can reach this gem,
# with its source, the gem file or hook it affects, the evidence, a verdict
# (compatible, needs-fix, unknown), the test that must cover it and an owner.
#
# Reads both tags with `git ls-tree` and `git cat-file`. This check
# never writes baselines. Refreshing them remains a reviewed, manual step
# (bin/check-method-drift --update, bin/check-override-drift --update).
module ImpactMatrix
  VERDICTS = %w[compatible needs-fix unknown].freeze
  ORDER = { "needs-fix" => 0, "unknown" => 1, "compatible" => 2 }.freeze
  # with_options is compared whole: its options apply to the calls inside.
  CALLBACK = /\A(?:(?:before|after|around|skip)_\w+|validates?(?:_\w+)?|with_options)\z/
  SECURITY_COMMIT = /security|GHSA-|CVE-\d|vulnerab|forg|bypass|XSS|SSRF|injection/i
  JS_EXTENSIONS = [ "", ".js", ".jsx", ".ts", ".tsx", "/index.js", "/index.jsx", "/index.ts", "/index.tsx" ].freeze
  POLICY_PATHS = %r{\A(?:app/policies/|config/initializers/(?:devise|doorkeeper|rack_attack|content_security_policy)\.rb\z|app/controllers/(?:concerns/)?auth/)}
  INITIALIZER_PATHS = %r{\Aconfig/(?:initializers/|application\.rb\z|environment\.rb\z)}

  Row = Struct.new(:id, :kind, :source, :gem_ref, :evidence, :verdict, :test, :owner, :decision, :tested, keyword_init: true) do
    def to_h = super.transform_keys(&:to_s).compact
  end

  class Error < StandardError; end

  Tree = Struct.new(:upstream, :tag) do
    def read(path) = upstream.read(tag, path)
    def list(dir) = upstream.list(tag, dir)
  end

  # Reads files at a tag of an upstream checkout.
  class Upstream
    attr_reader :root

    def initialize(root)
      @root = root
      @cache = {}
    end

    def commit(tag) = git("rev-parse", "--verify", "#{tag}^{commit}").strip

    def changed(from, to) = git("diff", "--name-only", from, to).lines.map(&:strip).reject(&:empty?)

    def read(tag, path)
      # Tree entries exist even when a partial clone cannot fetch their contents.
      oid = blobs(tag)[path]
      return unless oid

      @cache[[ tag, path ]] ||= begin
        out, _err, status = Open3.capture3("git", "-C", @root, "cat-file", "blob", oid)
        raise Error, "Cannot read #{tag}:#{path} (#{oid}). Fetch the missing Git object and retry." unless status.success?

        out.force_encoding(Encoding::UTF_8).scrub
      end
    end

    def list(tag, dir)
      @cache[[ tag, dir, :list ]] ||= git("ls-tree", "--name-only", tag, "#{dir}/").lines.map(&:strip)
    end

    # Mastodon's stable releases after `from` that `to` contains, oldest first.
    # Backports to an older line aren't in it.
    def releases(from, to)
      versions = git("tag", "--merged", to).split.grep(/\Av\d+\.\d+\.\d+\z/).map { |tag| Gem::Version.new(tag.delete_prefix("v")) }
      versions.select { |version| version > Gem::Version.new(from.delete_prefix("v")) }.sort.map(&:to_s)
    end

    # The files at one tag, as MethodDrift reads them.
    def at(tag) = Tree.new(self, tag)

    # With no -m, diff-tree returns no paths for merges. Never treat a
    # rename from a runtime path as a documentation-only addition.
    def security_policy_only?(sha)
      git("diff-tree", "--no-commit-id", "--no-renames", "--name-only", "-r", "-z", sha) == "SECURITY.md\0"
    end

    def log(from, to) = git("log", "--format=%H %s", "#{from}..#{to}").lines.map(&:strip)

    private

    def blobs(tag)
      @cache[[ tag, :blobs ]] ||= git("ls-tree", "-r", "-z", "--full-tree", tag).split("\0").each_with_object({}) do |entry, files|
        metadata, path = entry.split("\t", 2)
        _mode, type, oid = metadata.split
        files[path] = oid if type == "blob"
      end
    end

    def git(*args)
      out, err, status = Open3.capture3("git", "-C", @root, *args)
      out = out.force_encoding(Encoding::UTF_8).scrub
      raise Error, "git #{args.join(' ')} failed in #{@root}: #{err.strip}" unless status.success?

      out
    end
  end

  module_function

  # upstream: an Upstream. decisions: the parsed decisions file (reviewed
  # advisories, fixes and verdicts). evidence: parsed RSpec JSON reports by
  # suite, { "engine" => report, "upstream" => report }, or the engine suite's
  # report alone. areas: CoverageTests.load_areas. excused: failing upstream
  # examples reviewed in config/upgrade_policy.yml. owner: the default owner
  # for rows nobody claimed.
  def build(upstream:, from:, to:, gem_root:, decisions: {}, evidence: nil, areas: {}, excused: [], owner: "unassigned")
    evidence = { "engine" => evidence } if evidence.is_a?(Hash) && evidence.key?("examples")
    evidence = CoverageTests::Evidence.new(evidence, excused) if evidence
    from_tag = tag(from)
    to_tag = tag(to)
    [ from_tag, to_tag ].each { |t| upstream.commit(t) }
    changed = upstream.changed(from_tag, to_tag)
    compare = "https://github.com/mastodon/mastodon/compare/#{from_tag}...#{to_tag}"
    link = ->(path, tag = to_tag) { "https://github.com/mastodon/mastodon/blob/#{tag}/#{path}" }

    rows = []
    rows.concat(method_rows(upstream, from_tag, to_tag, gem_root, link))
    rows.concat(callback_rows(upstream, from_tag, to_tag, gem_root, changed, link))
    rows.concat(override_rows(changed, gem_root, link))
    rows.concat(import_rows(upstream, from_tag, to_tag, changed, gem_root, link))
    changed.grep(INITIALIZER_PATHS).each do |path|
      rows << Row.new(id: "initializer:#{path}", kind: "initializer", source: link.call(path), gem_ref: "config/initializers/prepend_concerns.rb",
                      evidence: "upstream changed boot configuration; check load order against the gem's initializers",
                      verdict: "unknown", test: "host-boot")
    end
    changed.grep(POLICY_PATHS).each do |path|
      rows << Row.new(id: "auth:#{path}", kind: "auth", source: link.call(path), gem_ref: "auth and policy hooks",
                      evidence: "upstream changed an auth policy or the auth stack", verdict: "unknown",
                      test: "host-specs (auth, registration)")
    end
    changed.grep(%r{\Aapp/chewy/}).each do |path|
      rows << Row.new(id: "chewy:#{path}", kind: "chewy", source: link.call(path), gem_ref: NewsmastMastodon::InstallManifest::CHEWY_SOURCE,
                      evidence: "upstream changed a search index definition", verdict: "unknown", test: "search index deployment")
    end
    changed.grep(%r{\Adb/(?:migrate|post_migrate)/}).each do |path|
      rows << Row.new(id: "migration:#{path}", kind: "migration", source: link.call(path), gem_ref: "db/migrate (gem migrations)",
                      evidence: "upstream migration; run it with the gem's migrations and check their order",
                      verdict: "unknown", test: "host-db")
    end
    rows.concat(area_rows(changed, areas, evidence, compare))
    rows.concat(security_rows(upstream, from_tag, to_tag, decisions, evidence, compare))
    rows.concat(fix_rows(decisions, evidence, compare))

    rows = apply_decisions(rows, decisions, evidence)
    rows.each { |row| row.owner ||= owner unless row.verdict == "compatible" }
    rows.sort_by! { |row| [ ORDER.fetch(row.verdict), row.kind, row.id ] }
    unresolved = rows.reject { |row| row.verdict == "compatible" }

    {
      "schema_version" => 1,
      "from" => from_tag, "to" => to_tag,
      "from_commit" => upstream.commit(from_tag), "to_commit" => upstream.commit(to_tag),
      "compare" => compare,
      "changed_files" => changed.size,
      "evidence" => evidence&.description,
      "rows" => rows.map(&:to_h),
      "counts" => VERDICTS.to_h { |v| [ v, rows.count { |r| r.verdict == v } ] },
      "blocking" => unresolved.select { |r| r.kind == "security" }.map(&:id),
      "status" => unresolved.empty? ? "resolved" : "unresolved"
    }
  end

  def tag(version) = version.start_with?("v") ? version : "v#{version}"

  # --- methods: every gem method in a host class against the upstream method ----

  def method_rows(upstream, from_tag, to_tag, gem_root, link)
    modules = MethodDrift.gem_modules(gem_root)
    initializer = File.join(gem_root, "config/initializers/prepend_concerns.rb")
    MethodDrift.hooks(initializer).flat_map do |host_class, module_ref, kind|
      resolved = MethodDrift.resolve_module(module_ref, modules)
      next [] unless resolved

      modules[resolved].flat_map do |mod|
        MethodDrift.overriding_definitions(mod, kind).filter_map do |defn|
          method_row(upstream, from_tag, to_tag, host_class, resolved, defn, gem_root, link)
        end
      end
    end.uniq(&:id)
  end

  def method_row(upstream, from_tag, to_tag, host_class, gem_module, defn, gem_root, link)
    override = MethodDrift::Override.new(host_class: host_class, gem_module: gem_module, method_name: defn.name, singleton: defn.singleton)
    before = upstream_definition(upstream.at(from_tag), override)
    after = upstream_definition(upstream.at(to_tag), override)
    return nil if before.nil? && after.nil?
    return nil if before && after && before[:source] == after[:source]

    calls_super = defn.wraps
    key = override.key
    gem_file = module_file(gem_root, gem_module)
    verdict, evidence =
      if after.nil?
        [ "needs-fix", "removed or renamed upstream in #{before[:file]}; the gem still #{calls_super ? 'calls super on' : 'defines'} it" ]
      elsif before.nil?
        [ "needs-fix", "upstream now defines it in #{after[:file]}; the gem #{calls_super ? 'wraps' : 'shadows'} the new method" ]
      elsif !calls_super
        [ "needs-fix", "upstream body changed in #{after[:file]}; the gem replaces it without super, so port the change" ]
      elsif before[:params] != after[:params]
        [ "needs-fix", "signature changed (#{before[:params]} -> #{after[:params]}) on a method the gem calls super on" ]
      else
        [ "compatible", "upstream body changed, but the gem calls super with an unchanged signature" ]
      end
    Row.new(id: "method:#{key}", kind: "method", source: link.call((after || before)[:file]), gem_ref: "#{gem_module} (#{gem_file})",
            evidence: evidence, verdict: verdict, test: spec_for(gem_root, gem_file))
  end

  # { file:, source:, params: } of the upstream method that the gem's overrides.
  def upstream_definition(files, override)
    file, defs = MethodDrift.upstream_definitions(files, override)
    return nil unless file

    params = defs.map { |d| d.node&.parameters&.slice.to_s }.join(" | ")
    { file: file, source: defs.map(&:source).join("\n"), params: params }
  end

  def module_file(gem_root, gem_module)
    MethodDrift::SOURCE_GLOBS.flat_map { |glob| Dir[File.join(gem_root, glob)] }.sort.each do |file|
      return file.delete_prefix("#{gem_root}/") if MethodDrift.index_scopes(Prism.parse_file(file).value).key?(gem_module)
    end
    nil
  end

  def spec_for(gem_root, file)
    return "add a focused regression spec" unless file

    spec = file.sub(%r{\A(?:app/)?}, "spec/").sub(/\.rb\z/, "_spec.rb")
    File.file?(File.join(gem_root, spec)) ? spec : "add #{spec}"
  end

  # --- callbacks of hooked classes ----------------------------------------

  def callback_rows(upstream, from_tag, to_tag, gem_root, changed, link)
    initializer = File.join(gem_root, "config/initializers/prepend_concerns.rb")
    hooked = MethodDrift.hooks(initializer).map(&:first) + File.read(initializer, encoding: "UTF-8").scan(/^\s*([A-Z][\w:]*)\.(?:include|class_eval)\b/).flatten
    hooked.uniq.sort.filter_map do |host_class|
      path = MethodDrift.candidate_files(host_class).find { |p| upstream.read(to_tag, p) || upstream.read(from_tag, p) }
      next unless path && changed.include?(path)

      before = callbacks(upstream.read(from_tag, path))
      after = callbacks(upstream.read(to_tag, path))
      next if before == after

      added = after - before
      removed = before - after
      detail = [ ("added #{added.join('; ')}" if added.any?), ("removed #{removed.join('; ')}" if removed.any?) ].compact.join(", ")
      detail = "same calls, in another order or number" if detail.empty?
      Row.new(id: "callback:#{host_class}", kind: "callback", source: link.call(path), gem_ref: "hooks on #{host_class}",
              evidence: "callbacks or validations changed: #{detail}", verdict: "unknown", test: "host-specs for #{host_class}")
    end
  end

  # Every callback and validation call in a file, whole (all its lines, with
  # its block) and in declaration order, which is the order they run in.
  def callbacks(text) = text ? callback_calls(Prism.parse(text).value) : []

  def callback_calls(node)
    return [] if node.is_a?(Prism::DefNode)
    return [ node.slice.gsub(/\s+/, " ") ] if node.is_a?(Prism::CallNode) && node.receiver.nil? && node.name.to_s.match?(CALLBACK)

    node.compact_child_nodes.flat_map { |child| callback_calls(child) }
  end

  # --- installed overrides and what they import ---------------------------

  def override_rows(changed, gem_root, link)
    overrides = YAML.safe_load_file(File.join(gem_root, "config/override_baselines.yml")).fetch("overrides", [])
    overrides.select { |o| o["upstream"] && changed.include?(o["path"]) }.map do |o|
      Row.new(id: "override:#{o['path']}", kind: "override", source: link.call(o["path"]), gem_ref: "installed copy of #{o['path']}",
              evidence: "upstream changed a file the installer overwrites; re-base the gem copy", verdict: "needs-fix",
              test: "bin/check-override-drift, then the affected UI checks")
    end
  end

  # An override's imports that changed upstream: the copy still builds
  # against them, so their exports and behaviour need review. An import that
  # is gone upstream breaks the build.
  def import_rows(upstream, from_tag, to_tag, changed, gem_root, link)
    manifest = NewsmastMastodon::InstallManifest
    copies = manifest.entries([]).select { |e| e.target.start_with?("app/javascript/") }
    overridden = copies.map(&:target)
    copies.flat_map do |entry|
      source = File.join(gem_root, entry.source)
      next [] unless File.file?(source)

      imports(File.read(source, encoding: "UTF-8").scrub).filter_map do |spec|
        candidates = import_candidates(entry.target, spec)
        next if candidates.intersect?(overridden)

        before, target = [ from_tag, to_tag ].map { |tag| candidates.find { |path| upstream.read(tag, path) } }
        if before && target.nil?
          next Row.new(id: "import:#{entry.target}->#{before}", kind: "import", source: link.call(before, from_tag), gem_ref: entry.source,
                       evidence: "the override imports #{spec.inspect}, which was removed or renamed upstream",
                       verdict: "needs-fix", test: "frontend build and the affected UI checks")
        end
        next unless target && (changed.include?(target) || before != target)

        Row.new(id: "import:#{entry.target}->#{target}", kind: "import", source: link.call(target), gem_ref: entry.source,
                evidence: "indirect dependency: the override imports #{spec.inspect}, which changed upstream",
                verdict: "unknown", test: "frontend build and the affected UI checks")
      end
    end
  end

  def imports(text)
    text.scan(/^\s*import\s+(?:[^'"]*?\s+from\s+)?['"]([^'"]+)['"]/).flatten +
      text.scan(/^\s*export\s+[^'"]*?\s+from\s+['"]([^'"]+)['"]/).flatten
  end

  # The files an import can mean, in the order they are tried.
  def import_candidates(importer, spec)
    base =
      if spec.start_with?(".") then File.expand_path(spec, "/#{File.dirname(importer)}").delete_prefix("/")
      elsif spec.start_with?("mastodon/") then "app/javascript/#{spec}"
      elsif spec.start_with?("@/") then "app/javascript/#{spec.delete_prefix('@/')}"
      end
    base ? JS_EXTENSIONS.map { |ext| "#{base}#{ext}" } : []
  end

  # --- areas of behaviour ---------------------------------------------------

  # One row per area (sign-in, federation, posting and so on) that upstream
  # changed. Only the area's tests resolve it.
  def area_rows(changed, areas, evidence, compare)
    areas.filter_map do |name, area|
      files = changed.select { |path| area["paths"].any? { |glob| File.fnmatch?(glob, path, File::FNM_PATHNAME | File::FNM_EXTGLOB) } }
      next if files.empty?

      verdict, detail = tested(area["tests"], evidence)
      Row.new(id: "area:#{name}", kind: "area", source: compare, gem_ref: "hooks and overrides in #{name}",
              evidence: "upstream changed #{files.join(', ')}: #{detail}", verdict: verdict, test: labels(area["tests"]))
    end
  end

  # The range's other fixes, listed by hand from the release notes.
  def fix_rows(decisions, evidence, compare)
    Array(decisions["fixes"]).map do |fix|
      verdict, detail = advisory_status(fix, evidence)
      Row.new(id: "fix:#{fix['id']}", kind: "fix", source: fix["url"] || compare, gem_ref: "upstream behaviour the host must have",
              evidence: "#{fix['summary']}: #{detail}", verdict: verdict, owner: fix["owner"],
              test: labels(CoverageTests.parse(fix["tests"])).then { |text| text.empty? ? "a reviewed applicability decision" : text })
    end
  end

  def labels(tests) = tests.map(&:label).join(", ")

  # [ verdict, detail ] for tests that must all have passed.
  def tested(tests, evidence)
    return [ "unknown", "evidence not supplied for #{labels(tests)}" ] unless evidence

    failing = tests.map { |test| [ test.label, evidence.result(test) ] }.reject { |_label, status| status == "passed" }
    return [ "compatible", "passed in the supplied evidence (#{labels(tests)})" ] if failing.empty?

    [ "unknown", failing.map { |label, status| "#{label} #{status}" }.join(", ") ]
  end

  # --- security -------------------------------------------------------------

  # Every advisory fixed in the range gets a row, matched to an override or
  # not. It is compatible only with passing evidence for its tests, or a
  # reviewed decision that it does not apply.
  def security_rows(upstream, from_tag, to_tag, decisions, evidence, compare)
    from_v = Gem::Version.new(from_tag.delete_prefix("v"))
    to_v = Gem::Version.new(to_tag.delete_prefix("v"))
    advisories = Array(decisions["advisories"]).select do |a|
      Array(a["fixed_in"]).any? { |v| (fixed = Gem::Version.new(v.to_s)) > from_v && fixed <= to_v }
    end
    mapped_commits = advisories.flat_map { |a| Array(a["commits"]) }

    rows = []
    unless decisions.key?("advisories")
      rows << Row.new(id: "security:advisories", kind: "security", source: "https://github.com/mastodon/mastodon/security/advisories",
                      gem_ref: "the reviewed decisions file", verdict: "unknown",
                      evidence: "no advisory list was supplied, and upstream fix commits rarely say \"security\"",
                      test: "list the range's advisories under advisories: (an empty list means none)")
    end
    rows += release_rows(upstream.releases(from_tag, to_tag), advisories, decisions)
    rows += advisories.map do |a|
      verdict, detail = advisory_status(a, evidence)
      Row.new(id: "security:#{a['id']}", kind: "security", source: a["url"] || compare, gem_ref: Array(a["gem_refs"]).join(", ").then { |s| s.empty? ? "no direct override match" : s },
              evidence: "#{a['summary']}: #{detail}", verdict: verdict, test: labels(CoverageTests.parse(a["tests"])).then { |s| s.empty? ? "a reviewed applicability decision" : s },
              owner: a["owner"])
    end
    upstream.log(from_tag, to_tag).each do |line|
      sha, subject = line.split(" ", 2)
      next unless subject.to_s.match?(SECURITY_COMMIT)
      next if mapped_commits.any? { |c| sha.start_with?(c.to_s) && !c.to_s.empty? }

      policy_only = upstream.security_policy_only?(sha)
      rows << Row.new(id: "security:commit:#{sha[0, 12]}", kind: "security", source: "https://github.com/mastodon/mastodon/commit/#{sha}",
                      gem_ref: policy_only ? "no runtime changes" : "no advisory mapped",
                      evidence: policy_only ? "only SECURITY.md changed: #{subject}" : "commit mentions security: #{subject}",
                      verdict: policy_only ? "compatible" : "unknown",
                      test: policy_only ? "git diff-tree (renames disabled)" : "map it to an advisory, or decide it does not apply")
    end
    rows
  end

  # An upgrade can skip releases, and an advisory of a skipped one is easy to
  # forget. So each release of the range has an advisory, or is listed as one
  # that was read and has none.
  def release_rows(releases, advisories, decisions)
    return [] unless decisions.key?("advisories")

    fixed = advisories.flat_map { |a| Array(a["fixed_in"]).map(&:to_s) }
    without = Array(decisions["releases_without_advisories"]).map(&:to_s)
    both = fixed & without
    raise Error, "releases_without_advisories: #{both.join(', ')} has an advisory" if both.any?

    (releases - fixed - without).map do |version|
      Row.new(id: "security:release:v#{version}", kind: "security", source: "https://github.com/mastodon/mastodon/releases/tag/v#{version}",
              gem_ref: "the reviewed decisions file", verdict: "unknown", evidence: "no advisory names this release as fixed_in",
              test: "read its notes, then list its advisories, or the release under releases_without_advisories:")
    end
  end

  def advisory_status(advisory, evidence)
    decision = advisory["decision"]
    if decision.is_a?(Hash) && decision["verdict"] == "not_applicable"
      return [ "unknown", "not-applicable decision needs by and reason" ] if decision["by"].to_s.empty? || decision["reason"].to_s.empty?

      return [ "compatible", "does not apply (#{decision['by']}: #{decision['reason']})" ]
    end
    tests = CoverageTests.parse(advisory["tests"])
    return [ "unknown", "no test mapped and no applicability decision" ] if tests.empty?

    tested(tests, evidence)
  end

  # --- reviewed decisions ---------------------------------------------------

  # decisions: - row: method:Account#foo
  #              verdict: compatible
  #              by: "@name"
  #              reason: ...
  #              tests: [...]
  # A decision records who decided and why; it cannot pass a security row.
  # With tests, the row is compatible only once they all passed. An `unknown`
  # row may list tests alone; `needs-fix` also needs someone to say how it was
  # fixed, because passing tests don't show that a copy was re-based.
  def apply_decisions(rows, decisions, evidence)
    entries = Array(decisions["decisions"])
    unused = entries.map { |d| d["row"] } - rows.map(&:id)
    raise Error, "decisions for rows that don't exist: #{unused.join(', ')}" if unused.any?

    by_row = entries.to_h { |d| [ d["row"], d ] }
    rows.map { |row| by_row[row.id] ? decide(row, by_row[row.id], evidence) : row }
  end

  def decide(row, decision, evidence)
    tests = CoverageTests.parse(decision["tests"])
    if row.kind == "security" || row.kind == "fix" || row.kind == "area"
      raise Error, "decision for #{row.id}: #{row.kind} rows are resolved by evidence or an applicability decision, not by row decisions"
    end
    if decision["verdict"] || tests.empty?
      raise Error, "decision for #{row.id}: verdict must be one of #{VERDICTS.join(', ')}" unless VERDICTS.include?(decision["verdict"])
      raise Error, "decision for #{row.id} needs by and reason" if decision["by"].to_s.empty? || decision["reason"].to_s.empty?
    end

    row.dup.tap do |r|
      r.owner = decision["owner"] || decision["by"] || r.owner
      r.decision = "#{decision['by']}: #{decision['reason']}" if decision["verdict"]
      r.verdict = decision["verdict"] || r.verdict
      next if tests.empty?

      verdict, detail = tested(tests, evidence)
      r.test = labels(tests)
      r.evidence = "#{r.evidence}; #{detail}"
      r.tested = true
      r.verdict = verdict if decision["verdict"] == "compatible" || r.verdict == "unknown"
    end
  end

  def markdown(matrix)
    md = +"# Impact and security coverage: #{matrix['from']} -> #{matrix['to']}\n\n"
    md << "Generated by `bin/check-upgrade-impact` from upstream #{matrix['compare']} (#{matrix['changed_files']} changed files). "
    md << "Read-only: baselines were not refreshed.\n\n"
    md << "Status: **#{matrix['status']}** (#{matrix['counts'].map { |v, n| "#{n} #{v}" }.join(', ')}).\n\n"
    md << "Unresolved security rows: #{matrix['blocking'].join(', ')}\n\n" if matrix["blocking"].any?
    md << "| Row | Source | Gem file or hook | Evidence | Verdict | Required test | Owner |\n"
    md << "| --- | --- | --- | --- | --- | --- | --- |\n"
    matrix["rows"].each do |r|
      evidence = [ r["evidence"], ("decided by #{r['decision']}" if r["decision"]) ].compact.join("; ")
      md << "| `#{r['id']}` | #{r['source']} | #{cell(r['gem_ref'])} | #{cell(evidence)} | #{r['verdict']} | #{cell(r['test'])} | #{r['owner']} |\n"
    end
    md << "| _none_ | | | | | | |\n" if matrix["rows"].empty?
    md
  end

  def cell(text) = text.to_s.gsub(/[\\|]/) { |c| "\\#{c}" }.tr("\n", " ")
end
