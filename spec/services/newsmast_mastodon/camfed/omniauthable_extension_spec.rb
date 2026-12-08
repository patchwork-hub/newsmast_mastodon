# frozen_string_literal: true

require "rails_helper"

RSpec.describe NewsmastMastodon::Camfed::OmniauthableExtension do
  subject(:omniauthable) { Object.new.extend(described_class) }

  it "rejects a non-Cognito subject before linking it to an account" do
    auth = double(provider: "openid_connect", uid: "not-a-cognito-sub", dig: nil)

    expect do
      omniauthable.find_for_omniauth(auth, double(id: 1))
    end.to raise_error(NewsmastMastodon::Camfed::AccountProvisioner::UsernameInvalid, "invalid Cognito subject")
  end
end
