# frozen_string_literal: true

require "digest"
require "fileutils"
require "open3"
require "tmpdir"
require_relative "../../../script/upgrade/impact_matrix"

RSpec.describe ImpactMatrix do
  def git(repo, *args)
    out, err, status = Open3.capture3("git", "-C", repo, "-c", "user.name=spec", "-c", "user.email=spec@example.test",
                                      "-c", "commit.gpgsign=false", "-c", "tag.gpgsign=false", *args)
    raise "git #{args.join(' ')} failed: #{err}" unless status.success?

    out
  end

  def write(root, path, content)
    FileUtils.mkdir_p(File.dirname(File.join(root, path)))
    File.write(File.join(root, path), content)
  end

  ACCOUNT_BEFORE = <<~RUBY
    class Account < ApplicationRecord
      before_validation :normalize
      validates :username, presence: true

      def display_label
        username
      end

      def follow!(target)
        follows.create!(target: target)
      end

      def old_lookup
        find_by(x: 1)
      end

      def touch_stats
        stats.touch
      end

      def untouched
        1
      end
    end
  RUBY

  ACCOUNT_AFTER = <<~RUBY
    class Account < ApplicationRecord
      before_validation :normalize
      validates :username, presence: true
      after_commit :reindex

      def display_label
        username.presence || "@" + acct
      end

      def follow!(target, notify: true)
        follows.create!(target: target, notify: notify)
      end

      def new_lookup
        find_by(x: 1)
      end

      def touch_stats
        stats.touch(time: Time.now.utc)
      end

      def untouched
        1
      end
    end
  RUBY

  GEM_MODULE = <<~RUBY
    module NewsmastMastodon
      module AccountExtension
        def display_label
          "custom"
        end

        def follow!(target)
          super
        end

        def old_lookup
          super
        end

        def touch_stats
          super
        end

        def untouched
          2
        end

        def gem_only
          3
        end
      end
    end
  RUBY

  around do |example|
    Dir.mktmpdir do |dir|
      @upstream = File.join(dir, "mastodon")
      @gem = File.join(dir, "gem")
      FileUtils.mkdir_p(@upstream)
      git(@upstream, "init", "-q")
      write(@upstream, "app/models/account.rb", ACCOUNT_BEFORE)
      write(@upstream, "app/javascript/mastodon/actions/compose.js", "export const a = 1;\n")
      write(@upstream, "app/javascript/mastodon/api.js", "export default function api() {}\n")
      write(@upstream, "app/javascript/mastodon/utils/stable.js", "export const s = 1;\n")
      git(@upstream, "add", "-A")
      git(@upstream, "commit", "-qm", "Mastodon 4.7.6")
      git(@upstream, "tag", "v4.7.6")

      write(@upstream, "app/models/account.rb", ACCOUNT_AFTER)
      write(@upstream, "app/javascript/mastodon/actions/compose.js", "export const a = 2;\n")
      write(@upstream, "app/javascript/mastodon/api.js", "export default function api(opts) {}\n")
      write(@upstream, "db/migrate/20261201000000_add_flag.rb", "class AddFlag < ActiveRecord::Migration[8.0]; end\n")
      git(@upstream, "add", "-A")
      git(@upstream, "commit", "-qm", "Change accounts")
      write(@upstream, "app/policies/status_policy.rb", "class StatusPolicy; end\n")
      git(@upstream, "add", "-A")
      git(@upstream, "commit", "-qm", "Fix XSS in status policy")
      git(@upstream, "tag", "v4.7.7")

      write(@gem, "config/initializers/prepend_concerns.rb", "Account.prepend(AccountExtension)\n")
      write(@gem, "lib/newsmast_mastodon/account_extension.rb", GEM_MODULE)
      write(@gem, "config/override_baselines.yml", <<~YAML)
        overrides:
        - path: app/javascript/mastodon/actions/compose.js
          upstream: true
          baseline_sha256: x
      YAML
      write(@gem, "app/javascript/newsmast_mastodon/mastodon/actions/compose.js",
            "import api from '../api';\nimport { s } from 'mastodon/utils/stable';\nexport const a = 3;\n")
      example.run
    end
  end

  def build(decisions: {}, evidence: nil, from: "4.7.6", to: "v4.7.7", **options)
    described_class.build(upstream: described_class::Upstream.new(@upstream), from: from, to: to, gem_root: @gem,
                          decisions: decisions, evidence: evidence, owner: "@team", **options)
  end

  def example(file, status = "passed", description = "x")
    { "file_path" => "./#{file}", "full_description" => description, "status" => status }
  end

  def row(matrix, id) = matrix["rows"].find { |r| r["id"] == id }

  it "distinguishes missing paths and directories from an unavailable tracked blob" do
    upstream = described_class::Upstream.new(@upstream)
    tag = "v4.7.6"
    path = "app/models/account.rb"
    expect(upstream.read(tag, "app/models/missing.rb")).to be_nil
    expect(upstream.read(tag, "app/models")).to be_nil

    oid = git(@upstream, "rev-parse", "#{tag}:#{path}").strip
    blob = File.join(@upstream, ".git/objects", oid[0, 2], oid[2..])
    File.rename(blob, "#{blob}.offline")
    expect { upstream.read(tag, path) }.to raise_error(ImpactMatrix::Error, /v4\.7\.6:app\/models\/account\.rb/)
    File.rename("#{blob}.offline", blob)
    expect(upstream.read(tag, path)).to eq(ACCOUNT_BEFORE)
  end

  it "reports a replaced class method, also one that upstream defines in a concern" do
    write(@gem, "config/initializers/prepend_concerns.rb", "Account.include(SearchExtension)\n")
    write(@gem, "lib/newsmast_mastodon/search_extension.rb", <<~RUBY)
      module NewsmastMastodon
        module SearchExtension
          class_methods do
            def search_for(terms) = find_by(name: terms)
            def untouched(terms) = terms
          end
        end
      end
    RUBY
    concern = "module Account::Search\n  class_methods do\n    def search_for(terms) = %s\n    def untouched(terms) = 1\n  end\nend\n"
    { "v4.7.8" => "terms", "v4.7.9" => "terms.first(512)" }.each do |tag, body|
      write(@upstream, "app/models/concerns/account/search.rb", format(concern, body))
      git(@upstream, "add", "-A")
      git(@upstream, "commit", "-qm", tag)
      git(@upstream, "tag", tag)
    end

    matrix = build(from: "4.7.8", to: "4.7.9")
    expect(row(matrix, "method:Account.search_for")).to include("verdict" => "needs-fix", "source" => %r{app/models/concerns/account/search\.rb})
    expect(row(matrix, "method:Account.untouched")).to be_nil
  end

  it "classifies prepended methods: replaced bodies, renamed methods and super signatures" do
    matrix = build
    expect(row(matrix, "method:Account#display_label")).to include("verdict" => "needs-fix", "owner" => "@team")
    expect(row(matrix, "method:Account#display_label")["evidence"]).to include("replaces it without super")
    expect(row(matrix, "method:Account#old_lookup")).to include("verdict" => "needs-fix")
    expect(row(matrix, "method:Account#old_lookup")["evidence"]).to include("removed or renamed upstream", "calls super on")
    expect(row(matrix, "method:Account#follow!")["evidence"]).to include("signature changed (target -> target, notify: true)")
    expect(row(matrix, "method:Account#touch_stats")).to include("verdict" => "compatible")
    expect(row(matrix, "method:Account#untouched")).to be_nil
    expect(row(matrix, "method:Account#gem_only")).to be_nil
    expect(row(matrix, "method:Account#display_label")).to include(
      "source" => "https://github.com/mastodon/mastodon/blob/v4.7.7/app/models/account.rb",
      "gem_ref" => "NewsmastMastodon::AccountExtension (lib/newsmast_mastodon/account_extension.rb)",
      "test" => "add spec/lib/newsmast_mastodon/account_extension_spec.rb"
    )
  end

  it "flags callbacks, overrides, indirect imports, auth policies and migrations" do
    matrix = build
    expect(row(matrix, "callback:Account")["evidence"]).to include("added after_commit :reindex")
    expect(row(matrix, "override:app/javascript/mastodon/actions/compose.js")).to include("verdict" => "needs-fix")
    expect(row(matrix, "import:app/javascript/mastodon/actions/compose.js->app/javascript/mastodon/api.js"))
      .to include("verdict" => "unknown", "gem_ref" => "app/javascript/newsmast_mastodon/mastodon/actions/compose.js")
    expect(matrix["rows"].map { |r| r["id"] }).not_to include(a_string_including("utils/stable"))
    expect(row(matrix, "auth:app/policies/status_policy.rb")).to include("verdict" => "unknown")
    expect(row(matrix, "migration:db/migrate/20261201000000_add_flag.rb")).to include("test" => "host-db")
  end

  it "compares whole callback and validation calls, in declaration order" do
    calls = ->(text) { described_class.callbacks("class A\n#{text}\nend\n") }
    expect(calls.call("before_save :a\nbefore_save :b")).not_to eq(calls.call("before_save :b\nbefore_save :a"))
    expect(calls.call("validates :x,\n  length: { maximum: 5 }")).not_to eq(calls.call("validates :x,\n  length: { maximum: 9 }"))
    expect(calls.call("after_commit do\n  a\nend")).not_to eq(calls.call("after_commit do\n  b\nend"))
    expect(calls.call("with_options if: :a do\n  validates :x\nend")).not_to eq(calls.call("with_options if: :b do\n  validates :x\nend"))
    expect(calls.call("skip_before_action :a\nvalidates_length_of :x").size).to eq(2)
    expect(calls.call("def x\n  after_party\nend")).to be_empty
    expect(described_class.callbacks(nil)).to eq([])
  end

  it "reports callbacks that only changed order" do
    write(@upstream, "app/models/account.rb", ACCOUNT_AFTER.sub("  after_commit :reindex\n", "").sub("  before_validation :normalize\n", "")
                                                           .sub("presence: true\n", "presence: true\n  before_validation :normalize\n"))
    git(@upstream, "commit", "-qam", "Reorder")
    git(@upstream, "tag", "-f", "v4.7.7")
    expect(row(build, "callback:Account")["evidence"]).to include("same calls, in another order")
  end

  it "flags imports that were removed upstream, and directories whose index changed" do
    write(@upstream, "app/javascript/mastodon/widgets/index.js", "export const w = 1;\n")
    git(@upstream, "rm", "-q", "app/javascript/mastodon/utils/stable.js")
    git(@upstream, "add", "-A")
    git(@upstream, "commit", "-qm", "Remove a helper")
    git(@upstream, "tag", "-f", "v4.7.7")
    write(@gem, "app/javascript/newsmast_mastodon/mastodon/actions/compose.js",
          "import { s } from 'mastodon/utils/stable';\nimport { w } from '../widgets';\nimport { z } from './never_existed';\n")
    importer = "import:app/javascript/mastodon/actions/compose.js"
    matrix = build
    expect(row(matrix, "#{importer}->app/javascript/mastodon/utils/stable.js")).to include(
      "verdict" => "needs-fix", "evidence" => a_string_including("removed or renamed upstream"),
      "source" => "https://github.com/mastodon/mastodon/blob/v4.7.6/app/javascript/mastodon/utils/stable.js"
    )
    expect(row(matrix, "#{importer}->app/javascript/mastodon/widgets/index.js")).to include("verdict" => "unknown")
    expect(matrix["rows"].map { |r| r["id"] }).not_to include(a_string_including("never_existed"))
  end

  it "does not count a security test with pending examples as coverage" do
    file = "spec/integration/upstream_security_spec.rb"
    advisory = { "id" => "GHSA-1", "fixed_in" => [ "4.7.7" ], "tests" => [ file ] }
    resolve = ->(*statuses) { row(build(decisions: { "advisories" => [ advisory ] }, evidence: { "examples" => statuses.map { |s| example(file, s) } }), "security:GHSA-1") }
    expect(resolve.call("passed", "pending")).to include("verdict" => "unknown", "evidence" => a_string_including("had pending examples"))
    expect(resolve.call("passed")).to include("verdict" => "compatible")
  end

  it "gives each changed area a row that only its own tests resolve" do
    areas = CoverageTests.load_areas("areas" => {
      "moderation" => { "paths" => [ "app/policies/**/*" ], "tests" => [ "spec/a_spec.rb", { "suite" => "upstream", "file" => "spec/policies/status_policy_spec.rb" } ] },
      "untouched" => { "paths" => [ "app/mailers/**/*" ], "tests" => [ "spec/b_spec.rb" ] }
    })
    area = ->(evidence) { row(build(areas: areas, evidence: evidence), "area:moderation") }

    expect(area.call(nil)).to include("verdict" => "unknown", "test" => "spec/a_spec.rb, Mastodon's spec/policies/status_policy_spec.rb")
    # Everything passed, but not the example that is needed, or not in its suite.
    unrelated = { "engine" => { "examples" => [ example("spec/a_spec.rb"), example("spec/policies/status_policy_spec.rb") ] },
                  "upstream" => { "examples" => [ example("spec/policies/other_spec.rb") ] } }
    expect(area.call(unrelated)).to include("verdict" => "unknown", "evidence" => a_string_including("Mastodon's spec/policies/status_policy_spec.rb did not run"))

    unrelated["upstream"]["examples"] << example("spec/policies/status_policy_spec.rb")
    expect(area.call(unrelated)).to include("verdict" => "compatible")
    expect(row(build(areas: areas), "area:untouched")).to be_nil
  end

  it "resolves an undecided row by tests, but a needs-fix row only by a decision with passing tests" do
    tests = [ { "suite" => "upstream", "file" => "spec/models/account_spec.rb", "description" => "Account labels" } ]
    passed = { "upstream" => { "examples" => [ example("spec/models/account_spec.rb", "passed", "Account labels") ] } }
    other = { "upstream" => { "examples" => [ example("spec/models/account_spec.rb", "passed", "Account other") ] } }
    decided = ->(id, evidence, extra = {}) { row(build(decisions: { "decisions" => [ { "row" => id, "tests" => tests }.merge(extra) ] }, evidence: evidence), id) }
    by = { "verdict" => "compatible", "by" => "@reviewer", "reason" => "ported" }

    expect(decided.call("callback:Account", passed)).to include("verdict" => "compatible", "tested" => true)
    expect(decided.call("callback:Account", other)).to include("verdict" => "unknown")
    expect(decided.call("method:Account#display_label", passed)).to include("verdict" => "needs-fix")
    expect(decided.call("method:Account#display_label", passed, by)).to include("verdict" => "compatible")
    expect(decided.call("method:Account#display_label", other, by)).to include("verdict" => "unknown", "evidence" => a_string_including("did not run"))
  end

  it "gives the range's other fixes a row and rejects decisions for rows that don't exist" do
    fix = { "id" => "1", "summary" => "A fix", "tests" => [ "spec/a_spec.rb" ] }
    expect(row(build(decisions: { "fixes" => [ fix ] }), "fix:1")).to include("verdict" => "unknown")
    expect(row(build(decisions: { "fixes" => [ fix ] }, evidence: { "examples" => [ example("spec/a_spec.rb") ] }), "fix:1")).to include("verdict" => "compatible")
    gone = { "row" => "callback:Gone", "verdict" => "compatible", "by" => "@reviewer", "reason" => "x" }
    expect { build(decisions: { "decisions" => [ gone ] }) }.to raise_error(ImpactMatrix::Error, /don't exist: callback:Gone/)
  end

  it "identifies policy documentation only when the entire commit changes just SECURITY.md" do
    write(@upstream, "SECURITY.md", "Supported versions")
    git(@upstream, "add", "-A")
    git(@upstream, "commit", "-qm", "Update security policy")
    docs = git(@upstream, "rev-parse", "HEAD").strip[0, 12]
    write(@upstream, "SECURITY.md", "New versions")
    write(@upstream, "app/models/account.rb", ACCOUNT_BEFORE)
    git(@upstream, "add", "-A")
    git(@upstream, "commit", "-qm", "Update security policy")
    mixed = git(@upstream, "rev-parse", "HEAD").strip[0, 12]
    git(@upstream, "tag", "v4.7.8")

    matrix = build(to: "4.7.8")
    expect(row(matrix, "security:commit:#{docs}")).to include("verdict" => "compatible", "evidence" => include("SECURITY.md"))
    expect(matrix["blocking"]).to include("security:commit:#{mixed}")
  end

  it "gives every security entry a row and blocks until evidence or a decision resolves it" do
    advisories = [
      { "id" => "GHSA-unmapped", "summary" => "An unmapped advisory", "fixed_in" => [ "4.7.7" ] },
      { "id" => "GHSA-tested", "summary" => "LD signatures", "fixed_in" => [ "4.7.7" ], "tests" => [ "spec/integration/upstream_security_spec.rb" ] },
      { "id" => "GHSA-older", "summary" => "Fixed before the range", "fixed_in" => [ "4.7.6" ] }
    ]
    matrix = build(decisions: { "advisories" => advisories })
    expect(row(matrix, "security:GHSA-unmapped")).to include("verdict" => "unknown", "gem_ref" => "no direct override match")
    expect(row(matrix, "security:GHSA-tested")["evidence"]).to include("evidence not supplied")
    expect(row(matrix, "security:GHSA-older")).to be_nil
    commit_row = matrix["rows"].find { |r| r["id"].start_with?("security:commit:") }
    expect(commit_row["evidence"]).to include("Fix XSS in status policy")
    expect(matrix["blocking"]).to include("security:GHSA-unmapped", "security:GHSA-tested", commit_row["id"])

    sha = git(@upstream, "rev-parse", "v4.7.7").strip
    advisories[0]["decision"] = { "verdict" => "not_applicable", "by" => "@reviewer", "reason" => "the gem does not touch it" }
    advisories[0]["commits"] = [ sha[0, 12] ]
    evidence = { "examples" => [ { "file_path" => "./spec/integration/upstream_security_spec.rb", "status" => "passed" } ] }
    resolved = build(decisions: { "advisories" => advisories }, evidence: evidence)
    expect(row(resolved, "security:GHSA-unmapped")).to include("verdict" => "compatible")
    expect(row(resolved, "security:GHSA-tested")).to include("verdict" => "compatible")
    expect(resolved["blocking"]).to be_empty
    expect(row(build, "security:advisories")).to include("verdict" => "unknown")
    expect(row(resolved, "security:advisories")).to be_nil

    failing = { "examples" => [ { "file_path" => "./spec/integration/upstream_security_spec.rb", "status" => "failed" } ] }
    expect(row(build(decisions: { "advisories" => advisories }, evidence: failing), "security:GHSA-tested")["evidence"]).to include("failed")
  end

  # An upgrade can skip releases. Their advisories are easy to forget, and
  # nothing else would say so.
  it "blocks until every release of the range is reviewed, also the skipped ones" do
    { "v4.7.8" => "one", "v4.7.9-rc.1" => "two", "v4.7.9" => "three" }.each do |tag, body|
      write(@upstream, "app/models/other.rb", "# #{body}\n")
      git(@upstream, "add", "-A")
      git(@upstream, "commit", "-qm", tag)
      git(@upstream, "tag", tag)
    end
    # A patch of an older line, which the target doesn't contain.
    git(@upstream, "checkout", "-q", "-b", "older", "v4.7.6")
    git(@upstream, "commit", "-q", "--allow-empty", "-m", "backport")
    git(@upstream, "tag", "v4.7.6.1")
    git(@upstream, "tag", "v4.7.20")
    advisory = { "id" => "GHSA-new", "summary" => "x", "fixed_in" => [ "4.7.9", "4.6.1" ] }
    unread = lambda do |**decisions|
      build(to: "4.7.9", decisions: { "advisories" => [ advisory ] }.merge(decisions.transform_keys(&:to_s)))["blocking"].grep(/release/)
    end

    expect(unread.call).to eq(%w[security:release:v4.7.7 security:release:v4.7.8])
    expect(unread.call(releases_without_advisories: [ "4.7.7" ])).to eq(%w[security:release:v4.7.8])
    expect(unread.call(releases_without_advisories: [ "4.7.7", "4.7.8" ])).to be_empty
    expect { unread.call(releases_without_advisories: [ "4.7.7", "4.7.8", "4.7.9" ]) }.to raise_error(ImpactMatrix::Error, /4\.7\.9 has an advisory/)
  end

  it "applies reviewed decisions with who and why, but never to security rows" do
    decision = { "row" => "callback:Account", "verdict" => "compatible", "by" => "@reviewer", "reason" => "indexing only" }
    expect(row(build(decisions: { "decisions" => [ decision ] }), "callback:Account"))
      .to include("verdict" => "compatible", "decision" => "@reviewer: indexing only")
    expect { build(decisions: { "decisions" => [ decision.merge("reason" => "") ] }) }.to raise_error(ImpactMatrix::Error, /by and reason/)
    expect { build(decisions: { "decisions" => [ decision.merge("verdict" => "fine") ] }) }.to raise_error(ImpactMatrix::Error, /verdict/)
    sha = git(@upstream, "rev-parse", "v4.7.7").strip[0, 12]
    expect { build(decisions: { "decisions" => [ decision.merge("row" => "security:commit:#{sha}") ] }) }
      .to raise_error(ImpactMatrix::Error, /security rows/)
  end

  it "renders a traceable Markdown matrix and never touches baselines" do
    before = Digest::SHA256.hexdigest(File.read(File.join(@gem, "config/override_baselines.yml")))
    matrix = build
    md = described_class.markdown(matrix)
    expect(md).to include("| Row | Source | Gem file or hook | Evidence | Verdict | Required test | Owner |",
                          "| `method:Account#display_label` | https://github.com/mastodon/mastodon/blob/v4.7.7/app/models/account.rb |",
                          "Status: **unresolved**")
    expect(matrix["rows"].map { |r| r["verdict"] }.uniq).to eq(%w[needs-fix unknown compatible])
    expect(Digest::SHA256.hexdigest(File.read(File.join(@gem, "config/override_baselines.yml")))).to eq(before)
    expect(git(@upstream, "status", "--porcelain")).to be_empty
  end

  it "runs from the command line and exits 1 while rows are unresolved" do
    out, status = Open3.capture2e(File.expand_path("../../../bin/check-upgrade-impact", __dir__), @upstream, "--from", "4.7.6", "--to", "4.7.7")
    expect(status.exitstatus).to eq(1)
    expect(out).to include("Impact and security coverage: v4.7.6 -> v4.7.7")
    _out, status = Open3.capture2e(File.expand_path("../../../bin/check-upgrade-impact", __dir__), @upstream, "--from", "4.7")
    expect(status.exitstatus).to eq(2)
  end
end
