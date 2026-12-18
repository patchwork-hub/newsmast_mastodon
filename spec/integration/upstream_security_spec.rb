# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Upstream ActivityPub signature verification", type: :integration do
  it "accepts a valid signature but rejects a signed ambiguous JSON-LD document" do
    require_host!

    sender = Fabricate(:account)
    keypair = sender.keypair(type: :rsa)
    allow(Keypair).to receive(:from_keyid).and_return(keypair)

    document = {
      "@context" => "https://www.w3.org/ns/activitystreams",
      "id" => "https://example.test/activity",
      "type" => "Create",
      "object" => { "id" => "https://example.test/note", "type" => "Note", "content" => "Hello" }
    }

    signed = ActivityPub::LinkedDataSignature.new(document).sign!(sender)
    expect(ActivityPub::LinkedDataSignature.new(signed).verify_actor!).to eq(sender)

    ambiguous = document.merge(
      "object" => [
        { "id" => "https://example.test/note", "type" => "Note", "content" => "Hello" },
        { "id" => "https://example.test/note", "type" => "Note", "summary" => "Other" }
      ]
    )
    signed_ambiguous = ActivityPub::LinkedDataSignature.new(ambiguous).sign!(sender)
    expect(ActivityPub::LinkedDataSignature.new(signed_ambiguous).verify_actor!).to be_nil
  end
end
