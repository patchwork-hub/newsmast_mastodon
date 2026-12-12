# frozen_string_literal: true

require "open3"
require "rbconfig"
require "tmpdir"
require_relative "../../../script/ci/release_flow"

RSpec.describe ReleaseFlow do
  def changelog(unreleased: "", released: { "4.7.7.0" => "- First release.\n" }, extra: nil)
    text = +"# Changelog\n\n## [Unreleased]\n\n#{unreleased}"
    text << "\n## [#{extra}] - 2026-12-20\n\n- Patch.\n" if extra
    released.each { |version, body| text << "\n## [#{version}] - 2026-12-12\n\n#{body}" }
    text
  end

  def check(**overrides)
    described_class.check(
      base_ref: "mastodon-4.7.7",
      head_ref: "fix/thing",
      base_version: "4.7.7.0",
      head_version: "4.7.7.0",
      base_changelog: changelog,
      head_changelog: changelog(unreleased: "- A fix.\n"),
      tags: [ "v4.7.6.0", "v4.7.7.0" ],
      **overrides
    )
  end

  it "accepts an everyday change into the release branch" do
    expect(check).to be_ok
  end

  describe "branch names" do
    it "rejects a pull request into a four-part release branch and names the right one" do
      result = check(base_ref: "mastodon-4.7.7.1")

      expect(result).not_to be_ok
      expect(result.errors.join).to include("`mastodon-4.7.7.1`, which is not a release branch", "Change the base to `mastodon-4.7.7`")
    end

    it "rejects a v-prefixed release branch name" do
      expect(check(base_ref: "mastodon-v4.7.7").errors.join).to include("Change the base to `mastodon-4.7.7`")
    end

    it "rejects a feature branch that uses the release branch prefix" do
      expect(check(head_ref: "mastodon-4.7.6-camfed-cognito").errors.join).to include("reserved for release branches")
    end

    it "accepts main and feature-branch bases" do
      expect(check(base_ref: "main")).to be_ok
      expect(check(base_ref: "feat/parent")).to be_ok
    end
  end

  it "rejects a version from another Mastodon line on a release branch" do
    result = check(base_ref: "mastodon-4.7.6", base_version: "4.7.6.0", head_version: "4.7.7.0",
                   head_changelog: changelog(released: { "4.7.7.0" => "- x\n" }), tags: [])

    expect(result.errors.join).to include("Versions on this branch must be 4.7.6.N")
  end

  describe "release pull requests" do
    let(:release_changelog) { changelog(extra: "4.7.7.1") }

    it "accepts the next patch level with a dated entry and an empty Unreleased" do
      expect(check(head_version: "4.7.7.1", head_changelog: release_changelog)).to be_ok
    end

    it "rejects a skipped patch level" do
      result = check(head_version: "4.7.7.2", head_changelog: changelog(extra: "4.7.7.2"))

      expect(result.errors.join).to include("raises the patch level by exactly one: use 4.7.7.1")
    end

    it "rejects a version that is already tagged" do
      result = check(head_version: "4.7.7.1", head_changelog: release_changelog, tags: [ "v4.7.7.0", "v4.7.7.1" ])

      expect(result.errors.join).to include("v4.7.7.1 is already released")
    end

    it "rejects a bump without a dated CHANGELOG entry" do
      result = check(head_version: "4.7.7.1", head_changelog: changelog)

      expect(result.errors.join).to include("dated `## [4.7.7.1] - YYYY-MM-DD` entry")
    end

    it "rejects a release that leaves entries under Unreleased" do
      result = check(head_version: "4.7.7.1", head_changelog: changelog(unreleased: "- Left behind.\n", extra: "4.7.7.1"))

      expect(result.errors.join).to include("still has entries under `## [Unreleased]`")
    end

    it "accepts the first release of a new Mastodon line" do
      result = check(base_ref: "mastodon-4.7.8", head_version: "4.7.8.0", head_changelog: changelog(extra: "4.7.8.0"))

      expect(result).to be_ok
    end

    it "rejects a new Mastodon line that does not start at .0" do
      result = check(base_ref: "mastodon-4.7.8", head_version: "4.7.8.1", head_changelog: changelog(extra: "4.7.8.1"))

      expect(result.errors.join).to include("must be 4.7.8.0")
    end

    it "rejects going back to an older Mastodon line" do
      result = check(base_ref: "feat/parent", head_version: "4.7.6.1", head_changelog: changelog(extra: "4.7.6.1"))

      expect(result.errors.join).to include("goes back from 4.7.7.0 to 4.7.6.1")
    end
  end

