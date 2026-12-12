# frozen_string_literal: true

require "rails_helper"

RSpec.describe NewsmastMastodon::RemovePendingBadgeService, type: :service do
  let(:field_class) { Struct.new(:name, :value, keyword_init: true) }
  let(:account) { double("Account", id: 42, fields: fields) }
  let(:update_service) { double("UpdateAccountService", call: true) }
  let(:distribution_worker) { Class.new { def self.perform_in(*); end } }

  before do
    stub_const("UpdateAccountService", Class.new) unless defined?(UpdateAccountService)
    stub_const("ActivityPub::UpdateDistributionWorker", distribution_worker)
    stub_const("ActivityPub::UpdateDistributionWorker::DEBOUNCE_DELAY", 5)
    allow(UpdateAccountService).to receive(:new).and_return(update_service)
    allow(distribution_worker).to receive(:perform_in)
  end

  context "when the account has the pending badge" do
    let(:fields) do
      [
        field_class.new(name: "Website", value: "https://example.com"),
        field_class.new(name: "Status", value: "Pending"),
        field_class.new(name: "Status", value: "Active")
      ]
    end

    it "removes only the pending badge and federates the profile update" do
      expect(described_class.new.call(account)).to be(true)

      expect(update_service).to have_received(:call).with(
        account,
        { fields_attributes: [
          { name: "Website", value: "https://example.com" },
          { name: "Status", value: "Active" }
        ] },
        raise_error: true
      )
      expect(distribution_worker).to have_received(:perform_in).with(5, 42)
    end
  end

  context "when the account has only a non-exact match" do
    let(:fields) { [ field_class.new(name: "status", value: "Pending"), field_class.new(name: "Status", value: "pending ") ] }

    it "does not update the account" do
      expect(described_class.new.call(account)).to be(false)

      expect(UpdateAccountService).not_to have_received(:new)
      expect(distribution_worker).not_to have_received(:perform_in)
    end
  end
end
