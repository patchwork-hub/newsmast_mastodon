# frozen_string_literal: true

require "date"
require_relative "../../../script/ci/feature_coverage"

RSpec.describe FeatureCoverage do
  let(:today) { Date.new(2026, 12, 23) }
  let(:run) { { "id" => "7", "attempt" => "2", "url" => "https://example.test/runs/7", "commit" => "c0ffee" } }
  let(:files) do
    {
      "config/feature_suites.yml" => <<~YAML,
        suites:
          host_request:
            format: rspec
            files: spec/requests/*_spec.rb
            environments: [{ name: host, artifact: a, report: r, job: host }]
          host_browser:
            format: rspec
            files: spec/browser/*_spec.rb
            environments: [{ name: chromium, artifact: b, report: r, job: browser }]
          staging_rehearsal:
            format: smoke
            environments: [{ name: rehearsal, artifact: s, report: r, job: smoke }]
      YAML
      "config/features/drafts.yml" => <<~YAML,
        id: drafts
        owner: team
        criticality: critical
        covers:
          routes: { drafted_statuses: [index] }
          services: [draft_status_service]
        scenarios:
          - id: DRAFT-001
            expected: Publishing works.
            required_suites: [host_request, staging_rehearsal]
            cases:
              - { id: DRAFT-001.1, suite: host_request, file: spec/requests/d_spec.rb, name: Drafts publishes, flags: { DRAFTS_ENABLED: "true" } }
              - { id: DRAFT-001.2, suite: staging_rehearsal, name: draft }
          - id: DRAFT-002
            expected: Drafts can be used in the web app.
            required_suites: [host_request, host_browser]
            cases:
              - { id: DRAFT-002.1, suite: host_request, file: spec/requests/d_spec.rb, name: Drafts lists }
            gaps:
              - { suite: host_browser, reason: No page yet., expires: 2027-03-31 }
      YAML
      "config/override_tests.yml" => <<~'YAML'
        classes:
          - class: Status
            module: Gem::A
            scenarios: [DRAFT-001]
            tests:
              spec/requests/d_spec.rb: [publishes, "lists #{count} drafts"]
          - class: Tag
            module: Gem::B
            tests:
              spec/browser/b_spec.rb: all
      YAML
    }
  end
  let(:registry) { FeatureRegistry.new(files) }

  def observed(file, name, status = "passed", seconds = 0.5) = FeatureEvidence::Observation.new(file, name, status, seconds)

  def environment(suite, name, observations, problems: [])
    FeatureEvidence::Environment.new(suite: suite, name: name, observations: observations, problems: problems, services: [ "postgresql" ],
                                     revision: { "gem_commit" => "abc", "mastodon_commit" => "def", "features" => { "search_server" => true } },
                                     job: { "name" => "host", "url" => "https://example.test/jobs/1", "attempt" => "1" })
  end

  let(:requests) do
    [ observed("spec/requests/d_spec.rb", "Drafts publishes"), observed("spec/requests/d_spec.rb", "Drafts lists"), observed("spec/requests/d_spec.rb", "Drafts lists 3 drafts") ]
  end
  let(:evidence) do
    { %w[host_request host] => environment("host_request", "host", requests),
      %w[host_browser chromium] => environment("host_browser", "chromium", [ observed("spec/browser/b_spec.rb", "Browser a"), observed("spec/browser/b_spec.rb", "Browser b") ]),
      %w[staging_rehearsal rehearsal] => environment("staging_rehearsal", "rehearsal", [ observed(nil, "draft") ]) }
  end

  def results = described_class.results(registry, evidence, run)
  def status_of(id) = results.find { |row| row["case"] == id }["status"]
  def scenario(id) = described_class.scenarios(registry, results, today: today).find { |entry| entry["scenario"] == id }

  it "gives each expected case its result and where it comes from" do
    expect(results.map { |row| row.values_at("case", "status") }).to eq([ %w[DRAFT-001.1 passed], %w[DRAFT-001.2 passed], %w[DRAFT-002.1 passed] ])
    expect(results.first).to eq(
      "feature" => "drafts", "scenario" => "DRAFT-001", "case" => "DRAFT-001.1", "suite" => "host_request", "environment" => "host",
      "file" => "spec/requests/d_spec.rb", "name" => "Drafts publishes", "status" => "passed", "seconds" => 0.5,
      "flags" => { "DRAFTS_ENABLED" => "true" }, "services" => [ "postgresql" ], "gem_commit" => "abc", "mastodon_commit" => "def", "observed_features" => { "search_server" => true },
      "run_id" => "7", "attempt" => "1", "job" => "host", "job_url" => "https://example.test/jobs/1"
    )
  end

  it "needs the test to have run: its name and file must match exactly, once" do
    requests[0] = observed("spec/requests/other_spec.rb", "Drafts publishes")
    expect(status_of("DRAFT-001.1")).to eq("missing")
    requests[0] = observed("spec/requests/d_spec.rb", "Drafts publishes twice")
    expect(status_of("DRAFT-001.1")).to eq("missing")
    requests.push(requests[1])
    expect(status_of("DRAFT-002.1")).to eq("ambiguous")
  end

  it "says that nothing ran when there is no report" do
    evidence[%w[host_request host]].observations = nil
    expect(status_of("DRAFT-001.1")).to eq("not_run")
  end

  it "doesn't count a pass that wasn't accepted, but keeps a failure" do
    evidence[%w[host_request host]].problems << "a was not accepted as evidence"
    requests[1].status = "failed"
    expect(status_of("DRAFT-001.1")).to eq("unaccepted")
    expect(status_of("DRAFT-002.1")).to eq("failed")
    expect(scenario("DRAFT-001")["status"]).to eq("incomplete")
    override = described_class.overrides(registry, evidence).first
    expect(override["status"]).to eq("unaccepted")
  end

  it "never takes a scenario that nothing ran for as passed" do
    files["config/features/drafts.yml"] = files["config/features/drafts.yml"].sub("name: draft }", "name: draft, environments: [] }").sub('name: Drafts publishes, flags: { DRAFTS_ENABLED: "true" } }', "name: Drafts publishes, environments: [] }")
    expect(scenario("DRAFT-001")).to include("status" => "incomplete", "cases" => 0)
  end

  it "keeps an unknown status, which never counts as passed" do
    requests[0].status = "odd"
    expect(status_of("DRAFT-001.1")).to eq("odd")
    expect(scenario("DRAFT-001")["status"]).to eq("incomplete")
  end

  it "sums up a scenario" do
    expect(scenario("DRAFT-001")).to include("status" => "passed", "cases" => 2, "passed" => 2)
    expect(scenario("DRAFT-002")).to include("status" => "gap", "gaps" => [ "host_browser" ])

    requests[1].status = "skipped"
    expect(scenario("DRAFT-002")).to include("status" => "incomplete", "passed" => 0)
    requests[1].status = "failed"
    expect(scenario("DRAFT-002")["status"]).to eq("failed")
  end

  describe "overrides" do
    def overrides = described_class.overrides(registry, evidence).to_h { |entry| [ entry["override"], entry ] }

    it "resolves each named test to examples that ran, also a name with a variable part" do
      expect(overrides.fetch("Status < Gem::A")).to include("status" => "passed", "scenarios" => [ "DRAFT-001" ])
      expect(overrides.fetch("Status < Gem::A")["tests"].map { |test| test.values_at("name", "status", "examples") }).to eq([ [ "publishes", "passed", 1 ], [ "lists \#{count} drafts", "passed", 1 ] ])
      expect(overrides.fetch("Tag < Gem::B")["tests"].first).to include("status" => "passed", "examples" => 2, "suite" => "host_browser")
    end

    it "counts neither a skipped, a failed nor an absent example" do
      evidence[%w[host_browser chromium]].observations.last.status = "skipped"
      expect(overrides.fetch("Tag < Gem::B")["status"]).to eq("skipped")
      requests[0].status = "failed"
      requests.pop
      expect(overrides.fetch("Status < Gem::A")).to include("status" => "failed")
      expect(overrides.fetch("Status < Gem::A")["tests"].last).to include("status" => "missing", "examples" => 0)
    end

    it "doesn't take the end of another word for the name" do
      requests[0].name = "Drafts unpublishes"
      expect(overrides.fetch("Status < Gem::A")["tests"].first["status"]).to eq("missing")
    end

    it "has no result without a report" do
      evidence[%w[host_browser chromium]].observations = nil
      expect(overrides.fetch("Tag < Gem::B")["status"]).to eq("not_run")
    end
  end

  describe "inventory" do
    let(:inventory) do
      { "routes" => [ { "name" => "drafted_statuses#index" }, { "name" => "drafted_statuses#publish" } ], "services" => [ { "name" => "draft_status_service" } ],
        "overrides" => [ { "name" => "Status < Gem::A" }, { "name" => "Tag < Gem::B" }, { "name" => "User < Gem::C" } ], "workers" => nil }
    end

    it "names what no feature covers, and what a feature covers that is gone" do
      result = described_class.inventory(registry, inventory)
      expect(result["routes"]).to eq("total" => 2, "unclassified" => [ "drafted_statuses#publish" ], "unknown" => [])
      expect(result["overrides"]).to eq("total" => 3, "unclassified" => [ "Tag < Gem::B", "User < Gem::C" ], "unknown" => [], "not_applied" => nil)
      expect(result["services"]).to eq("total" => 1, "unclassified" => [], "unknown" => [])

      inventory["services"] = [ { "name" => "other" } ]
      expect(described_class.inventory(registry, inventory)["services"]).to include("unclassified" => [ "other" ], "unknown" => [ "draft_status_service" ])
    end

    it "names the overrides that aren't in effect, unless they depend on a setting" do
      inventory["declared"] = [ { "name" => "Status < Gem::A", "state" => "applied" }, { "name" => "Tag < Gem::B", "state" => "not_applied" }, { "name" => "Old < Gem::B", "state" => "no_class" } ]
      expect(described_class.inventory(registry, inventory)["overrides"]).to include("not_applied" => [ "Old < Gem::B", "Tag < Gem::B" ])

      files["config/override_tests.yml"] = files["config/override_tests.yml"].sub("module: Gem::B", "module: Gem::B\n    applies_when: it is turned on")
      expect(described_class.inventory(FeatureRegistry.new(files), inventory)["overrides"]).to include("not_applied" => [ "Old < Gem::B" ])
    end

    it "takes an override that the running Mastodon didn't list as not in effect" do
      inventory["declared"] = []
      expect(described_class.inventory(registry, inventory)["overrides"]).to include("not_applied" => [ "Status < Gem::A", "Tag < Gem::B" ])
    end

    it "takes a module of the list as classified, whether or not the host has it" do
      inventory["modules"] = [ { "name" => "Status < Gem::A" }, { "name" => "Mailer < Gem::D" } ]
      expect(described_class.inventory(registry, inventory)["modules"]).to eq("total" => 2, "unclassified" => [ "Mailer < Gem::D" ], "unknown" => [])
      inventory["modules"].shift
      expect(described_class.inventory(registry, inventory)["modules"]["unknown"]).to be_empty
    end

    it "doesn't claim a kind that wasn't looked at" do
      expect(described_class.inventory(registry, inventory)["workers"]).to be_nil
    end
  end

  describe "skipped examples" do
    let(:browser) { evidence[%w[host_browser chromium]].observations }

    def skipped(excused = []) = described_class.skipped_everywhere(registry, evidence, excused)

    it "accepts one that passed in another suite" do
      browser.push(observed("spec/requests/d_spec.rb", "Drafts waits", "skipped"))
      expect(skipped).to eq([ [ "spec/requests/d_spec.rb", "Drafts waits" ] ])
      requests.push(observed("spec/requests/d_spec.rb", "Drafts waits"))
      expect(skipped).to be_empty
    end

    it "doesn't take a pass of the same name in the same report, or a failure" do
      browser.push(observed("spec/a_spec.rb", "A", "skipped"), observed("spec/a_spec.rb", "A"))
      requests.push(observed("spec/a_spec.rb", "A", "failed"))
      expect(skipped).to eq([ [ "spec/a_spec.rb", "A" ] ])
      expect(skipped([ [ "spec/a_spec.rb", "A" ] ])).to be_empty
    end

    it "says nothing while a report is missing: that is a finding already" do
      browser.push(observed("spec/a_spec.rb", "A", "skipped"))
      evidence[%w[host_request host]].problems << "no report"
      expect(skipped).to be_empty
    end
  end

  it "only mentions a change that isn't in effect while its own entry says so" do
    files["config/override_tests.yml"] = files["config/override_tests.yml"].sub("module: Gem::B", "module: Gem::B\n    not_in_effect: { reason: Later., expires: 2027-03-31 }")
    inventory = { "overrides" => { "unclassified" => [], "unknown" => [], "not_applied" => [ "Tag < Gem::B", "Status < Gem::A" ] } }
    expect(described_class.tracked(registry, inventory, today: today)).to eq([ "Tag < Gem::B" ])
    expect(described_class.tracked(registry, inventory, today: Date.new(2027, 4, 1))).to be_empty
    messages = described_class.findings(registry, evidence, results: results, overrides: [], inventory: inventory, changes: [], today: today)
    expect(messages).to contain_exactly(/Status < Gem::A is declared, but not in effect/)
  end

  # DRAFT-002 has a gap, but for another reason.
  it "doesn't take a gap of its scenario as the reason why a change isn't in effect" do
    files["config/override_tests.yml"] = files["config/override_tests.yml"].sub("module: Gem::B", "module: Gem::B\n    scenarios: [DRAFT-002]")
    expect(described_class.tracked(registry, { "overrides" => { "not_applied" => [ "Tag < Gem::B" ] } }, today: today)).to be_empty
  end

  it "rejects an inventory that doesn't say what is in effect" do
    messages = described_class.findings(registry, evidence, results: results, overrides: [], inventory: { "overrides" => { "unclassified" => [], "unknown" => [], "not_applied" => nil } }, changes: [], today: today)
    expect(messages).to contain_exactly(/doesn't say which changes are in effect/)
  end

  it "warns a month before a gap expires, and when a change is in effect again" do
    files["config/override_tests.yml"] = files["config/override_tests.yml"].sub("module: Gem::B", "module: Gem::B\n    not_in_effect: { reason: Later., expires: 2027-03-31 }")
    notices = ->(day, names = [ "Tag < Gem::B" ]) { described_class.notices(registry, { "overrides" => { "not_applied" => names } }, today: day) }
    expect(notices.(Date.new(2027, 2, 28))).to contain_exactly(/Tag < Gem::B is declared, but not in effect.*until 2027-03-31/)
    expect(notices.(Date.new(2027, 3, 1))).to contain_exactly(/Tag < Gem::B is declared/, /DRAFT-002: the gap of host_browser expires on 2027-03-31/)
    expect(notices.(today, [])).to contain_exactly(/Tag < Gem::B is in effect now/)
    expect(notices.(today, nil)).to be_empty
  end

  it "lists everything a required check would reject" do
    requests.shift
    evidence[%w[host_browser chromium]].problems << "browser has no report"
    messages = described_class.findings(registry, evidence, results: results, overrides: described_class.overrides(registry, evidence),
                                                            inventory: { "routes" => { "unclassified" => [ "x#y" ], "unknown" => [] }, "workers" => nil,
                                                                         "overrides" => { "unclassified" => [], "unknown" => [], "not_applied" => [ "Tag < Gem::B" ] } },
                                                            changes: [ FeatureRegistry::Change.new("DRAFT-001", "expected", "a -> b") ], today: Date.new(2027, 4, 1))
    expect(messages).to contain_exactly(
      /DRAFT-001.1 .*missing/, /Status < Gem::A.*publishes.*missing/, "browser has no report", /routes: no feature covers x#y/, /The inventory of workers is missing/, /Tag < Gem::B is declared, but not in effect/,
      /DRAFT-001: expected changed without an explanation/, /DRAFT-002: the gap of host_browser expired on 2027-03-31/
    )
  end
end
