# frozen_string_literal: true

require "fileutils"
require "open3"
require "tmpdir"
require_relative "../../../script/upgrade/cli"

RSpec.describe NewsmastUpgrade::ServiceIdentity do
  around do |example|
    Dir.mktmpdir do |work|
      @work = work
      FileUtils.mkdir_p(File.join(work, "services/postgres"))
      example.run
    end
  end

  def identity(postgres: [ "#{@work}/services/postgres\n", true ], redis: [ "dir\n#{@work}/services\n", true ])
    capture = ->(*command) { command.first == "psql" ? postgres : redis }
    described_class.new(@work, capture: capture)
  end

  it "uses the same socket directory as local_host_check.sh" do
    shell = 'printf "%s/nmup-%s" "${TMPDIR:-/tmp}" "$(printf "%s:%s" "$(id -u)" "$1" | shasum -a 256 | cut -c1-12)"'
    out, status = Open3.capture2("bash", "-c", shell, "_", @work)
    expect(status).to be_success
    expect(described_class.socket_dir(@work).sub(%r{/+nmup-}, "/nmup-")).to eq(out.sub(%r{/+nmup-}, "/nmup-"))
  end

  it "accepts services whose data lives in the run's work/services" do
    expect(identity.problem).to be_nil
  end

  it "refuses another PostgreSQL, an unreachable one, or another Redis" do
    expect(identity(postgres: [ "/usr/local/var/postgres\n", true ]).problem)
      .to include("serves /usr/local/var/postgres, not this run's")
    expect(identity(postgres: [ "psql: error: connection refused\n", false ]).problem)
      .to include("cannot reach the run's PostgreSQL", "connection refused")
    expect(identity(redis: [ "dir\n/var/lib/redis\n", true ]).problem).to include("works in \"/var/lib/redis\", not this run's")
  end

  it "keeps the database steps from running when the identity check fails" do
    runner = NewsmastUpgrade::ShellRunner.new(File.expand_path("../../..", __dir__))
    result = runner.call("host-db", { "run_dir" => File.dirname(@work), "target" => "4.7.8", "run_id" => "x" })
    expect(result).to include("status" => "blocked")
    expect(result["detail"]).to end_with("; nothing was written")
  end
end
