# frozen_string_literal: true

require "rails_helper"

RSpec.describe NewsmastMastodon::Concerns::CamfedHmacAuthentication do
  let(:controller_class) do
    Class.new(ActionController::Base) do
      include NewsmastMastodon::Concerns::CamfedHmacAuthentication

      attr_reader :camfed_error

      private

      def render_camfed_error(*args)
        @camfed_error = args
      end
    end
  end
  let(:controller) { controller_class.new }
  let(:timestamp) { "1700000000" }
  let(:body) { '{"sub":"abc","role":"member"}' }

  def authenticate(signature, timestamp_value: timestamp, raw_body: body)
    stub_const("ENV", ENV.to_hash.merge("COMMUNITY_HMAC_SECRET" => "cama-test-secret"))
    allow(Time).to receive(:now).and_return(Time.at(timestamp_value.to_i)) if timestamp_value == timestamp
    request = double(
      headers: { "X-CAMA-Timestamp" => timestamp_value, "X-CAMA-Signature" => signature },
      raw_post: raw_body
    )
    allow(controller).to receive(:request).and_return(request)
    controller.send(:authenticate_camfed_request!)
  end

  it "accepts the fixed Lambda-compatible HMAC vector over timestamp and raw body" do
    authenticate("761e8a89cf1088c964560c5816f019d83718bdad760e826a0e026b29e69b9f6a")

    expect(controller.camfed_error).to be_nil
  end

  it "rejects a signature when the raw body changes" do
    authenticate("761e8a89cf1088c964560c5816f019d83718bdad760e826a0e026b29e69b9f6a", raw_body: body + " ")

    expect(controller.camfed_error).to include("bad_signature", "Invalid request signature", :unauthorized)
  end

  it "rejects timestamps outside the five-minute window" do
    old_timestamp = (Time.now.to_i - 360).to_s
    authenticate("0" * 64, timestamp_value: old_timestamp)

    expect(controller.camfed_error).to include("bad_signature", "Request timestamp is outside the allowed window", :unauthorized)
  end

  it "rejects malformed or missing signature headers" do
    authenticate("not-hex")

    expect(controller.camfed_error).to include("bad_signature", "Invalid request signature", :unauthorized)
  end
end
