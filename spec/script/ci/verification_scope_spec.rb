# frozen_string_literal: true

require "stringio"
require "tmpdir"
require "yaml"
require_relative "../../../script/ci/verification_scope"

RSpec.describe VerificationScope do
  def applies?(*files, event: "pull_request", branch: "mastodon-4.7.7")
    described_class.decide(event_name: event, target_branch: branch, changed_files: files).applies
  end

  it "skips pull requests that only touch documentation or repository settings" do
    expect(applies?("README.md", "docs/ci/jobs.md", "CHANGELOG.md", ".github/CODEOWNERS", ".github/ISSUE_TEMPLATE/bug.yml",
                    ".github/workflows/security.yml", ".agents/skills/mastodon-upgrade/SKILL.md")).to be(false)
  end

  %w[
    app/models/concerns/account.rb lib/newsmast_mastodon/version.rb db/migrate/1_x.rb config/upgrade_policy.yml config/upgrade_coverage.yml
    script/upgrade/coverage_check.rb spec/integration/search_spec.rb newsmast_mastodon.gemspec Gemfile bin/upgrade
    .github/workflows/ci.yml .github/workflows/upgrade-verification.yml .github/workflows/staging-smoke.yml script/staging/smoke_checks.rb .github/workflows/release.yml .github/actions/setup/action.yml
    docs/internal/mastodon-upgrade/reports/impact-4.7.7.yml app/views/notice.md new-directory/file
  ].each do |path|
    it "runs when #{path} changed, also next to documentation" do
      expect(applies?("README.md", path)).to be(true)
    end
  end

  it "never skips a push to a release branch or a manual run" do
    expect(applies?("README.md", event: "push")).to be(true)
    expect(applies?("README.md", event: "workflow_dispatch", branch: "main")).to be(true)
  end

  it "skips main, which only receives verified releases, but no other branch" do
    expect(applies?("app/x.rb", event: "push", branch: "main")).to be(false)
    expect(applies?("README.md", branch: "mastodon-next")).to be(true)
    expect(applies?("README.md", branch: "")).to be(true)
  end

  it "runs when the changed files are not known" do
    expect(applies?).to be(true)
  end

  it "writes the answer for the workflow" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "output")
      out = StringIO.new
      env = { "EVENT_NAME" => "pull_request", "TARGET_BRANCH" => "mastodon-4.7.7", "CHANGED_FILES" => "README.md\ndocs/a.md\n", "GITHUB_OUTPUT" => path }
      expect(described_class.run(env: env, out: out)).to eq(0)
      expect(File.read(path)).to eq("applies=false\nfrontend_reuse=false\n")
      expect(out.string).to include("are skipped: only documentation")
    end
  end

  %w[upgrade-verification staging-smoke].each do |job|
    it "decides the #{job} job in CI, and nothing else starts that workflow on its own" do
      root = File.expand_path("../../..", __dir__)
      ci = YAML.safe_load_file(File.join(root, ".github/workflows/ci.yml"), aliases: true)["jobs"]
      expect(ci[job]).to include("needs" => "verification-scope", "uses" => "./.github/workflows/#{job}.yml",
                                 "if" => "${{ needs.verification-scope.outputs.applies == 'true' }}")
      # YAML 1.1 reads the key `on` as true.
      triggers = YAML.safe_load_file(File.join(root, ".github/workflows/#{job}.yml"), aliases: true)[true]
      expect(triggers.keys).to contain_exactly("workflow_call", "workflow_dispatch")
    end
  end

  describe "the check of the reused frontend build" do
    def reuse?(*files, event: "pull_request", branch: "mastodon-4.7.7")
      described_class.frontend_reuse?(event_name: event, target_branch: branch, changed_files: files)
    end

    %w[
      .github/actions/test-frontend/action.yml .github/actions/test-frontend/build_key.sh .github/actions/test-frontend/reuse_build.rake
      .github/actions/setup/action.yml .github/workflows/upgrade-verification.yml .github/workflows/frontend-reuse.yml
      script/ci/frontend_reuse.rb script/ci/frontend_page.rb lib/newsmast_mastodon/install_manifest.rb lib/tasks/newsmast_mastodon/install.rake newsmast_mastodon.gemspec
    ].each do |path|
      it "runs when #{path} changed" do
        root = File.expand_path("../../..", __dir__)
        expect(File).to exist(File.join(root, path))
        expect(reuse?("README.md", path)).to be(true)
      end
    end

    it "runs when the changed files are not known, and in a manual run" do
      expect([ reuse?, reuse?(event: "workflow_dispatch", branch: "main") ]).to all(be(true))
    end

    it "is skipped for other changes, on pushes and on the way to main" do
      expect([ reuse?("app/models/x.rb", "README.md"), reuse?(event: "push"), reuse?("newsmast_mastodon.gemspec", branch: "main") ]).to all(be(false))
    end

    it "is decided in CI, and runs on a schedule of its own" do
      root = File.expand_path("../../..", __dir__)
      jobs = YAML.safe_load_file(File.join(root, ".github/workflows/ci.yml"), aliases: true)["jobs"]
      expect(jobs["frontend-reuse"]).to include("uses" => "./.github/workflows/frontend-reuse.yml",
                                                "if" => "${{ needs.verification-scope.outputs.frontend_reuse == 'true' }}")
      expect(jobs["verification-scope"]["outputs"]).to include("frontend_reuse" => "${{ steps.scope.outputs.frontend_reuse }}")
      expect(YAML.safe_load_file(File.join(root, ".github/workflows/frontend-reuse.yml"), aliases: true)[true].keys)
        .to contain_exactly("workflow_call", "workflow_dispatch", "schedule")
    end
  end

  describe "the checks before the long jobs" do
    let(:jobs) { YAML.safe_load_file(File.expand_path("../../../.github/workflows/ci.yml", __dir__), aliases: true)["jobs"] }
    let(:preflight) { jobs["verification-scope"]["steps"].find { |step| step["name"] == "Check the pull request before the long jobs start" } }

    # A push to a release branch must be verified whatever its changelog says.
    it "run on pull requests only, in the job that the long jobs wait for" do
      expect(preflight["if"]).to eq("${{ github.event_name == 'pull_request' }}")
      expect(preflight["run"]).to include("script/ci/changelog_policy.rb", "script/ci/feature_catalog.rb", "script/ci/check_release_flow.rb", "script/ci/preflight.rb")
      expect(preflight).not_to have_key("continue-on-error")
      %w[host-integration upgrade-verification staging-smoke frontend-reuse].each { |job| expect(jobs[job]["needs"]).to eq("verification-scope") }
    end

    # Neither may depend on a job that some events skip: GitHub then skips it too.
    it "leave the scope job itself without conditions" do
      expect(jobs["verification-scope"].keys).not_to include("if", "needs")
      expect(jobs["host-integration"]).not_to have_key("if")
      expect(jobs["ci-ok"]["if"]).to eq("always()")
    end

    it "report every problem at once" do
      Dir.mktmpdir do |dir|
        # Each check fails, and leaves a trace that it ran.
        File.write(File.join(dir, "ruby"), "#!/bin/sh\necho \"$1\" >> #{dir}/ran\nexit 1\n")
        File.write(File.join(dir, "git"), "#!/bin/sh\nexit 0\n")
        File.chmod(0o755, File.join(dir, "ruby"), File.join(dir, "git"))
        env = { "PATH" => "#{dir}:#{ENV.fetch('PATH')}", "BASE_REF" => "b", "HEAD_REF" => "h", "BASE_SHA" => "1", "HEAD_SHA" => "2", "LABELS" => "[]" }
        expect(system(env, "bash", "-e", "-c", preflight["run"], out: File::NULL)).to be(false)
        expect(File.readlines(File.join(dir, "ran"), chomp: true)).to eq(%w[script/ci/changelog_policy.rb script/ci/feature_catalog.rb script/ci/check_release_flow.rb script/ci/preflight.rb])
      end
    end
  end
end
