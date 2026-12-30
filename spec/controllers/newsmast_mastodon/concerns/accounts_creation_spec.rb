# frozen_string_literal: true

require "rails_helper"

RSpec.describe NewsmastMastodon::Concerns::AccountsCreation do
  subject(:controller) do
    Class.new do
      include NewsmastMastodon::Concerns::AccountsCreation
      attr_accessor :doorkeeper_token, :request, :response_body, :status

      def headers
        @headers ||= {}
      end
    end.new
  end

  before do
    allow(NewsmastMastodon::CivicrmRoleAssignmentWorker).to receive(:perform_async)
    allow(ENV).to receive(:fetch).and_call_original
    allow(ENV).to receive(:fetch).with("CSID_ROLE_ASSIGNMENT_ENABLED", "false").and_return("true")
    allow(ENV).to receive(:fetch).with("LOCAL_DOMAIN", nil).and_return("example.test")
  end

  describe "#signup_reason" do
    it "keeps a supplied nonblank reason" do
      expect(controller.send(:signup_reason, "Because I want to join")).to eq("Because I want to join")
    end

    it "uses the signup fallback for blank or missing reasons" do
      expect(controller.send(:signup_reason, "   ")).to eq("Signing up via example.test App")
      expect(controller.send(:signup_reason, nil)).to eq("Signing up via example.test App")
    end
  end

  describe "#add_pending_status_field" do
    let(:params) { { reason: "Joining" } }

    it "adds the Pending status profile field when enabled" do
      allow(ENV).to receive(:fetch).with("ACCOUNT_SIGNUP_PENDING_STATUS_FIELD_ENABLED", "false").and_return("true")

      expect(controller.send(:add_pending_status_field, params)).to eq(
        reason: "Joining",
        fields_attributes: [ { name: "Status", value: "Pending" } ]
      )
    end

    it "leaves signup parameters unchanged when disabled" do
      allow(ENV).to receive(:fetch).with("ACCOUNT_SIGNUP_PENDING_STATUS_FIELD_ENABLED", "false").and_return("false")

      expect(controller.send(:add_pending_status_field, params)).to equal(params)
      expect(params).to eq(reason: "Joining")
    end
  end

  describe "#account_params" do
    it "permits the brand account owner fields" do
      params = ActionController::Parameters.new(username: "adidas", first_name: "Jane", last_name: "Doe", authenticated_owner: "1", brand_name: "Adidas", admin: true)
      controller.define_singleton_method(:params) { params }

      expect(controller.send(:account_params).to_h).to include("first_name" => "Jane", "last_name" => "Doe", "authenticated_owner" => "1", "brand_name" => "Adidas")
      expect(controller.send(:account_params).to_h).not_to have_key("admin")
    end
  end

  describe "#create" do
    it "passes the Pending status field to account signup when enabled" do
      membership_check = double(call: double(valid?: true))
      sign_up_service = double
      token = double
      token_response = double(headers: {}, body: {}, status: 200)
      application = double
      params = { username: "new_user", email: "new@example.test", password: "password" }

      allow(ENV).to receive(:fetch).with("ACCOUNT_SIGNUP_PENDING_STATUS_FIELD_ENABLED", "false").and_return("true")
      allow(NewsmastMastodon::CivicrmMembershipCheckService).to receive(:new).with("new@example.test").and_return(membership_check)
      allow(controller).to receive(:account_params).and_return(params)
      allow(controller).to receive(:doorkeeper_token).and_return(double(application: application))
      allow(controller).to receive(:request).and_return(double(remote_ip: "127.0.0.1"))
      allow(controller).to receive(:headers).and_return({})
      allow(controller).to receive(:response_body=)
      allow(controller).to receive(:status=)
      allow(controller).to receive(:is_non_channel?).and_return(true)
      allow(controller).to receive(:generate_opt_token)
      allow(controller).to receive(:enqueue_role_assignment)
      stub_const("AppSignUpService", Class.new)
      doorkeeper = Module.new
      doorkeeper.const_set(:OAuth, Module.new)
      doorkeeper.const_get(:OAuth).const_set(:TokenResponse, Class.new do
        def initialize(_token); end
      end)
      stub_const("Doorkeeper", doorkeeper)
      allow(AppSignUpService).to receive(:new).and_return(sign_up_service)
      allow(sign_up_service).to receive(:call).and_return(token)
      allow(Doorkeeper::OAuth::TokenResponse).to receive(:new).with(token).and_return(token_response)

      controller.create

      expect(sign_up_service).to have_received(:call).with(
        application,
        "127.0.0.1",
        hash_including(fields_attributes: [ { name: "Status", value: "Pending" } ])
      )
    end
  end

  it "enqueues role assignment for the newly created user" do
    token = instance_double("Doorkeeper::AccessToken", resource_owner_id: 42)

    controller.send(:enqueue_role_assignment, token)

    expect(NewsmastMastodon::CivicrmRoleAssignmentWorker).to have_received(:perform_async).with(42)
  end

  it "does not enqueue when role assignment is disabled" do
    allow(ENV).to receive(:fetch).with("CSID_ROLE_ASSIGNMENT_ENABLED", "false").and_return("false")
    token = instance_double("Doorkeeper::AccessToken", resource_owner_id: 42)

    controller.send(:enqueue_role_assignment, token)

    expect(NewsmastMastodon::CivicrmRoleAssignmentWorker).not_to have_received(:perform_async)
  end

  it "does not enqueue without a resource owner" do
    token = instance_double("Doorkeeper::AccessToken", resource_owner_id: nil)

    controller.send(:enqueue_role_assignment, token)

    expect(NewsmastMastodon::CivicrmRoleAssignmentWorker).not_to have_received(:perform_async)
  end

  it "logs and continues when enqueue fails" do
    token = instance_double("Doorkeeper::AccessToken", resource_owner_id: 42)
    enqueue_error = Class.new(StandardError)
    allow(NewsmastMastodon::CivicrmRoleAssignmentWorker).to receive(:perform_async).and_raise(enqueue_error)
    allow(Rails.logger).to receive(:error)

    expect { controller.send(:enqueue_role_assignment, token) }.not_to raise_error
    expect(Rails.logger).to have_received(:error).with("CiviCRM role assignment enqueue failed: #{enqueue_error}")
  end
end
