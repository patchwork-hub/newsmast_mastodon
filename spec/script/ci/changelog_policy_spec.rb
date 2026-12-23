# frozen_string_literal: true

require "open3"
require "rbconfig"
require "tmpdir"
require_relative "../../../script/ci/changelog_policy"

RSpec.describe ChangelogPolicy do
  def missing(*files, labels: []) = described_class.missing_for(changed_files: files, labels: labels)

  %w[app/x.rb lib/x.rb bin/x db/migrate/1_x.rb spec/x_spec.rb Gemfile Gemfile.lock newsmast_mastodon.gemspec Rakefile .github/workflows/ci.yml].each do |path|
    it "asks for an entry when #{path} changed" do
      expect(missing(path, "README.md")).to eq([ path ])
      expect(missing(path, "CHANGELOG.md")).to be_empty
    end
  end

  it "asks for none for documentation, or with the no-changelog label" do
    expect(missing("README.md", "docs/ci/jobs.md", ".github/CODEOWNERS")).to be_empty
    expect(missing("app/x.rb", labels: [ "no-changelog" ])).to be_empty
    expect(missing("app/x.rb", labels: [ "not-no-changelog" ])).to eq([ "app/x.rb" ])
  end

  it "accepts only the changelog of the gem" do
    expect(missing("app/x.rb", "docs/CHANGELOG.md")).to eq([ "app/x.rb" ])
  end

  describe "in a repository" do
    around { |example| Dir.mktmpdir { |dir| Dir.chdir(dir) { example.run } } }

    def git(*args)
      out, status = Open3.capture2e("git", "-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false", *args)
      raise out unless status.success?

      out.strip
    end

    def commit(path)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, rand.to_s)
      git("add", ".")
      git("commit", "-qm", path)
      git("rev-parse", "HEAD")
    end

    def run(env)
      Open3.capture2e({ "BASE_SHA" => nil, "LABELS" => nil }.merge(env), RbConfig.ruby, File.expand_path("../../../script/ci/changelog_policy.rb", __dir__))
    end

    it "fails a change without an entry, and passes it with one or with the label" do
      git("init", "-q")
      base = commit("README.md")
      commit("app/x.rb")

      output, status = run("BASE_SHA" => base)
      expect(status.exitstatus).to eq(1)
      expect(output).to include("::error::CHANGELOG.md must be updated", "app/x.rb")
      expect(run("BASE_SHA" => base, "LABELS" => '["no-changelog"]').last).to be_success

      commit("CHANGELOG.md")
      expect(run("BASE_SHA" => base).last).to be_success
    end

    it "passes a push without a previous commit, and fails when the base is unknown" do
      git("init", "-q")
      commit("app/x.rb")
      expect(run("BASE_SHA" => "0" * 40).last).to be_success
      expect(run("BASE_SHA" => "").last).to be_success
      expect(run("BASE_SHA" => "1" * 40).last).not_to be_success
      expect(run("BASE_SHA" => "1" * 40, "LABELS" => '["no-changelog"]').last).to be_success
    end
  end
end
