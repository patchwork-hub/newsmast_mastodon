# frozen_string_literal: true

require "rails_helper"

RSpec.describe NewsmastMastodon::AccountOwner do
  let(:account) { Fabricate(:account) }

  around do |example|
    original_cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    example.run
  ensure
    Rails.cache = original_cache
  end

  it "requires both names when the owner is authenticated" do
    require_host!
    owner = described_class.new(account: account, authenticated_owner: true)

    expect(owner).not_to be_valid
    expect(owner.errors.attribute_names).to include(:first_name, :last_name)
  end

  it "allows names without the authenticated checkbox" do
    require_host!

    expect(described_class.new(account: account, first_name: "Jane")).to be_valid
  end

  it "limits name length" do
    require_host!
    owner = described_class.new(account: account, first_name: "a" * 101, last_name: "Doe")

    expect(owner).not_to be_valid
    expect(owner.errors.attribute_names).to eq([ :first_name ])
  end

  it "squishes names and stores blanks as nil" do
    require_host!
    owner = described_class.create!(account: account, first_name: "  Jane   Ann ", last_name: "   ")

    expect(owner.reload).to have_attributes(first_name: "Jane Ann", last_name: nil)
  end

  it "allows only one owner per account" do
    require_host!
    described_class.create!(account: account, first_name: "Jane")

    expect(described_class.new(account: account, first_name: "John")).not_to be_valid
  end

  it "tracks when ownership was authenticated" do
    require_host!
    owner = described_class.create!(account: account, first_name: "Jane", last_name: "Doe", authenticated_owner: true)
    authenticated_at = owner.authenticated_at
    expect(authenticated_at).to be_present

    owner.update!(first_name: "Janet")
    expect(owner.authenticated_at).to eq(authenticated_at)

    owner.update!(authenticated_owner: false)
    expect(owner.authenticated_at).to be_nil
  end

  describe ".cached_summary_for" do
    it "returns nil when the account has no owner" do
      require_host!

      expect(described_class.cached_summary_for(account.id)).to be_nil
    end

    it "returns the owner summary and refreshes it when the owner changes" do
      require_host!
      owner = described_class.create!(account: account, first_name: "Jane", last_name: "Doe", authenticated_owner: true)

      expect(described_class.cached_summary_for(account.id)).to eq(first_name: "Jane", last_name: "Doe", authenticated: true)

      owner.update!(first_name: "Janet")
      expect(described_class.cached_summary_for(account.id)).to include(first_name: "Janet")

      owner.destroy!
      expect(described_class.cached_summary_for(account.id)).to be_nil
    end

    it "refreshes a cached absent owner once an owner is created" do
      require_host!
      expect(described_class.cached_summary_for(account.id)).to be_nil

      described_class.create!(account: account, first_name: "Jane")

      expect(described_class.cached_summary_for(account.id)).to eq(first_name: "Jane", last_name: nil, authenticated: false)
    end
  end

  it "is destroyed with its account" do
    require_host!
    described_class.create!(account: account, first_name: "Jane")

    account.destroy!

    expect(described_class.where(account_id: account.id)).not_to exist
  end
end
