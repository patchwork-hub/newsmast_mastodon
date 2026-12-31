# frozen_string_literal: true

require "yaml"

RSpec.describe "Focused upgrade regressions" do
  let(:workflow) { YAML.safe_load_file(File.expand_path("../../../.github/workflows/upgrade-verification.yml", __dir__)) }
  let(:job) { workflow.fetch("jobs").fetch("regressions") }

  it "runs the upstream proof examples on a runner with ML-DSA support" do
    expect(job.fetch("env")).to include("NEWSMAST_TEST_ML_DSA" => "true")
    expect(job.fetch("runs-on")).to eq("ubuntu-26.04")
  end
end
