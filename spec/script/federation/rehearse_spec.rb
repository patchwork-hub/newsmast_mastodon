# frozen_string_literal: true

require "fileutils"
require "open3"
require "tmpdir"

# The order of the rehearsal, with stand-ins for the servers and the checks.
RSpec.describe "script/federation/rehearse.sh" do
  around { |example| Dir.mktmpdir { |dir| @dir = dir and example.run } }

  # checks: what each run of the checks finds, as [exit status, statuses].
  def rehearse(checks:, servers: "exit 0")
    FileUtils.cp(File.expand_path("../../../script/federation/rehearse.sh", __dir__), @dir)
    File.write(File.join(@dir, "servers.sh"), <<~SH)
      echo "servers $1" >> "#{@dir}/calls"
      if [ "$1" = start ]; then mkdir -p "#{@dir}/work/logs"; touch "#{@dir}/work/logs/web-home.log"; #{servers}; fi
    SH
    File.write(File.join(@dir, "run_federation_checks.rb"), <<~RUBY)
      require "fileutils"
      require "json"
      runs = #{checks.inspect}
      calls = "#{@dir}/calls"
      code, statuses = runs.fetch(File.readlines(calls).grep(/checks/).size)
      File.write(calls, "checks \#{(ARGV.each_cons(2).to_h)['--wait']}\\n", mode: "a")
      out = ARGV[ARGV.index("--out") + 1]
      FileUtils.mkdir_p(out)
      File.write(File.join(out, "federation.json"), JSON.generate("checks" => statuses.map { |status| { "status" => status } }))
      puts "checks ran"
      exit code
    RUBY
    FileUtils.chmod("+x", File.join(@dir, "servers.sh"))
    output, status = Open3.capture2e("bash", File.join(@dir, "rehearse.sh"), "--host", "host", "--dir", "#{@dir}/work", "--out", "#{@dir}/out", "--logs", "#{@dir}/logs")
    [ output, status.exitstatus, File.readlines(File.join(@dir, "calls"), chomp: true).map(&:strip) ]
  end

  let(:good) { [ 0, %w[passed passed] ] }
  let(:cut) { [ 1, %w[failed failed] ] }

  it "checks, then proves that every check fails without a connection, and keeps the servers' logs" do
    output, status, calls = rehearse(checks: [ good, cut ])
    expect(status).to eq(0), output
    expect(calls).to eq([ "servers start", "checks", "servers cut", "checks 15", "servers stop" ])
    expect(Dir.children(File.join(@dir, "logs"))).to include("federation", "cut.log")
    expect(File).to exist(File.join(@dir, "out/federation.json"))
  end

  it "fails when a check fails, and stops the servers" do
    output, status, calls = rehearse(checks: [ [ 1, %w[passed failed] ] ])
    expect(output).to include("checks ran")
    expect(status).to eq(1)
    expect(calls).to eq([ "servers start", "checks", "servers stop" ])
  end

  {
    "one check passes without a connection" => [ 1, %w[failed passed] ],
    "the checks pass without a connection" => [ 0, %w[failed failed] ],
    "the checks can't run without a connection" => [ 2, %w[failed failed] ],
    "nothing was checked without a connection" => [ 1, [] ]
  }.each do |what, second|
    it "fails when #{what}" do
      output, status, calls = rehearse(checks: [ good, second ])
      expect(output).to include("::error::A check passed although nothing reached the other server")
      expect(status).to eq(1)
      expect(calls.last).to eq("servers stop")
    end
  end

  it "fails when the servers don't start, without checking anything" do
    _output, status, calls = rehearse(checks: [], servers: "exit 3")
    expect(status).to eq(3)
    expect(calls).to eq([ "servers start", "servers stop" ])
  end
end
