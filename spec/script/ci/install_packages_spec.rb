# frozen_string_literal: true

require "fileutils"
require "open3"
require "tmpdir"
require "yaml"

# Runs the setup action's install script with a fake apt-get, so no packages
# are installed.
RSpec.describe "Installing CI packages" do
  root = File.expand_path("../../..", __dir__)
  action = File.join(root, ".github/actions/setup")
  script = File.join(action, "install_packages.sh")
  browser_script = File.join(root, "script/ci/install_browser.sh")

  around do |example|
    Dir.mktmpdir do |dir|
      @dir = dir
      %w[bin archives].each { |name| FileUtils.mkdir_p(File.join(dir, name)) }
      File.write(mirrors, "http://azure.archive.ubuntu.com/ubuntu/\tpriority:1\n")
      executable("sudo", 'exec "$@"')
      # Logs the time limit, then runs the command without one.
      executable("timeout", 'echo "timeout $*" | head -n 1 >> "$FAKE/calls"; shift 3; exec "$@"')
      example.run
    end
  end

  def mirrors = File.join(@dir, "apt-mirrors.txt")
  def calls = File.read(File.join(@dir, "calls"))
  def downloads = calls.lines.grep(/\Aapt-get .*--download-only/)

  def executable(name, body)
    path = File.join(@dir, "bin", name)
    File.write(path, "#!/usr/bin/env bash\n#{body}\n")
    FileUtils.chmod(0o755, path)
  end

  # A download that fails until the given attempt, and writes one package.
  def fake_apt(succeeds_on: 1)
    executable("apt-get", <<~BASH)
      echo "apt-get $*" >> "$FAKE/calls"
      case "$*" in
        *--download-only*)
          cp "$APT_MIRRORS" "$FAKE/mirrors-$(grep -c -- '^apt-get .*--download-only' "$FAKE/calls")"
          [ "$(grep -c -- '^apt-get .*--download-only' "$FAKE/calls")" -ge #{succeeds_on} ] || exit 124
          echo new > "$APT_ARCHIVES/new.deb" ;;
      esac
    BASH
  end

  # `playwright install-deps --dry-run` prints this report and fails when
  # packages are missing.
  def fake_playwright(report)
    File.write(File.join(@dir, "report"), report)
    executable("yarn", <<~BASH)
      echo "yarn $*" >> "$FAKE/calls"
      case "$*" in
        *--dry-run*) cat "$FAKE/report"; ! grep -q Missing "$FAKE/report" ;;
      esac
    BASH
  end

  def run_script(path, *arguments, cache: nil)
    env = { "PATH" => "#{@dir}/bin:#{ENV.fetch('PATH')}", "FAKE" => @dir, "APT_MIRRORS" => mirrors,
            "APT_ARCHIVES" => File.join(@dir, "archives"), "PACKAGE_CACHE" => cache }
    Open3.capture2e(env, "bash", path, *arguments)
  end

  define_method(:install) { |*packages, **options| run_script(script, *packages, **options) }
  define_method(:install_browser) { run_script(browser_script) }

  it "downloads with a time limit, then installs without the network or recommended packages" do
    fake_apt
    output, status = install("libidn-dev", "libvips42")

    expect(status).to be_success, output
    expect(downloads.size).to eq(1)
    expect(calls).to match(/^timeout -k 10 120 /)
    installs = calls.lines.grep(/\Aapt-get .*install/)
    expect(installs).to all(include("--no-install-recommends").and(end_with("libidn-dev libvips42\n")))
    expect(installs.last).to include("--no-download")
    expect(File.read(mirrors)).to start_with("http://azure.")
  end

  it "retries a slow download from another mirror" do
    fake_apt(succeeds_on: 2)
    output, status = install("libvips42")

    expect(status).to be_success, output
    expect(File.read(File.join(@dir, "mirrors-1"))).to start_with("http://azure.")
    expect(File.read(File.join(@dir, "mirrors-2"))).to start_with("https://archive.ubuntu.com/")
  end

  it "fails without installing when no attempt can download the packages" do
    fake_apt(succeeds_on: 99)
    output, status = install("libvips42")

    expect(status).not_to be_success
    expect(output).to include("::error::")
    expect(downloads.size).to eq(3)
    expect(calls).not_to include("--no-download")
  end

  it "reuses cached packages and adds the ones it had to download" do
    fake_apt
    cache = File.join(@dir, "cache")
    FileUtils.mkdir_p(cache)
    File.write(File.join(cache, "old.deb"), "old")
    output, status = install("libvips42", cache: cache)

    expect(status).to be_success, output
    expect(Dir.children(File.join(@dir, "archives"))).to contain_exactly("old.deb", "new.deb")
    expect(Dir.children(cache)).to contain_exactly("old.deb", "new.deb")
  end

  describe "for the browser" do
    before { fake_apt }

    it "installs the packages that Playwright misses, then the browser without its own apt-get" do
      fake_playwright("Missing system dependencies (2):\n  fonts-unifont\n  libpango-1.0-0\n")
      output, status = install_browser

      expect(status).to be_success, output
      expect(downloads).to contain_exactly(end_with("fonts-unifont libpango-1.0-0\n"))
      expect(calls.lines.last).to eq("yarn run playwright install chromium\n")
    end

    it "installs only the browser when no package is missing" do
      fake_playwright("All system dependencies are installed.\n")
      output, status = install_browser

      expect(status).to be_success, output
      expect(calls).not_to include("apt-get")
      expect(calls.lines.last).to eq("yarn run playwright install chromium\n")
    end

    it "fails when it can't read Playwright's report" do
      [ "", "Something new\n", "Missing system dependencies (2):\n  fonts-unifont\n" ].each do |report|
        fake_playwright(report)
        output, status = install_browser

        expect(status).not_to be_success
        expect(output).to include("::error::")
        expect(calls).not_to match(/apt-get|playwright install chromium/)
      end
    end
  end

  it "is the only way that workflows install apt packages, and none asks for libvips-dev" do
    files = Dir[File.join(root, ".github/{workflows,actions}/**/*.yml")]
    offenders = files.select { |file| File.read(file).match?(/apt-get|--with-deps|libvips-dev/) }

    expect(offenders).to be_empty
    expect([ script, browser_script ]).to all(satisfy { |path| File.executable?(path) })
    expect(YAML.load_file(File.join(action, "action.yml")).to_s).to include("install_packages.sh")
  end
end
