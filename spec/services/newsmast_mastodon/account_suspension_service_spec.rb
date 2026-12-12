# frozen_string_literal: true

require "rails_helper"

RSpec.describe NewsmastMastodon::AccountSuspensionService, type: :service do
  let(:actor) { double("ActorAccount", action_logs: action_logs) }
  let(:action_logs) { double("ActionLogs", create: true) }
  let(:target) { double("TargetAccount", id: 7, unsuspend!: true) }

  before do
    stub_const("Mastodon::NotPermittedError", Class.new(StandardError))
  end

  describe "#suspend" do
    let(:account_action) { double("AccountAction", "target_account=": nil, "current_account=": nil, save!: true) }

    before do
      stub_const("Admin::AccountAction", Class.new { def initialize(*); end })
      allow(Admin::AccountAction).to receive(:new).and_return(account_action)
    end

    it "runs Mastodon's admin suspend action with the owner as actor" do
      described_class.new.suspend(actor: actor, target: target, options: { "text" => "Spam", "send_email_notification" => "false", "type" => "silence" })

      expect(Admin::AccountAction).to have_received(:new).with(text: "Spam", send_email_notification: "false", type: "suspend")
      expect(account_action).to have_received(:target_account=).with(target)
      expect(account_action).to have_received(:current_account=).with(actor)
      expect(account_action).to have_received(:save!)
    end
  end

  describe "#unsuspend" do
    let(:policy) { double("AccountPolicy", unsuspend?: permitted) }
    let(:permitted) { true }

    before do
      stub_const("AccountPolicy", Class.new { def initialize(*); end })
      stub_const("Admin::UnsuspensionWorker", Class.new { def self.perform_async(*); end })
      allow(AccountPolicy).to receive(:new).with(actor, target).and_return(policy)
      allow(Admin::UnsuspensionWorker).to receive(:perform_async)
    end

    it "unsuspends, queues the unsuspension worker, and logs the action" do
      described_class.new.unsuspend(actor: actor, target: target)

      expect(target).to have_received(:unsuspend!)
      expect(Admin::UnsuspensionWorker).to have_received(:perform_async).with(7)
      expect(action_logs).to have_received(:create).with(action: :unsuspend, target: target)
    end

    context "when the actor is not permitted" do
      let(:permitted) { false }

      it "raises without changing the account" do
        expect { described_class.new.unsuspend(actor: actor, target: target) }.to raise_error(Mastodon::NotPermittedError)
        expect(target).not_to have_received(:unsuspend!)
      end
    end
  end
end
