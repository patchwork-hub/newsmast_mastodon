# frozen_string_literal: true

require "rails_helper"

RSpec.describe NewsmastMastodon::Overrides::DisallowedHashtagsValidatorExtension, type: :validator do
  before { require_host! }

  let(:status) { Fabricate.build(:status, text: "Boats in the #harbor") }
  let(:message) { I18n.t("statuses.disallowed_hashtags", tags: "harbor", count: 1) }

  it "rejects a hashtag that is unlisted and not usable" do
    Fabricate(:tag, name: "harbor", listable: false, usable: false)

    expect(status).not_to be_valid
    expect(status.errors[:text]).to eq([ message ])
  end

  it "rejects a listed hashtag that is not usable" do
    Fabricate(:tag, name: "harbor", usable: false)

    expect(status).not_to be_valid
    expect(status.errors[:text]).to eq([ message ])
  end

  it "accepts a hashtag that is only unlisted, as keyword filters leave it" do
    Fabricate(:tag, name: "harbor", listable: false, trendable: false)

    expect(status).to be_valid
  end

  it "accepts a remote post with such a hashtag" do
    Fabricate(:tag, name: "harbor", listable: false, usable: false)
    remote = Fabricate.build(:status, text: status.text, account: Fabricate(:account, domain: "remote.example"), uri: "https://remote.example/1")

    expect(remote).to be_valid
  end
end
