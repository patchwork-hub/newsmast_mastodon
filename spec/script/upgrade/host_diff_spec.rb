# frozen_string_literal: true

require "fileutils"
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "../../../lib/newsmast_mastodon/install_manifest"
require_relative "../../../lib/newsmast_mastodon/install_instructions"

RSpec.describe "bin/check-host-diff" do
  let(:script) { File.expand_path("../../../bin/check-host-diff", __dir__) }
  let(:manifest) { NewsmastMastodon::InstallManifest }
  let(:repository) { NewsmastMastodon::InstallInstructions::REPOSITORY }
  let(:upstream_gemfile) { %(source "https://rubygems.org"\n\ngem "rails", "~> 8.0"\ngem "pg"\n) }
  let(:upstream_lockfile) { "GEM\n  remote: https://rubygems.org/\n  specs:\n    rails (8.0.0)\n\nDEPENDENCIES\n  rails (~> 8.0)\n" }
  let(:annotation) { "# == Schema Information\n#\n# Table name: accounts\n#\n#  id :bigint not null\n#\n\n" }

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

  def gem_files
    manifest::COPIES.flat_map do |group|
      group[:files].map { |file| [ File.join(group[:source_root], file), "// newsmast #{file}\n" ] }
    end.to_h.merge("#{manifest::CHEWY_SOURCE}/statuses_index.rb" => "class NewsmastMastodon::StatusesIndex < Chewy::Index\nend\n")
  end

  # A Mastodon release with a few of the files the gem replaces.
  def upstream_host(dir)
    git(dir, "init", "-q")
    write(dir, "Gemfile", upstream_gemfile)
    write(dir, "Gemfile.lock", upstream_lockfile)
    write(dir, "db/schema.rb", "ActiveRecord::Schema[8.0].define(version: 1) do\nend\n")
    write(dir, "app/models/account.rb", "#{annotation}class Account < ApplicationRecord\nend\n")
    write(dir, "app/javascript/mastodon/actions/compose.js", "// upstream compose\n")
    write(dir, "app/javascript/mastodon/locales/en.json", %({"a": "A"}\n))
    write(dir, "app/chewy/statuses_index.rb", "class StatusesIndex < Chewy::Index # upstream\nend\n")
    write(dir, "bin/tootctl", "#!/bin/sh\n")
    FileUtils.chmod(0o755, File.join(dir, "bin/tootctl"))
    git(dir, "add", "-A")
    git(dir, "commit", "-qm", "Mastodon 4.7.7")
    git(dir, "tag", "v4.7.7")
  end

  # What pinning the gem, bundle install, newsmast_mastodon:install and
  # db:migrate produce.
  def generate(dir, pin:, revision: @gem_tag_object)
    gem_files.each do |source, content|
      entry = manifest.entries([ "statuses_index.rb" ]).find { |e| e.source == source }
      write(dir, entry.target, manifest.installed_content(entry, content))
    end
    write(dir, manifest::MARKER, manifest.marker_content(Time.now.utc.to_s))
    write(dir, "Gemfile", "#{upstream_gemfile}#{pin}\n")
    source = "GIT\n  remote: #{repository}\n  revision: #{revision}\n  tag: v4.7.7.1\n  specs:\n    newsmast_mastodon (4.7.7.1)\n\n"
    source = "PATH\n  remote: /gem\n  specs:\n    newsmast_mastodon (4.7.7.1)\n\n" if pin.include?("path:")
    write(dir, "Gemfile.lock", source + upstream_lockfile)
    write(dir, "db/schema.rb", "ActiveRecord::Schema[8.0].define(version: 2) do\n  create_table :communities\nend\n")
    write(dir, "app/models/account.rb", "#{annotation.sub('#  id :bigint not null', "#  id :bigint not null\n#  note :text")}class Account < ApplicationRecord\nend\n")
  end

  def release_pin = NewsmastMastodon::InstallInstructions.gemfile_pin("4.7.7.1")

  def check(*args)
    out, err, status = Open3.capture3(RbConfig.ruby, script, @host, "--upstream", "v4.7.7", "--gem-root", @gem, *args)
    [ status.exitstatus, out + err ]
  end

  def release_check = check("--release", "v4.7.7.1", "--reference", @reference)

  around do |example|
    Dir.mktmpdir do |root|
      @gem = File.join(root, "gem")
      @host = File.join(root, "host")
      @reference = File.join(root, "reference")
      [ @gem, @host ].each { |dir| FileUtils.mkdir_p(dir) }

      git(@gem, "init", "-q")
      gem_files.each { |path, content| write(@gem, path, content) }
      git(@gem, "add", "-A")
      git(@gem, "commit", "-qm", "release")
      git(@gem, "tag", "-a", "v4.7.7.1", "-m", "Release v4.7.7.1")
      # Release tags are annotated, so the tag has an object ID of its own.
      # Bundler doesn't peel it, and locks that ID rather than the commit's.
      @gem_tag_object = git(@gem, "rev-parse", "--verify", "v4.7.7.1").strip
      @gem_revision = git(@gem, "rev-parse", "v4.7.7.1^{commit}").strip

      upstream_host(@host)
      git(root, "clone", "-q", @host, @reference)
      git(@reference, "fetch", "-q", "--tags")
      [ @host, @reference ].each { |dir| generate(dir, pin: release_pin) }
      example.run
    end
  end

  it "accepts a pristine generated tree in release mode, locked to the annotated tag's object ID" do
    expect(@gem_tag_object).not_to eq(@gem_revision)
    status, output = release_check
    expect(status).to eq(0), output
    expect(output).to include("release mode against v4.7.7.1 (#{@gem_revision})", "OK: the host differs")
  end

  it "accepts a lockfile on the commit the release tag points to" do
    [ @host, @reference ].each { |dir| generate(dir, pin: release_pin, revision: @gem_revision) }
    status, output = release_check
    expect(status).to eq(0), output
  end

  it "accepts a development tree with a local path, with notices" do
    generate(@host, pin: %(gem "newsmast_mastodon", path: "/gem"))
    status, output = check
    expect(status).to eq(0), output
    expect(output).to include("uses path for newsmast_mastodon: development only", "were not compared with a second clean generation")
  end

  it "rejects an extra file, staged, unstaged or committed" do
    write(@host, "config/initializers/patchwork.rb", "# hand-written\n")
    expect(release_check.last).to include("config/initializers/patchwork.rb: is not a generated artifact")

    git(@host, "add", "config/initializers/patchwork.rb")
    expect(release_check.last).to include("config/initializers/patchwork.rb: is not a generated artifact")

    git(@host, "commit", "-qm", "customise")
    status, output = release_check
    expect(status).to eq(1)
    expect(output).to include("config/initializers/patchwork.rb: is not a generated artifact")
  end

  it "rejects a hand edit in a copied file" do
    File.write(File.join(@host, "app/javascript/mastodon/actions/compose.js"), "// edited by hand\n")
    status, output = release_check
    expect(status).to eq(1)
    expect(output).to include("app/javascript/mastodon/actions/compose.js: differs from what newsmast_mastodon:install writes")
  end

  it "rejects a stale override, and a copy that was never installed" do
    git(@host, "checkout", "-q", "v4.7.7", "--", "app/chewy/statuses_index.rb")
    output = release_check.last
    expect(output).to include("app/chewy/statuses_index.rb: is not what newsmast_mastodon:install writes")

    File.write(File.join(@host, "app/chewy/statuses_index.rb"), "class StatusesIndex < Chewy::Index # old gem\nend\n")
    expect(release_check.last).to include("app/chewy/statuses_index.rb: differs from what newsmast_mastodon:install writes")
  end

  it "rejects altered model code but accepts a changed annotation" do
    File.write(File.join(@host, "app/models/account.rb"), "#{annotation}class Account < ApplicationRecord\n  def x; end\nend\n")
    expect(release_check.last).to include("app/models/account.rb: changes model code; only the schema annotation may change")
    expect(check.first).to eq(1)
  end

  it "rejects a lockfile on the wrong revision" do
    generate(@host, pin: release_pin, revision: "f" * 40)
    status, output = release_check
    expect(status).to eq(1)
    expect(output).to include("newsmast_mastodon revision \"#{'f' * 40}\" is not v4.7.7.1's tag object #{@gem_tag_object} or commit #{@gem_revision}")
  end

  it "rejects a lockfile on another tag of the same commit" do
    git(@gem, "tag", "-a", "v4.7.7.2", "-m", "Release v4.7.7.2", "v4.7.7.1^{commit}")
    other = git(@gem, "rev-parse", "--verify", "v4.7.7.2").strip
    generate(@host, pin: release_pin, revision: other)
    status, output = release_check
    expect(status).to eq(1)
    expect(output).to include("newsmast_mastodon revision \"#{other}\" is not v4.7.7.1's tag object")
  end

  it "rejects path and branch pins in release mode" do
    generate(@host, pin: %(gem "newsmast_mastodon", path: "/gem"))
    output = release_check.last
    expect(output).to include("Gemfile: release pins must be exactly #{release_pin}", "Gemfile.lock: resolves newsmast_mastodon from a local path")

    generate(@host, pin: %(gem "newsmast_mastodon", git: "#{repository}", branch: "mastodon-4.7.7"))
    expect(release_check.last).to include("Gemfile: release pins must be exactly")
  end

  it "rejects a pin that may never run, and other dependencies on the pin's line" do
    generate(@host, pin: %(false && gem("newsmast_mastodon", path: "/gem")))
    expect(check.last).to include("Gemfile: the newsmast_mastodon entry must be a top-level statement of its own")

    generate(@host, pin: %(gem "newsmast_mastodon", path: "/gem" if ENV["X"]))
    expect(check.last).to include("Gemfile: the newsmast_mastodon entry must be a top-level statement of its own")

    generate(@host, pin: %(gem "newsmast_mastodon", path: "/gem"; gem "unexpected"))
    status, output = check
    expect(status).to eq(1)
    expect(output).to include("Gemfile: changes more than the newsmast_mastodon entry")
  end

  it "validates the lockfile in release mode even when it equals upstream's" do
    [ @host, @reference ].each { |dir| File.write(File.join(dir, "Gemfile.lock"), upstream_lockfile) }
    status, output = release_check
    expect(status).to eq(1)
    expect(output).to include("Gemfile.lock: has no GIT source for newsmast_mastodon")
  end

  it "refuses the candidate as its own reference" do
    status, output = check("--release", "v4.7.7.1", "--reference", @host)
    expect(status).to eq(2)
    expect(output).to include("--reference must be a separate clean generation")
  end

  it "rejects other Gemfile changes and a pin inside a group" do
    File.write(File.join(@host, "Gemfile"), "#{upstream_gemfile}gem \"sidekiq-extra\"\n#{release_pin}\n")
    expect(release_check.last).to include("Gemfile: changes more than the newsmast_mastodon entry")

    File.write(File.join(@host, "Gemfile"), "#{upstream_gemfile}group :production do\n  #{release_pin}\nend\n")
    expect(release_check.last).to include("Gemfile: the newsmast_mastodon entry must be a top-level statement of its own")
  end

  it "rejects deletions, mode changes and symlinks" do
    File.delete(File.join(@host, "app/javascript/mastodon/locales/en.json"))
    FileUtils.chmod(0o644, File.join(@host, "bin/tootctl"))
    File.symlink("Gemfile", File.join(@host, "Gemfile.link"))
    output = release_check.last
    expect(output).to include("app/javascript/mastodon/locales/en.json: deletes an upstream file",
                              "bin/tootctl: mode is 100644, expected 100755",
                              "Gemfile.link: symlinks may not be added, removed or changed")
  end

  it "rejects a missing install marker or a hand-written one" do
    File.delete(File.join(@host, manifest::MARKER))
    expect(release_check.last).to include("#{manifest::MARKER}: is missing")

    File.write(File.join(@host, manifest::MARKER), "installed\n")
    expect(release_check.last).to include("#{manifest::MARKER}: is not the marker newsmast_mastodon:install writes")
  end

  it "requires generated files to match the clean reference generation" do
    File.write(File.join(@host, "db/schema.rb"), "ActiveRecord::Schema[8.0].define(version: 3) do\nend\n")
    write(@reference, "app/javascript/mastodon/locales/en.json", %({"a": "A", "b": "B"}\n))
    status, output = release_check
    expect(status).to eq(1)
    expect(output).to include("db/schema.rb: differs from the clean reference generation",
                              "app/javascript/mastodon/locales/en.json: the clean reference generation changes it, but the candidate doesn't")
  end

  it "leaves the candidate unchanged" do
    write(@host, "extra.txt", "x\n")
    git(@host, "add", "Gemfile")
    git(@host, "status") # let Git settle the index before measuring it
    index = File.join(@host, ".git/index")
    snapshot = -> { [ File.binread(index), File.mtime(index), git(@host, "--no-optional-locks", "status", "--porcelain=v2") ] }
    before = snapshot.call
    release_check
    expect(snapshot.call).to eq(before)
  end

  it "rejects invalid invocations" do
    expect(Open3.capture3(RbConfig.ruby, script, @host).last.exitstatus).to eq(2)
    expect(check("--release", "v4.7.7.1").first).to eq(2)
    expect(check("--release", "v4.7.8.0", "--reference", @reference).first).to eq(2)
    expect(check("--release", "v4.7.7.9", "--reference", @reference).last).to include("v4.7.7.9 is not a tag")
    out, err, status = Open3.capture3(RbConfig.ruby, script, @host, "--upstream", "v9.9.9", "--gem-root", @gem)
    expect(status.exitstatus).to eq(2)
    expect(out + err).to include("v9.9.9 does not resolve to a commit")
  end
end
