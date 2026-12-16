# frozen_string_literal: true

require "fileutils"
require "open3"
require "tmpdir"

# bin/upgrade is started by rbenv's shim, which puts that Ruby's own bin
# directory first on PATH. The host's Ruby must still win.
RSpec.describe "script/upgrade/local_host_check.sh, the host's Ruby" do
  let(:script) { File.read(File.expand_path("../../../script/upgrade/local_host_check.sh", __dir__)) }

  def executable(path, text)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, "#!/bin/sh\n#{text}\n")
    File.chmod(0o755, path)
  end

  def run(command, installed:)
    Dir.mktmpdir do |dir|
      root = File.join(dir, "rbenv")
      installed.each { |version| executable(File.join(root, "versions", version, "bin/ruby"), "printf #{version}") }
      executable(File.join(dir, "bin/rbenv"), "echo #{root}")
      # Like rbenv's shim: the version asked for, or an error.
      executable(File.join(root, "shims/ruby"), %(exec "#{root}/versions/$RBENV_VERSION/bin/ruby"))
      functions = %w[use_rbenv_ruby host_ruby_problem].map { |name| script[/^#{name}\(\) \{.*?^\}/m] }
      host_env = 'host_ruby_version() { echo 4.0.10; }; host_env() { use_rbenv_ruby "$(host_ruby_version)"; }'
      path = [ File.join(root, "versions/3.4.7/bin"), File.join(root, "shims"), File.join(dir, "bin"), "/usr/bin", "/bin" ].join(":")
      out, status = Open3.capture2e({ "PATH" => path, "WORKDIR" => dir }, "/bin/bash", "-c", [ *functions, host_env, command ].join("\n"))
      raise out unless status.success?

      return out
    end
  end

  it "is the version the host asks for, not the one that started bin/upgrade" do
    expect(run("host_env; ruby", installed: %w[3.4.7 4.0.10])).to eq("4.0.10")
    expect(run("host_ruby_problem", installed: %w[3.4.7 4.0.10])).to eq("")
  end

  it "is reported when it isn't installed" do
    expect(run("host_ruby_problem", installed: %w[3.4.7])).to start_with("The host needs Ruby 4.0.10 but none is active.")
  end
end
