# frozen_string_literal: true

require_relative "../../../script/ci/feature_catalog"

RSpec.describe FeatureCatalog do
  let(:registry) { FeatureRegistry.new(FeatureReport.files(".")) }
  let(:old) { "- [drafts] Preserve attachments when a publish fails.\n" }
  let(:note) { "- [none] Correct spelling in the setup guide.\n" }

  def errors(notes, paths = [], previous = old)
    described_class.review(previous, notes, paths, registry)
  end

  it "requires a fresh review even on documentation and rejects cosmetic edits" do
    expect(errors(old, [ "README.md" ])).not_to be_empty
    expect(errors(old + old)).not_to be_empty
    expect(errors(old + note)).to be_empty
    expect(errors(old + note, [ "app/models/example.rb" ])).to include(/runtime changes/)
    expect(errors(old + "- [none] TODO\n")).not_to be_empty
    expect(errors(old + "- [missing] Update the behavior of this feature.\n")).not_to be_empty
  end

  it "requires an entry for registered controllers and workers" do
    paths = %w[app/controllers/newsmast_mastodon/api/v1/drafted_statuses_controller.rb app/workers/newsmast_mastodon/civicrm_role_assignment_worker.rb]
    expect(errors(old + note, paths)).to include(/drafts, registration/)
  end

  it "fails closed when the base cannot be read" do
    allow(FeatureReport).to receive(:git).and_return(nil)
    expect { described_class.check_pr("a" * 40, old, registry) }.to raise_error(/Cannot compare/)
  end

  it "preserves earlier decisions" do
    expect(errors(note)).not_to be_empty
  end

  it "requires every changed registry area, including deletions" do
    paths = %w[config/features/login.yml config/features/retired.yml]
    expect(errors(old + note, paths)).not_to be_empty
    expect(errors(old + "- [login] Adjust the sign-in workflow.\n", paths)).not_to be_empty
    expect(errors(old + "- [login, retired] Move the previous flow into login.\n", paths)).to be_empty
  end

  it "matches registered service changes to their feature" do
    paths = %w[app/services/newsmast_mastodon/account_ownership_service.rb]
    expect(errors(old + note, paths)).not_to be_empty
    expect(errors(old + "- [brand-ownership] Keep the previous owner on failure.\n", paths)).to be_empty
  end

  it "keeps the checked-in list in sync, including evidence gaps" do
    page = File.read("FEATURES.md")
    expect(described_class.refresh(page, registry)).to eq(page)
    registry.gaps.each { |gap| expect(page).to include(FeatureReport.text(gap.fetch("reason"))) }
    expect(described_class.refresh(page.sub("LOGIN-001", "STALE"), registry)).to eq(page)
  end
end
