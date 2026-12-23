# frozen_string_literal: true

require "date"
require_relative "../../../script/ci/feature_registry"

RSpec.describe FeatureRegistry do
  let(:today) { Date.new(2026, 12, 23) }

  let(:suites) { <<~YAML }
    suites:
      host_request:
        format: rspec
        files: spec/requests/**/*_spec.rb
        environments:
          - { name: host, artifact: spec-evidence-host, report: results.json, job: host-integration }
      search_index:
        format: verification
        environments:
          - { name: opensearch, artifact: verification-search-opensearch, report: summary.json, job: search }
          - { name: elasticsearch, artifact: verification-search-elasticsearch, report: summary.json, job: search }
  YAML
  let(:drafts) { <<~YAML }
    id: drafts
    owner: "@example/team"
    criticality: critical
    covers:
      routes:
        drafted_statuses: [index, publish]
      flags: [DRAFTS_ENABLED]
    scenarios:
      - id: DRAFT-001
        expected: Publishing a draft creates one post.
        required_suites: [host_request, search_index]
        cases:
          - id: DRAFT-001.1
            suite: host_request
            file: spec/requests/drafts_spec.rb
            name: Drafts publishes
          - { id: DRAFT-001.2, suite: search_index, name: search }
      - id: DRAFT-002
        expected: A rejected publish keeps the draft.
        required_suites: [host_request]
        gaps:
          - { suite: host_request, reason: Not written yet., expires: 2027-03-31 }
  YAML
  let(:overrides) { <<~YAML }
    classes:
      - class: Status
        module: Gem::StatusConcern
        scenarios: [DRAFT-001]
        tests:
          spec/requests/drafts_spec.rb: [publishes, keeps the text]
    files:
      app/chewy/statuses_index.rb:
        spec/requests/drafts_spec.rb: all
  YAML

  def registry(feature: drafts, **files)
    described_class.new({
      "config/feature_suites.yml" => suites, "config/features/drafts.yml" => feature, "config/override_tests.yml" => overrides,
      "config/upgrade_coverage.yml" => "areas:\n  posting:\n    paths: [app/x.rb]\n    scenarios: [DRAFT-001]\n", "config/feature_changes.yml" => "changes: []\n"
    }.merge(files.transform_keys(&:to_s)))
  end

  def problems(text, **files) = registry(feature: text, **files).problems(today: today)

  it "accepts a complete registry" do
    expect(registry.problems(today: today)).to be_empty
    expect(registry.cases.map { |entry| entry["id"] }).to eq(%w[DRAFT-001.1 DRAFT-001.2])
    expect(registry.scenarios.fetch("DRAFT-002")["feature"]).to eq("drafts")
  end

  describe "problems" do
    {
      "an unknown key" => [ "owner:", "ownr: x\nowner:", /drafts: unknown key ownr/ ],
      "a missing owner" => [ "owner: \"@example/team\"", "owner: ''", /drafts: owner is missing/ ],
      "an unknown criticality" => [ "critical\n", "urgent\n", /criticality must be one of/ ],
      "another ID than the file's name" => [ "id: drafts", "id: draft", /must be drafts, like its file/ ],
      "a duplicate scenario" => [ "id: DRAFT-002", "id: DRAFT-001", /DRAFT-001 is defined more than once/ ],
      "a duplicate case" => [ "id: DRAFT-001.2", "id: DRAFT-001.1", /DRAFT-001.1 is defined more than once/ ],
      "a case of another scenario" => [ "id: DRAFT-001.2", "id: DRAFT-002.2", /DRAFT-002.2 must start with DRAFT-001\./ ],
      "an ID that isn't stable" => [ "id: DRAFT-002", "id: drafts 2", /"drafts 2" is not an ID like/ ],
      "no expected behaviour" => [ "expected: Publishing a draft creates one post.", "expected: ''", /DRAFT-001: expected is missing/ ],
      "an unknown suite" => [ "[host_request, search_index]", "[host_request, search_index, moon]", /DRAFT-001: unknown suite moon/ ],
      "a required suite without a case or a gap" => [ "      - { id: DRAFT-001.2, suite: search_index, name: search }\n", "", /DRAFT-001: search_index has no case and no gap/ ],
      "a case for a suite that isn't required" => [ "[host_request, search_index]", "[host_request]", /DRAFT-001.2: search_index is not a required suite/ ],
      "a file of another suite" => [ "file: spec/requests/drafts_spec.rb", "file: spec/browser/drafts_spec.rb", /DRAFT-001.1: spec\/browser\/drafts_spec.rb is not a file of host_request/ ],
      "a case without a file" => [ "file: spec/requests/drafts_spec.rb\n", "\n", /DRAFT-001.1: file is missing/ ],
      "a case without a name" => [ "name: Drafts publishes", "name: ''", /DRAFT-001.1: name is missing/ ],
      "an unknown environment" => [ "suite: search_index, name: search", "suite: search_index, name: search, environments: [solr]", /DRAFT-001.2: search_index has no environment solr/ ],
      "no environment at all" => [ "suite: search_index, name: search", "suite: search_index, name: search, environments: []", /DRAFT-001.2: environments is empty/ ],
      "a scenario that is no mapping" => [ "  - id: DRAFT-002", "  - text\n  - id: DRAFT-002", /drafts: an entry of scenarios is not a mapping/ ],
      "a case that is no mapping" => [ "      - { id: DRAFT-001.2, suite: search_index, name: search }", "      - text\n      - { id: DRAFT-001.2, suite: search_index, name: search }", /DRAFT-001: an entry of cases is not a mapping/ ],
      "a gap without a reason" => [ "reason: Not written yet., ", "", /DRAFT-002: the gap of host_request needs a reason/ ],
      "a gap without a date" => [ ", expires: 2027-03-31", "", /DRAFT-002: the gap of host_request needs a date in expires/ ]
    }.each do |name, (from, to, message)|
      it "reports #{name}" do
        expect(drafts).to include(from)
        expect(problems(drafts.sub(from, to))).to include(message)
      end
    end

    it "accepts a gap next to a case, for a suite that shows only a part" do
      with_both = drafts.sub("cases:", "gaps:\n      - { suite: host_request, reason: x, expires: 2027-03-31 }\n    cases:")
      expect(problems(with_both)).to be_empty
    end

    it "reports a suite whose results nobody could check" do
      expect(problems(drafts, "config/feature_suites.yml" => suites.sub("artifact: spec-evidence-host, ", ""))).to include("host_request: host needs an artifact, a report and a job")
      expect(problems(drafts, "config/feature_suites.yml" => suites.sub("format: rspec", "format: tap"))).to include("host_request: unknown format tap")
    end

    it "reports references to scenarios that don't exist" do
      expect(problems(drafts, "config/override_tests.yml" => overrides.sub("scenarios:", "not_in_effect: { reason: x, expires: soon }\n    scenarios:"))).to include(/Status < Gem::StatusConcern: not_in_effect needs a reason and a date in expires/)
      expect(problems(drafts, "config/override_tests.yml" => overrides.sub("DRAFT-001", "DRAFT-009"))).to include(/override_tests.yml: Status < Gem::StatusConcern: unknown scenario DRAFT-009/)
      expect(problems(drafts, "config/upgrade_coverage.yml" => "areas:\n  posting: { scenarios: [NOPE-001] }\n")).to include(/upgrade_coverage.yml: posting: unknown scenario NOPE-001/)
    end

    it "reports a removed ID that is used again" do
      reused = "changes:\n  - { id: DRAFT-001, change: removed, reason: Drafts are gone. }\n"
      expect(problems(drafts, "config/feature_changes.yml" => reused)).to include(/DRAFT-001 was removed.*must not be used again/)
    end

    it "reports a change without a reason" do
      expect(problems(drafts, "config/feature_changes.yml" => "changes:\n  - { id: DRAFT-005, change: removed }\n")).to include(/DRAFT-005: a change needs an id, a change .* and a reason/)
    end

    it "can't be read when a file is no YAML mapping" do
      expect { registry(feature: "- a\n") }.to raise_error(described_class::Error, %r{config/features/drafts.yml is not a mapping})
      expect { registry(feature: "a: [") }.to raise_error(described_class::Error, %r{config/features/drafts.yml can't be read})
      expect { registry(feature: drafts, "config/upgrade_coverage.yml" => "areas:\n  posting:\n") }.to raise_error(described_class::Error, /upgrade_coverage.yml: posting is not a mapping/)
      expect { registry(feature: drafts, "config/override_tests.yml" => "classes: [x]\n") }.to raise_error(described_class::Error, /override_tests.yml: an entry of classes is not a mapping/)
      expect { described_class.new({}) }.to raise_error(described_class::Error, /no features/)
    end
  end

  it "lists the gaps, with the feature's owner and whether they expired" do
    expect(registry.gaps(today: today)).to contain_exactly(a_hash_including("scenario" => "DRAFT-002", "suite" => "host_request", "owner" => "@example/team", "expired" => false))
    expect(registry.gaps(today: Date.new(2027, 4, 1)).first["expired"]).to be(true)
  end

  describe "changes since the base" do
    def changes(text, **files) = described_class.changes(registry, registry(feature: text, **files)).map { |change| change.values_at("id", "change") }

    let(:added) { "#{drafts}  - id: DRAFT-003\n    expected: New.\n    required_suites: [host_request]\n" }
    let(:gap) { "    gaps: [{ suite: host_request, reason: x, expires: 2027-01-31 }]\n" }

    it "is empty for the same registry and for an addition with its tests" do
      expect(changes(drafts)).to be_empty
      expect(changes("#{added}    cases: [{ id: DRAFT-003.1, suite: host_request, file: spec/requests/drafts_spec.rb, name: Drafts new }]\n")).to be_empty
    end

    it "finds a new gap, which nothing can explain for a critical scenario" do
      high = ->(text) { text.sub("criticality: critical", "criticality: high") }
      found = described_class.changes(registry(feature: high.(drafts)), registry(feature: high.(added + gap))).map { |change| change.values_at("id", "change") }
      expect(found).to eq([ %w[DRAFT-003 gap] ])

      expect(changes(added + gap)).to eq([ %w[DRAFT-003 exemption] ])
      with_gap = drafts.sub("cases:", "gaps:\n      - { suite: host_request, reason: x, expires: 2027-03-31 }\n    cases:")
      expect(changes(with_gap)).to eq([ %w[DRAFT-001 exemption] ])
      explained = { "config/feature_changes.yml" => "changes:\n  - { id: DRAFT-001, change: exemption, reason: Please. }\n" }
      expect(registry(feature: with_gap, **explained).problems(today: today)).to include(/a change needs an id, a change/)
    end

    it "lists what was added, changed and removed" do
      text = added.sub("creates one post", "may create a post").sub(/  - id: DRAFT-002.*(?=  - id: DRAFT-003)/m, "")
      expect(described_class.difference(registry, registry(feature: text))).to eq("added" => %w[DRAFT-003], "changed" => %w[DRAFT-001], "removed" => %w[DRAFT-002])
    end

    {
      "removed cases" => [ /      - \{ id: DRAFT-001.2.*\n/, "", [ %w[DRAFT-001.2 removed] ] ],
      "another expectation" => [ "creates one post", "may create a post", [ %w[DRAFT-001 expected] ] ],
      "fewer suites" => [ "[host_request, search_index]", "[host_request]", [ %w[DRAFT-001 suites] ] ],
      "fewer environments" => [ "suite: search_index, name: search", "suite: search_index, name: search, environments: [opensearch]", [ %w[DRAFT-001.2 environments] ] ],
      "another test" => [ "name: Drafts publishes", "name: Drafts work", [ %w[DRAFT-001.1 evidence] ] ],
      "lower criticality" => [ "criticality: critical", "criticality: normal", [ %w[drafts criticality] ] ],
      "a longer gap" => [ "2027-03-31", "2028-03-31", [ %w[DRAFT-002 gap] ] ],
      "another reason for a gap" => [ "Not written yet.", "Something else.", [ %w[DRAFT-002 gap] ] ],
      "a feature that covers less" => [ "[index, publish]", "[index]", [ %w[drafts covers] ] ]
    }.each do |name, (from, to, expected)|
      it "finds #{name}" do
        expect(changes(drafts.sub(from, to))).to eq(expected)
      end
    end

    it "finds a removed scenario once, not each of its cases" do
      without = drafts.sub(/  - id: DRAFT-001.*(?=  - id: DRAFT-002)/m, "")
      expect(changes(without)).to eq([ %w[DRAFT-001 removed] ])
    end

    it "finds a removed environment of a suite, and removed tests of an override" do
      expect(changes(drafts, "config/feature_suites.yml" => suites.sub(/      - \{ name: elasticsearch.*\n/, ""))).to eq([ %w[search_index environments] ])
      expect(changes(drafts, "config/override_tests.yml" => overrides.sub(", keeps the text", ""))).to eq([ [ "Status < Gem::StatusConcern", "tests" ] ])
      expect(changes(drafts, "config/override_tests.yml" => overrides.sub(": all", ": [one]"))).to eq([ [ "app/chewy/statuses_index.rb", "tests" ] ])
    end

    it "finds a scenario that moved to a less important feature" do
      other = drafts.sub("id: drafts", "id: other").sub("criticality: critical", "criticality: normal")
      moved = other.sub(/  - id: DRAFT-002.*/m, "")
      rest = drafts.sub(/  - id: DRAFT-001.*(?=  - id: DRAFT-002)/m, "")
      expect(changes(rest, "config/features/other.yml" => moved)).to eq([ %w[DRAFT-001 criticality] ])
    end

    it "finds what a renamed feature lost" do
      renamed = drafts.sub("id: drafts", "id: other").sub("creates one post", "may create a post").sub(/  - id: DRAFT-002.*/m, "")
      files = { "config/feature_suites.yml" => suites, "config/features/other.yml" => renamed }
      found = described_class.changes(registry, described_class.new(files)).map { |change| change.values_at("id", "change") }
      expect(found).to include(%w[drafts removed], %w[DRAFT-001 expected], %w[DRAFT-002 removed])
    end

    it "finds another source or check of a suite's results" do
      {
        "artifact: spec-evidence-host" => "artifact: spec-evidence-other", "job: host-integration" => "job: lint", "files: spec/requests" => "files: spec",
        "format: rspec" => "format: rspec\n    standalone: true"
      }.each do |from, to|
        expect(changes(drafts, "config/feature_suites.yml" => suites.sub(from, to))).to eq([ %w[host_request evidence] ]), to
      end
      checked = suites.sub("report: results.json,", "report: results.json, summary: summary.json,")
      expect(changes(drafts, "config/feature_suites.yml" => checked)).to be_empty
      expect(described_class.changes(registry("config/feature_suites.yml" => checked), registry).map { |change| change.values_at("id", "change") }).to eq([ %w[host_request evidence] ])
    end

    it "finds an override that now depends on a setting, and an area with fewer scenarios" do
      expect(changes(drafts, "config/override_tests.yml" => overrides.sub("scenarios:", "applies_when: x\n    scenarios:"))).to eq([ [ "Status < Gem::StatusConcern", "flags" ] ])
      expect(changes(drafts, "config/upgrade_coverage.yml" => "areas: {}\n")).to eq([ %w[posting covers] ])
      expect(changes(drafts, "config/upgrade_coverage.yml" => "areas:\n  posting: { paths: [app/x.rb] }\n")).to eq([ %w[posting covers] ])
    end

    it "finds an override that belongs to fewer scenarios" do
      expect(changes(drafts, "config/override_tests.yml" => overrides.sub("[DRAFT-001]", "[DRAFT-002]"))).to eq([ [ "Status < Gem::StatusConcern", "covers" ] ])
    end

    it "finds an override that may now be without effect, or for longer" do
      known = ->(date, reason = "Later.") { overrides.sub("scenarios:", "not_in_effect: { reason: #{reason}, expires: #{date} }\n    scenarios:") }
      with = ->(text) { registry("config/override_tests.yml" => text) }
      found = ->(before, after) { described_class.changes(with.(before), with.(after)).map { |change| change.values_at("id", "change") } }
      gap = [ [ "Status < Gem::StatusConcern", "gap" ] ]
      expect(found.(overrides, known.("2027-01-31"))).to eq(gap)
      expect(found.("classes: []\n", known.("2027-01-31").sub(/^files:.*/m, ""))).to eq(gap)
      expect(found.(known.("2027-01-31"), known.("2027-02-28"))).to eq(gap)
      expect(found.(known.("2027-01-31"), known.("2027-01-31", "Never."))).to eq(gap)
      expect(found.(known.("2027-01-31"), known.("2027-01-30"))).to be_empty
      expect(found.(known.("2027-01-31"), overrides)).to be_empty
    end

    it "finds an explanation that was taken out, which nothing can explain" do
      explained = { "config/feature_changes.yml" => "changes:\n  - { id: OLD-001, change: removed, reason: Agreed. }\n" }
      expect(described_class.unexplained(registry(**explained), registry).map { |change| change.values_at("id", "change") }).to eq([ %w[OLD-001 explanation] ])
    end

    it "accepts only an explanation that the base doesn't have yet" do
      weaker = drafts.sub("creates one post", "may create a post")
      explained = { "config/feature_changes.yml" => "changes:\n  - { id: DRAFT-001, change: expected, reason: Agreed. }\n" }
      unexplained = ->(base, head) { described_class.unexplained(base, head).map { |change| change["id"] } }

      expect(unexplained.(registry, registry(feature: weaker))).to eq([ "DRAFT-001" ])
      expect(unexplained.(registry, registry(feature: weaker, **explained))).to be_empty
      expect(unexplained.(registry(**explained), registry(feature: weaker, **explained))).to eq([ "DRAFT-001" ])
    end
  end
end
