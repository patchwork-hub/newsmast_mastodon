# frozen_string_literal: true

require "fileutils"
require "tmpdir"
require "action_dispatch"
require "active_support/concern"
require_relative "../../../script/ci/feature_inventory"

RSpec.describe FeatureInventory do
  root = File.expand_path("../../..", __dir__)

  describe ".from_files" do
    around { |example| Dir.mktmpdir { |dir| @dir = dir; example.run } }

    def write(path, text = "")
      FileUtils.mkdir_p(File.dirname(File.join(@dir, path)))
      File.write(File.join(@dir, path), text)
    end

    it "finds services, workers and feature flags, but not the modules added to Mastodon's services" do
      write("app/services/newsmast_mastodon/a_service.rb", 'ENV["ONE_ENABLED"] || ENV.fetch("TWO_DISABLED", nil) || ENV["API_KEY"]')
      write("app/services/newsmast_mastodon/camfed/config.rb")
      write("app/services/newsmast_mastodon/concerns/x_extension.rb", "SOME_ENABLED = 1")
      write("app/services/newsmast_mastodon/overrides/y_extension.rb")
      write("app/workers/newsmast_mastodon/b_worker.rb")
      write("lib/x.rb", "ENV.values_at('ONE_ENABLED')")

      found = described_class.from_files(@dir).transform_values { |entries| entries.map { |entry| entry["name"] } }
      expect(found).to include("services" => %w[a_service camfed/config], "workers" => %w[b_worker], "flags" => %w[ONE_ENABLED TWO_DISABLED])
    end
  end

  it "finds the overrides and installed files of this gem" do
    found = described_class.from_files(root)
    names = found.fetch("overrides").map { |entry| entry["name"] }
    expect(names).to include("Account < NewsmastMastodon::Concerns::AccountConcern", "app/chewy/accounts_index.rb", "app/javascript/mastodon/actions/compose.js")
    expect(found.fetch("flags").map { |entry| entry["name"] }).to include("BRAND_ACCOUNT_OWNERSHIP_ENABLED", "VIDEO_LOCAL_TIMELINE_ENABLED")
  end

  describe ".modules_in" do
    # Constants of files, because a module belongs to the gem by its file.
    before do
      Dir.mktmpdir do |dir|
        @gem = File.realpath(dir)
        path = File.join(@gem, "examples.rb")
        File.write(path, <<~RUBY)
          module InventoryExample
            module Extension
              module ClassMethods; end
            end
            module Helper; end
            module Nested; include Helper; end
            class Parent; include Extension; extend Extension::ClassMethods; end
            class Child < Parent; end
            class Singleton; singleton_class.prepend(Extension); end
            class WithNested; include Nested; end
            class Renamed; include Extension; def self.name = raise("not a name"); end
          end
        RUBY
        require path
      end
    end

    after { Object.send(:remove_const, :InventoryExample) }

    let(:classes) { [ InventoryExample::Parent, InventoryExample::Child, InventoryExample::Singleton ] }

    it "finds the class that got a module, not its subclasses, and singleton classes" do
      expect(described_class.modules_in(classes, @gem)).to eq([
        { "name" => "InventoryExample::Parent < InventoryExample::Extension" },
        { "name" => "InventoryExample::Singleton.singleton_class < InventoryExample::Extension" }
      ])
    end

    it "copes with a class that has another method called name" do
      expect(described_class.modules_in([ InventoryExample::Renamed ], @gem)).to eq([ { "name" => "InventoryExample::Renamed < InventoryExample::Extension" } ])
    end

    it "leaves out a module that another one brings along" do
      expect(described_class.modules_in([ InventoryExample::WithNested ], @gem)).to eq([ { "name" => "InventoryExample::WithNested < InventoryExample::Nested" } ])
    end

    it "says which declared modules are in effect" do
      late = Module.new { extend ActiveSupport::Concern }
      InventoryExample.const_set(:Late, late)
      host = Module.new { extend ActiveSupport::Concern }
      InventoryExample.const_set(:HostConcern, host)
      host.prepend(late) # Rails only notes this for classes that include it later.

      hooks = [ %w[InventoryExample::Child InventoryExample::Extension], %w[InventoryExample::HostConcern InventoryExample::Late], %w[InventoryExample::Gone InventoryExample::Extension] ]
      expect(described_class.declared(hooks)).to eq([
        { "name" => "InventoryExample::Child < InventoryExample::Extension", "state" => "applied" },
        { "name" => "InventoryExample::HostConcern < InventoryExample::Late", "state" => "not_applied" },
        { "name" => "InventoryExample::Gone < InventoryExample::Extension", "state" => "no_class" }
      ])
    end

    it "leaves out modules that aren't from the gem's files" do
      expect(described_class.modules_in(classes, "/elsewhere")).to be_empty
    end
  end

  describe ".routes_of" do
    def routes(&) = ActionDispatch::Routing::RouteSet.new.tap { |set| set.draw(&) }

    it "names the engine's routes, and the route of Mastodon that would have answered instead" do
      engine = routes do
        get "/api/v1/accounts/settings", to: "newsmast_mastodon/api/v1/accounts/settings#show"
        post "/api/v1/things", to: "newsmast_mastodon/api/v1/things#create"
      end
      host = routes do
        get "/api/v1/accounts/:id", to: "api/v1/accounts#show"
        match "*unmatched_route", via: :all, to: "application#raise_not_found"
      end

      expect(described_class.routes_of(engine, host)).to eq([
        { "name" => "accounts/settings#show", "route" => "GET /api/v1/accounts/settings", "replaces" => "api/v1/accounts#show" },
        { "name" => "things#create", "route" => "POST /api/v1/things" }
      ])
    end
  end
end
