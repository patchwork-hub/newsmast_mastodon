# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require "tmpdir"

# script/ci/preflight.rb finds the usual forms of a focused example. Whatever it
# misses must still not shrink the suite in CI.
RSpec.describe "A focused example" do
  def examples_run(ci:)
    Dir.mktmpdir do |dir|
      path = File.join(dir, "focused_spec.rb")
      File.write(path, %(RSpec.describe("x") { it("a", *%i[focus]) { }; it("b") { } }\n))
      env = { "CI" => ci, "SPEC_OPTS" => nil, "COVERAGE_MINIMUM" => nil }
      command = [ RbConfig.ruby, "-S", "rspec", "--options", File::NULL, "-I", File.join(__dir__, "../.."), "-r", "spec_helper", "--format", "json", path ]
      # Run there, so that the coverage of this suite isn't overwritten.
      output, = Open3.capture2(env, *command, chdir: dir, err: File::NULL)
      JSON.parse(output[/^\{.*"summary_line".*\}/]).dig("summary", "example_count")
    end
  end

  it "runs alone on a developer's machine, and with the others in CI" do
    expect(examples_run(ci: nil)).to eq(1)
    expect(examples_run(ci: "true")).to eq(2)
  end
end
