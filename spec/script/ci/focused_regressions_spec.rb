# frozen_string_literal: true

require "yaml"

RSpec.describe "Focused upgrade regressions" do
  let(:workflow) { YAML.safe_load_file(File.expand_path("../../../.github/workflows/upgrade-verification.yml", __dir__)) }
  let(:job) { workflow.fetch("jobs").fetch("regressions") }

  it "runs the upstream proof examples on a runner with ML-DSA support" do
    expect(job.fetch("env")).to include("NEWSMAST_TEST_ML_DSA" => "true")
    expect(job.fetch("runs-on")).to eq("ubuntu-26.04")
  end

  it "loads the conditional OmniAuth callback examples on the candidate" do
    step = job.fetch("steps").find { |s| s["run"]&.include?('run_focused_specs.sh "$EVIDENCE/candidate"') }
    expect(step.fetch("env")).to include("SAML_ENABLED" => "true")
  end
end
