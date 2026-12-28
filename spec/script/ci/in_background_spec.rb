# frozen_string_literal: true

require "open3"
require "tmpdir"

# Runs one group of checks next to another in the same job. What matters is
# that nothing it runs can fail, or go missing, without failing the job.
RSpec.describe "script/ci/in_background.sh" do
  let(:script) { File.expand_path("../../../script/ci/in_background.sh", __dir__) }

  around { |example| Dir.mktmpdir { |dir| @dir = dir and example.run } }

  def run(*arguments)
    output, status = Open3.capture2e("bash", script, *arguments)
    [ output, status.exitstatus ]
  end

  def start(code) = run("start", File.join(@dir, "job"), "bash", "-c", code)
  def finish(limit = "20") = run("wait", File.join(@dir, "job"), limit)

  it "returns at once, and later shows the output and passes" do
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    expect(start("sleep 2; echo first; echo second >&2")).to eq([ "", 0 ])
    expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 1.5
    expect(finish).to eq([ "first\nsecond\n", 0 ])
  end

  it "fails with the exit status of the command" do
    start("echo broken; exit 7")
    expect(finish).to eq([ "broken\n", 7 ])
  end

  it "fails when the command was killed before it could say how it ended" do
    start("echo begun; kill -9 $PPID; sleep 1")
    output, status = finish
    expect(output).to include("begun", "::error::", "ended without an exit status")
    expect(status).to eq(1)
  end

  it "fails when the command takes too long" do
    start("echo slow; sleep 5")
    output, status = finish("1")
    expect(output).to include("slow", "::error::", "still running after 1 seconds")
    expect(status).to eq(1)
  end

  it "fails when nothing was started, and doesn't start the same thing twice" do
    expect(finish).to match([ /was never started/, 1 ])
    start("true")
    expect(start("true")).to match([ /was started before/, 2 ])
    # Also, the first one must not still write to the directory when it is removed.
    expect(finish).to eq([ "", 0 ])
    expect(run("start", File.join(@dir, "other"))).to match([ /Usage|in_background/, 2 ])
  end
end
