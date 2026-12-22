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

  define_method(:install) do |*packages, cache: nil|
    env = { "PATH" => "#{@dir}/bin:#{ENV.fetch('PATH')}", "FAKE" => @dir, "APT_MIRRORS" => mirrors,
            "APT_ARCHIVES" => File.join(@dir, "archives"), "PACKAGE_CACHE" => cache }
    Open3.capture2e(env, "bash", script, *packages)
  end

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

  it "is the only way that workflows install apt packages, and none asks for libvips-dev" do
    files = Dir[File.join(root, ".github/{workflows,actions}/**/*.yml")]
    offenders = files.select { |file| File.read(file).match?(/apt-get|libvips-dev/) }

    expect(offenders).to be_empty
    expect(File.executable?(script)).to be(true)
    expect(YAML.load_file(File.join(action, "action.yml")).to_s).to include("install_packages.sh")
  end
end
