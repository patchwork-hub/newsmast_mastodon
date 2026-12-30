# frozen_string_literal: true

require "rails_helper"

# The rules by themselves. spec/requests/local_only_visibility_spec.rb checks
# them inside Mastodon.
RSpec.describe NewsmastMastodon::Overrides::LocalOnly do
  describe described_class::StatusPolicyExtension do
    let(:policy_class) do
      Struct.new(:current_account, :record) { def show? = true }.prepend(described_class)
    end
    let(:local_account) { double("Account", local?: true) }
    let(:remote_account) { double("Account", local?: false) }

    def show?(account, local_only:)
      policy_class.new(account, double("Status", local_only?: local_only)).show?
    end

    it "shows a local-only post to local accounts only" do
      expect(show?(local_account, local_only: true)).to be(true)
      expect(show?(remote_account, local_only: true)).to be(false)
      expect(show?(nil, local_only: true)).to be(false)
    end

    it "leaves the decision about other posts, also without a value, to Mastodon" do
      [ false, nil ].each do |local_only|
        [ local_account, remote_account, nil ].each do |account|
          expect(show?(account, local_only: local_only)).to be(true)
        end
      end
    end
  end

  describe described_class::DistributionWorkerExtension do
    let(:worker) do
      Class.new { def perform(status_id, options = {}) = [ status_id, options ] }.prepend(described_class).new
    end

    before do
      stub_const("Status", Class.new { def self.exists?(*) = nil })
      allow(Status).to receive(:exists?) { |id:, local_only:| id == 1 && local_only }
    end

    it "sends nothing for a local-only post, and passes on everything for others" do
      expect(worker.perform(1)).to be_nil
      expect(worker.perform(1, { "updated_at" => "now" })).to be_nil
      expect(worker.perform(2)).to eq([ 2, {} ])
      expect(worker.perform(2, { "updated_at" => "now" })).to eq([ 2, { "updated_at" => "now" } ])
    end
  end
end
