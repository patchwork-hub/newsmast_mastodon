# frozen_string_literal: true

require "fileutils"
require "open3"
require "tmpdir"
require "yaml"
require_relative "../../../lib/newsmast_mastodon/install_manifest"
require_relative "../../../script/ci/performance_report"

# Mastodon uses a build that is there without checking it, so a cached frontend
# must never be reused after a change that Vite would see.
RSpec.describe "The cached frontend build for the tests" do
  root = File.expand_path("../../..", __dir__)
  folder = File.join(root, ".github/actions/test-frontend")
  steps = YAML.safe_load_file(File.join(folder, "action.yml")).dig("runs", "steps")

  around do |example|
    Dir.mktmpdir do |dir|
      @dir = File.realpath(dir)
      node("v24.19.0")
      { "app/javascript/mastodon/main.js" => "1", "config/themes.yml" => "a: a.css", "yarn.lock" => "1", ".browserslistrc" => "defaults",
        "Gemfile" => "1", "Gemfile.lock" => "1", "db/schema.rb" => "1", "spec/a_spec.rb" => "1", ".gitignore" => "/public/packs\nnode_modules/\n" }.each { |path, text| write(path, text) }
      git("init", "-q")
      git("add", "--all")
      git("commit", "-q", "-m", "Mastodon")
      example.run
    end
  end

  def host = File.join(@dir, "host")

  def write(path, text)
    FileUtils.mkdir_p(File.dirname(File.join(host, path)))
    File.write(File.join(host, path), text)
  end

  def node(version)
    FileUtils.mkdir_p(File.join(@dir, "bin"))
    File.write(File.join(@dir, "bin/node"), "#!/bin/sh\necho #{version}\n")
    FileUtils.chmod(0o755, File.join(@dir, "bin/node"))
  end

  def git(*args)
    text, status = Open3.capture2e("git", "-C", host, "-c", "user.name=spec", "-c", "user.email=spec@example.test", "-c", "commit.gpgsign=false", *args)
    raise text unless status.success?

    text
  end

  define_method(:key) do |env = {}|
    text, status = Open3.capture2e({ "PATH" => "#{@dir}/bin:#{ENV.fetch('PATH')}", "RAILS_ENV" => "test" }.merge(env), File.join(folder, "build_key.sh"), host)
    raise text unless status.success?

    expect(text).to match(/\A\h{40}\n\z/)
    text
  end

  it "is found again after what differs between jobs, and leaves the checkout's index alone" do
    before = key
    write(".newsmast_mastodon_installed", "at #{Time.now}")
    %w[Gemfile Gemfile.lock db/schema.rb spec/a_spec.rb].each { |path| write(path, "2") }
    write("public/packs/main.js", "built")
    write("node_modules/a/index.js", "installed")

    expect(key).to eq(before)
    expect(git("diff", "--cached", "--name-only")).to be_empty
  end

  {
    "a changed script" => "app/javascript/mastodon/main.js",
    "a script that the gem adds" => "app/javascript/mastodon/features/compose/components/federated_dropdown.jsx",
    "the themes" => "config/themes.yml",
    "the packages" => "yarn.lock",
    "the supported browsers" => ".browserslistrc",
    "a file that nobody thought of" => "something.new"
  }.each do |name, path|
    it "isn't reused after a change to #{name}" do
      before = key
      write(path, "changed")
      expect(key).not_to eq(before)
    end
  end

  it "isn't reused after a deleted file, or with another Node.js or environment" do
    keys = [ key, key("RAILS_ENV" => "production") ]
    FileUtils.rm(File.join(host, ".browserslistrc"))
    keys << key
    node("v24.20.0")
    keys << key
    expect(keys.uniq.size).to eq(4)
  end

  it "covers every frontend file that the gem installs" do
    before = key
    NewsmastMastodon::InstallManifest.entries([]).each do |entry|
      write(entry.target, "installed")
      expect(before).not_to eq(before = key), entry.target
    end
  end

  it "fails without Node.js instead of naming a build" do
    File.write(File.join(@dir, "bin/node"), "#!/bin/sh\nexit 1\n")
    expect { key }.to raise_error(RuntimeError)
  end

  it "reuses only an exact match, and keeps the build before any test runs" do
    restore, save = %w[restore save].map { |name| steps.find { |step| step["uses"].to_s.start_with?("actions/cache/#{name}@") } }

    expect(restore["with"].keys).to contain_exactly("path", "key")
    expect(save["with"]).to eq(restore["with"])
    expect(steps.index(save)).to eq(steps.index { |step| step["run"] == "bin/rails assets:precompile" } + 1)
  end

  describe "when the build is reused" do
    # Like Mastodon's: the environment task loads the app, and precompiling
    # makes Rails' own assets before it runs Vite's build command.
    before do
      write("Rakefile", <<~RUBY)
        require "pathname"
        Rails = Struct.new(:root).new(Pathname.new(__dir__))
        task(:environment) do
          config = Struct.new(:manifest_path, :manifest_assets_path, :build_command)
          Vite = Struct.new(:config).new(config.new("public/packs/.vite/manifest.json", "public/packs/.vite/manifest-assets.json", "touch vite-ran"))
        end
        namespace(:assets) { task(precompile: :environment) { touch "rails-assets"; sh Vite.config.build_command } }
      RUBY
    end

    def reuse
      step = steps.find { |entry| entry["run"].to_s.include?("reuse_build") }
      Open3.capture2e({ "GITHUB_ACTION_PATH" => action_folder }, "bash", "-ec", step["run"].sub("bin/rake", "rake"), chdir: host)
    end

    define_method(:steps) { steps }
    define_method(:action_folder) { folder }

    it "makes Rails' own assets without running Vite" do
      %w[manifest manifest-assets].each { |name| write("public/packs/.vite/#{name}.json", "{}") }
      output, status = reuse

      expect(status).to be_success, output
      expect([ "rails-assets", "vite-ran" ].map { |name| File.exist?(File.join(host, name)) }).to eq([ true, false ])
    end

    it "fails when the build is incomplete, before Mastodon would quietly make its own" do
      write("public/packs/.vite/manifest.json", "{}")
      output, status = reuse

      expect(status).not_to be_success
      expect(output).to include("::error::The reused frontend build has no public/packs/.vite/manifest-assets.json")
    end

    # With CI set, `bin/rails runner` loads all of the app, and the jobs have no
    # database yet when they get here.
    it "doesn't need a database" do
      expect(steps.filter_map { |entry| entry["run"] }).not_to include(a_string_matching(/rails runner/))
    end
  end

  # script/ci/performance_report.rb knows the steps by these names.
  it "records in every job that uses it whether the build was reused" do
    jobs = YAML.safe_load_file(File.join(root, ".github/workflows/upgrade-verification.yml"), aliases: true)["jobs"]
    users = jobs.values.map { |job| job["steps"] }.select { |list| list.any? { |step| step["uses"].to_s.end_with?("/test-frontend") } }

    expect(users.size).to eq(2)
    users.each do |list|
      index = list.index { |step| step["uses"].to_s.end_with?("/test-frontend") }
      expect(list[index]).to include("name" => PerformanceReport::BUILD_STEP, "id" => "frontend")
      expect(list[index + 1]).to include("name" => PerformanceReport::REUSED_STEP, "if" => "${{ steps.frontend.outputs.reused == 'true' }}")
    end
  end

  it "is not used by the jobs that check the production frontend" do
    jobs = %w[upgrade-verification staging-smoke].to_h { |name| [ name, YAML.safe_load_file(File.join(root, ".github/workflows/#{name}.yml"), aliases: true)["jobs"] ] }
    users = jobs.values.flat_map(&:to_a).select { |_name, job| job["steps"].any? { |step| step["uses"].to_s.end_with?("/test-frontend") } }

    expect(users.map(&:first)).to contain_exactly("regressions", "host-core-part")
  end
end