it "lets main take a released version from a release line" do
  released = changelog(unreleased: "- Next.\n", released: { "4.7.7.0" => "- First release.\n", "4.6.5.0" => "- Old.\n" })
  result = check(base_ref: "main", head_ref: "mastodon-4.7.7", base_version: "4.6.5.0", head_version: "4.7.7.0",
                 base_changelog: changelog(released: { "4.6.5.0" => "- Old.\n" }), head_changelog: released)

  expect(result).to be_ok
end

  describe "released CHANGELOG entries" do
    let(:edited) { changelog(unreleased: "- A fix.\n", released: { "4.7.7.0" => "- First release, edited.\n" }) }

    it "rejects editing the entry of a tagged version" do
      expect(check(head_changelog: edited).errors.join).to include("released versions (`4.7.7.0`)")
    end

    it "allows the edit with the release-history-edit label, as a notice" do
      result = check(head_changelog: edited, labels: [ "release-history-edit" ])

      expect(result).to be_ok
      expect(result.notices.join).to include("`4.7.7.0`")
    end

    it "allows dating the heading of an untagged version" do
      base = "# Changelog\n\n## [Unreleased]\n\n## [4.7.6.0] - Unreleased\n\n- x\n"
      head = "# Changelog\n\n## [Unreleased]\n\n## [4.7.6.0] - 2026-12-12\n\n- x\n"

      expect(check(base_changelog: base, head_changelog: head, tags: [ "v4.7.6.0" ])).to be_ok
    end
  end

  describe "script/ci/check_release_flow.rb" do
    let(:script) { File.expand_path("../../../script/ci/check_release_flow.rb", __dir__) }

    def sh(dir, *cmd)
      out, err, status = Open3.capture3(*cmd, chdir: dir)
      raise "#{cmd.join(' ')}: #{err}" unless status.success?

      out
    end

    def commit(dir, version:, changelog:, message:)
      FileUtils.mkdir_p(File.join(dir, "lib/newsmast_mastodon"))
      File.write(File.join(dir, "lib/newsmast_mastodon/version.rb"), %(module NewsmastMastodon\n  VERSION = "#{version}"\nend\n))
      File.write(File.join(dir, "CHANGELOG.md"), changelog)
      sh(dir, "git", "add", "-A")
      sh(dir, "git", "-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false",
         "commit", "-q", "-m", message)
      sh(dir, "git", "rev-parse", "HEAD").strip
    end

    it "passes a valid release pull request and fails a skipped patch level" do
      Dir.mktmpdir do |dir|
        sh(dir, "git", "init", "-q", "-b", "mastodon-4.7.7")
        base = commit(dir, version: "4.7.7.0", changelog: changelog, message: "base")
        sh(dir, "git", "-c", "tag.gpgsign=false", "tag", "v4.7.7.0")
        sh(dir, "git", "switch", "-q", "-c", "chore/release")
        good = commit(dir, version: "4.7.7.1", changelog: changelog(extra: "4.7.7.1"), message: "release")

        out, _err, status = Open3.capture3(RbConfig.ruby, script, "mastodon-4.7.7", "chore/release", base, good, chdir: dir)
        expect(status).to be_success, out

        bad = commit(dir, version: "4.7.7.2", changelog: changelog(extra: "4.7.7.2"), message: "skip")
        out, _err, status = Open3.capture3(RbConfig.ruby, script, "mastodon-4.7.7", "chore/release", base, bad, chdir: dir)
        expect(status).not_to be_success
        expect(out).to include("::error::", "use 4.7.7.1", "docs/release-flow.md")
      end
    end
  end
end
