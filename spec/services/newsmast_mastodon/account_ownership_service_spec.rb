# frozen_string_literal: true

require "rails_helper"

RSpec.describe NewsmastMastodon::AccountOwnershipService do
  subject(:service) { described_class.new }

  let(:enabled) { "true" }

  before do
    allow(ENV).to receive(:fetch).and_call_original
    allow(ENV).to receive(:fetch).with("BRAND_ACCOUNT_OWNERSHIP_ENABLED", "false").and_return(enabled)
  end

  describe ".owner_params" do
    it "keeps only owner keys and casts the checkbox to a boolean" do
      params = ActionController::Parameters.new(first_name: "Jane", display_name: "Adidas", brand_name: "Adidas", authenticated_owner: "1").permit!

      expect(described_class.owner_params(params)).to eq(first_name: "Jane", authenticated_owner: true)
    end

    it "treats false-like checkbox values as unchecked" do
      expect(described_class.owner_params({ "authenticated_owner" => "0" })).to eq(authenticated_owner: false)
      expect(described_class.owner_params({ authenticated_owner: "" })).to eq(authenticated_owner: false)
    end

    it "returns nothing when no owner params are sent" do
      expect(described_class.owner_params({ display_name: "Adidas" })).to eq({})
      expect(described_class.owner_params(nil)).to eq({})
    end

    context "when the feature is disabled" do
      let(:enabled) { "false" }

      it "ignores owner params" do
        expect(described_class.owner_params({ first_name: "Jane", authenticated_owner: true })).to eq({})
      end
    end
  end

  describe "#call" do
    let(:account) { Fabricate(:account) }

    it "creates an authenticated owner" do
      require_host!

      owner = service.call(account, { first_name: "Jane", last_name: "Doe", authenticated_owner: "true" })

      expect(owner).to be_persisted
      expect(account.reload.patchwork_account_owner).to have_attributes(first_name: "Jane", last_name: "Doe", authenticated_owner: true)
    end

    it "updates only the params that are sent" do
      require_host!
      service.call(account, { first_name: "Jane", last_name: "Doe", authenticated_owner: true })

      service.call(account, { last_name: "Smith" })

      expect(account.reload.patchwork_account_owner).to have_attributes(first_name: "Jane", last_name: "Smith", authenticated_owner: true)
    end

    it "removes the owner when names and checkbox are cleared" do
      require_host!
      service.call(account, { first_name: "Jane" })

      expect(service.call(account, { first_name: "", last_name: "", authenticated_owner: false })).to be_nil
      expect(NewsmastMastodon::AccountOwner.where(account_id: account.id)).not_to exist
      expect(account.patchwork_account_owner).to be_nil
    end

    it "does not create a record for empty values" do
      require_host!

      expect(service.call(account, { first_name: "", authenticated_owner: "0" })).to be_nil
      expect(NewsmastMastodon::AccountOwner.where(account_id: account.id)).not_to exist
    end

    it "raises when the checkbox is set without names" do
      require_host!

      expect { service.call(account, { authenticated_owner: true }) }.to raise_error(ActiveRecord::RecordInvalid)
      expect(NewsmastMastodon::AccountOwner.where(account_id: account.id)).not_to exist
    end

    context "when the feature is disabled" do
      let(:enabled) { "false" }

      it "leaves the account unchanged" do
        require_host!

        expect(service.call(account, { first_name: "Jane" })).to be_nil
        expect(NewsmastMastodon::AccountOwner.where(account_id: account.id)).not_to exist
      end
    end
  end
end
