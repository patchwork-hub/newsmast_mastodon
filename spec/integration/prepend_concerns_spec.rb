# frozen_string_literal: true

#
# Every example is `skip`ped until the Mastodon host harness is available.
# Remove the `skip` and implement the expectation once the host is loaded.
require "rails_helper"
require_relative "../../script/upgrade/method_drift"

RSpec.describe "Concern prepends", type: :integration do
  it "Status ancestors include NewsmastMastodon::Concerns::StatusConcern" do
    require_host!
    expect(Status.ancestors).to include(NewsmastMastodon::Concerns::StatusConcern)
  end

  it "Account ancestors include NewsmastMastodon::Concerns::AccountConcern" do
    require_host!
    expect(Account.ancestors).to include(NewsmastMastodon::Concerns::AccountConcern)
  end

  it "Feed ancestors include NewsmastMastodon::Concerns::FeedConcern" do
    require_host!
    expect(Feed.ancestors).to include(NewsmastMastodon::Concerns::FeedConcern)
  end

  it "User ancestors include NewsmastMastodon::Concerns::UserConcern" do
    require_host!
    expect(User.ancestors).to include(NewsmastMastodon::Concerns::UserConcern)
  end

  it "all controller prepends resolve to NewsmastMastodon::Overrides::*" do
    require_host!
    expect(Api::V1::StatusesController.ancestors).to include(NewsmastMastodon::Api::V1::StatusesControllerExtension)
    expect(Api::V1::Timelines::HomeController.ancestors).to include(NewsmastMastodon::Overrides::HomeExtendedTimeline)
    expect(Api::V1::Timelines::PublicController.ancestors).to include(NewsmastMastodon::Overrides::PublicExtendedTimeline)
    expect(FanOutOnWriteService.ancestors).to include(NewsmastMastodon::Concerns::FanOutOnWriteConcern)
  end

  it "account serializers include the brand account owner extension" do
    require_host!
    [ REST::AccountSerializer, REST::CredentialAccountSerializer, REST::MutedAccountSerializer ].each do |serializer|
      expect(serializer.ancestors).to include(Overrides::AccountOwnerSerializerExtension)
      expect(serializer._attributes).to include(:owner)
    end
    expect(REST::PartialAccountSerializer._attributes).not_to include(:owner)
  end

  # When Mastodon moves a method, the gem's addition to it never runs, without
  # any error. The reactions in threads were lost like that in Mastodon 4.6.
  it "adds only to methods that Mastodon still has" do
    require_host!
    lost = MethodDrift.hooks.filter_map { |host, name, kind| [ host, name ] if kind == :prepend && Object.const_defined?(host) }.flat_map do |host, name|
      added = Object.const_get(MethodDrift.resolve_module(name))
      # Some are added only when their feature is configured, such as Cognito.
      next [] unless Object.const_get(host).ancestors.include?(added)

      (added.instance_methods(false) + added.private_instance_methods(false)).filter_map do |method_name|
        # The gem's version, from the bottom of what is prepended or included.
        method = Object.const_get(host).instance_method(method_name)
        method = method.super_method until method.nil? || method.owner == added
        next unless method && RubyVM::InstructionSequence.of(method)&.disasm&.include?("invokesuper")

        "#{host}##{method_name} (#{added})" unless method.super_method
      end
    end

    expect(lost).to be_empty
  end

  # `bin/rails newsmast_mastodon:install` copies the engine's Chewy indexes
  # into the host's app/chewy, renamed to the upstream top-level classes.
  let(:chewy_index_files) do
    {
      "AccountsIndex" => "accounts_index.rb",
      "StatusesIndex" => "statuses_index.rb",
      "PublicStatusesIndex" => "public_statuses_index.rb"
    }
  end

  it "loads the host Chewy index classes from the files installed by the engine" do
    require_host!

    chewy_index_files.each do |class_name, file|
      installed = Rails.root.join("app/chewy", file)
      engine_source = File.read(NewsmastMastodon::Engine.root.join("app/chewy/newsmast_mastodon", file))
      expected = engine_source.gsub(/class\s+NewsmastMastodon::(\w+Index)\s+</, 'class \\1 <')

      expect(File.read(installed)).to eq(expected), "#{installed} is not the installed engine index; run newsmast_mastodon:install"
      index_class = Object.const_get(class_name)
      expect(index_class).to be < Chewy::Index
      expect(Object.const_source_location(class_name).first).to eq(installed.to_s)
    end
  end

  it "keeps the upstream Chewy index names so existing indexes are reused" do
    require_host!

    expect(AccountsIndex.base_name).to eq("accounts")
    expect(StatusesIndex.base_name).to eq("statuses")
    expect(PublicStatusesIndex.base_name).to eq("public_statuses")
  end
end
