# frozen_string_literal: true

require "fileutils"
require "open3"
require "rbconfig"
require "tmpdir"

RSpec.describe "script/upgrade/intake.rb" do
  let(:script) { File.expand_path("../../../script/upgrade/intake.rb", __dir__) }

  def git(repo, *args)
    _out, err, status = Open3.capture3("git", "-C", repo, "-c", "user.name=spec", "-c", "user.email=spec@example.test",
                                       "-c", "commit.gpgsign=false", "-c", "tag.gpgsign=false", *args)
    raise "git #{args.join(" ")} failed: #{err}" unless status.success?
  end

  def write(repo, path, content)
    FileUtils.mkdir_p(File.dirname(File.join(repo, path)))
    File.write(File.join(repo, path), content)
  end

  def intake(repo, from = "4.0.0", to = "v4.0.1")
    out, err, status = Open3.capture3(RbConfig.ruby, script, repo, from, to)
    raise "script failed: #{err}" unless status.success?

    out
  end

  around do |example|
    Dir.mktmpdir do |repo|
      @repo = repo
      git(repo, "init", "-q")
      write(repo, ".ruby-version", "3.4.1\n")
      write(repo, "app/services/post_status_service.rb", "class PostStatusService; end\n")
      write(repo, "app/controllers/oauth/tokens_controller.rb", "class OAuth::TokensController; end\n")
      write(repo, "app/models/unhooked.rb", "class Unhooked; end\n")
      write(repo, "app/controllers/admin/reports_controller.rb", "class Admin::ReportsController; end\n")
      git(repo, "add", "-A")
      git(repo, "commit", "-qm", "base")
      git(repo, "tag", "v4.0.0")

      write(repo, ".ruby-version", "3.4.2\n")
      write(repo, "app/services/post_status_service.rb", "class PostStatusService; def call; end; end\n")
      write(repo, "app/controllers/oauth/tokens_controller.rb", "class OAuth::TokensController; def create; end; end\n")
      write(repo, "app/models/unhooked.rb", "class Unhooked; def x; end; end\n")
      write(repo, "app/controllers/admin/reports_controller.rb", "class Admin::ReportsController; def index; end; end\n")
      write(repo, "db/migrate/20260101000000_add_thing.rb", "class AddThing; end\n")
      write(repo, "app/views/admin/shared/_status.html.haml", "%p changed\n")
      git(repo, "add", "-A")
      git(repo, "commit", "-qm", "Fix signature forgery (GHSA-xxxx)")
      git(repo, "tag", "v4.0.1")
      example.run
    end
  end

  it "lists changed files of hooked host classes, including acronym namespaces" do
    output = intake(@repo)

    expect(output).to include("`app/services/post_status_service.rb` | PostStatusService: prepend")
    expect(output).to include("`app/controllers/oauth/tokens_controller.rb` | OAuth::TokensController: prepend")
    expect(output).not_to include("app/models/unhooked.rb` |")
  end

  it "lists classes hooked through a block variable, such as the admin authentication callbacks" do
    output = intake(@repo)

    expect(output).to include("`app/controllers/admin/reports_controller.rb` | Admin::ReportsController: class_eval")
  end

  it "reports migrations, runtime versions, vendored overrides and security commits" do
    output = intake(@repo)

    expect(output).to include("## Migrations (1)", "`db/migrate/20260101000000_add_thing.rb`")
    expect(output).to include("Ruby: 3.4.1 → 3.4.2")
    expect(output).to include("## Files the gem installer overwrites that changed upstream (1)",
                              "`app/views/admin/shared/_status.html.haml`")
    expect(output).to match(/^- `\h+ Fix signature forgery \(GHSA-xxxx\)`$/)
  end

  it "lists every release of the range with its notes, also the skipped ones" do
    git(@repo, "commit", "-q", "--allow-empty", "-m", "next")
    git(@repo, "tag", "v4.0.2-rc.1")
    git(@repo, "tag", "v4.0.2")

    expect(intake(@repo, "4.0.0", "4.0.2")).to include(<<~MD)
      ## Releases to read (2)

      - [v4.0.1](https://github.com/mastodon/mastodon/releases/tag/v4.0.1)
      - [v4.0.2](https://github.com/mastodon/mastodon/releases/tag/v4.0.2)
    MD
  end

  it "fails on an unknown tag" do
    _out, err, status = Open3.capture3(RbConfig.ruby, script, @repo, "4.0.0", "9.9.9")

    expect(status).not_to be_success
    expect(err).to include("v9.9.9")
  end
end
