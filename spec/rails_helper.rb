# frozen_string_literal: true

require "spec_helper"

ENV["RAILS_ENV"] ||= "test"

# Support two boot modes:
#
#   1. Standalone (gem's own Gemfile / dummy app) — default when running
#      `bundle exec rspec` from the gem root.  Loads the minimal dummy Rails app
#      and uses host-app stubs so specs can at least load.
#
#   2. Host-app mode (Mastodon's Gemfile) — triggered when BUNDLE_GEMFILE
#      points to a path containing "mastodon" (or MASTODON_ROOT is set).
#      Boots Mastodon's full Rails environment so DB, autoloading, and all
#      Mastodon constants are available.

unless defined?(MASTODON_ROOT)
  MASTODON_ROOT = ENV.fetch("MASTODON_ROOT") do
    gemfile = ENV["BUNDLE_GEMFILE"].to_s
    gemfile_dir = File.dirname(gemfile)
    # Only treat as host mode when the Gemfile lives directly inside a directory
    # named "mastodon" (e.g. /workspaces/mastodon/Gemfile).
    # This avoids false-positives for our own gem path (.../newsmast_mastodon/Gemfile).
    gemfile_dir if File.basename(gemfile) == "Gemfile" && File.basename(gemfile_dir) == "mastodon"
  end
end

# In host mode the host's Gemfile must list this gem (CI points it at this
# checkout with `path:`), and the host's `Bundler.require` loads it. Don't
# require it here first: lib/newsmast_mastodon.rb only loads the engine when
# Rails::Engine is already defined, so loading it before Rails would skip the
# engine (and every concern and override it installs) for the whole run.

host_environment_loaded = false
host_environment_path = File.join(MASTODON_ROOT.to_s, "config", "environment.rb")
strict_host_boot = ENV["NEWSMAST_STRICT_HOST_BOOT"] == "1"

if defined?(Rails) && Rails.application && Rails.application.initialized?
  # Already booted (e.g. nested require); nothing to do.
  host_environment_loaded = !MASTODON_ROOT.to_s.empty?
elsif !MASTODON_ROOT.to_s.empty? && File.exist?(host_environment_path)
  begin
    require host_environment_path
    unless defined?(NewsmastMastodon::Engine)
      raise "newsmast_mastodon's engine is not loaded. Add it to the host Gemfile, e.g. " \
            "gem \"newsmast_mastodon\", path: \"#{File.expand_path("..", __dir__)}\""
    end
    host_environment_loaded = true
  rescue Exception => e
    raise if e.is_a?(SystemExit) || e.is_a?(SignalException) || e.is_a?(NoMemoryError)
    raise if strict_host_boot

    warn "[newsmast_mastodon/spec] Host boot failed at #{host_environment_path}: #{e.class}: #{e.message}"
    warn "[newsmast_mastodon/spec] Falling back to dummy Rails environment."
    require File.expand_path("dummy/config/environment", __dir__)
  end
elsif !MASTODON_ROOT.to_s.empty? && strict_host_boot
  abort("[newsmast_mastodon/spec] Strict host boot is enabled, but host environment file was not found: #{host_environment_path}")
else
  require File.expand_path("dummy/config/environment", __dir__)
end

abort("The Rails environment is running in production mode!") if Rails.env.production?

NEWSMAST_GEM_ROOT = File.expand_path("..", __dir__) unless defined?(NEWSMAST_GEM_ROOT)
HOST_ENVIRONMENT_LOADED = host_environment_loaded unless defined?(HOST_ENVIRONMENT_LOADED)

# Records which environment actually booted, so script/ci/check_spec_results.rb
# can tell a host run from one that fell back to the dummy app. Written before
# the standalone stubs below define Mastodon constants.
if (spec_identity_path = ENV["NEWSMAST_SPEC_IDENTITY_PATH"].to_s) != "" && !defined?(NEWSMAST_SPEC_IDENTITY_WRITTEN)
  require "fileutils"
  require "json"
  require_relative "../script/ci/revisions"
  FileUtils.mkdir_p(File.dirname(spec_identity_path))
  File.write(spec_identity_path, JSON.pretty_generate(
    "schema_version" => 1,
    "mode" => HOST_ENVIRONMENT_LOADED ? "host" : "standalone",
    "host_environment_loaded" => HOST_ENVIRONMENT_LOADED,
    "strict_host_boot" => strict_host_boot,
    "engine_loaded" => defined?(NewsmastMastodon::Engine) ? true : false,
    "gem_version" => (NewsmastMastodon::VERSION if defined?(NewsmastMastodon::VERSION)),
    "mastodon_version" => (Mastodon::Version.to_s if HOST_ENVIRONMENT_LOADED && defined?(Mastodon::Version)),
    "rails_version" => Rails.version,
    "ruby_version" => RUBY_VERSION,
    **Revisions.commits(gem: NEWSMAST_GEM_ROOT, host: (Rails.root if HOST_ENVIRONMENT_LOADED))
  ))
  NEWSMAST_SPEC_IDENTITY_WRITTEN = true

  # What this gem adds to the booted Mastodon, for script/ci/feature_report.rb,
  # which reports a missing inventory. Before the first example, because specs
  # add modules to classes of their own.
  if HOST_ENVIRONMENT_LOADED
    require_relative "../script/ci/feature_inventory"
    RSpec.configure do |config|
      config.before(:suite) do
        File.write(File.join(File.dirname(spec_identity_path), "inventory.json"), JSON.pretty_generate(FeatureInventory.from_host))
      rescue StandardError => e
        warn "[newsmast_mastodon/spec] No inventory of the host: #{e.class}: #{e.message}"
      end
    end
  end
end

def standalone_sqlite_test_mode?
  !HOST_ENVIRONMENT_LOADED && ENV["DATABASE_URL"].blank? && ENV["DATABASE_HOST"].blank? && ENV["DATABASE_ADAPTER"].blank?
end

def bootstrap_standalone_test_database!
  sqlite_database = File.expand_path("dummy/db/test.sqlite3", __dir__)
  File.delete(sqlite_database) if File.exist?(sqlite_database)

  sqlite_config = {
    adapter: "sqlite3",
    database: sqlite_database
  }

  ActiveRecord::Base.configurations = {
    Rails.env => sqlite_config.stringify_keys
  }
  ActiveRecord::Base.establish_connection(sqlite_config)

  return if ActiveRecord::Base.connection.data_source_exists?("server_settings")

  ActiveRecord::Schema.verbose = false
  ActiveRecord::Schema.define do
    create_table :server_settings, force: true do |t|
      t.string :key
      t.string :name
      t.string :optional_value
      t.boolean :value
      t.integer :position
      t.bigint :parent_id
      t.datetime :deleted_at
      t.timestamps null: false
    end
  end
end

bootstrap_standalone_test_database! if standalone_sqlite_test_mode?

require "rspec/rails"

# factory_bot_rails is in the gem's own bundle; the Mastodon host bundle uses
# Fabrication instead — skip gracefully if neither factory_bot variant is present.
begin
  require "factory_bot_rails"
rescue LoadError
  begin
    require "factory_bot"
  rescue LoadError
    # Running under Mastodon host bundle which uses Fabrication; no factory_bot.
  end
end

require "shoulda/matchers"
require "database_cleaner/active_record"

# Load host-app stubs only in standalone mode (when Mastodon classes are absent).
require File.expand_path("support/mastodon_stubs", __dir__) unless HOST_ENVIRONMENT_LOADED

require "webmock/rspec"

begin
  require "vcr"
rescue LoadError
  # vcr not available in the Mastodon host bundle; VCR.configure is skipped below.
end

require "faker"

# Ensure any pending migrations from the engine are run against the current DB.
unless standalone_sqlite_test_mode?
  begin
    ActiveRecord::Migration.maintain_test_schema!
  rescue ActiveRecord::PendingMigrationError => e
    warn e.to_s.strip
  rescue ActiveRecord::NoDatabaseError, ActiveRecord::ConnectionNotEstablished
    # Dummy DB may not exist yet; pending specs can still load.
  end
end

# Load all support files (shared contexts, shared examples, helpers).
Dir[File.join(NEWSMAST_GEM_ROOT, "spec/support/**/*.rb")].each { |f| require f }

Shoulda::Matchers.configure do |config|
  config.integrate do |with|
    with.test_framework :rspec
    with.library :rails
  end
end

if defined?(VCR)
  VCR.configure do |config|
    config.cassette_library_dir = "spec/fixtures/vcr_cassettes"
    config.hook_into :webmock
    config.configure_rspec_metadata!
    config.ignore_localhost = true
  end
end

# Opens the connection if needed. The connection is otherwise opened lazily by
# the first query, so checking `connected?` alone skips cleaning for the first
# example and its rows leak into later examples on Postgres.
def database_available?
  ActiveRecord::Base.lease_connection
  true
rescue ActiveRecord::NoDatabaseError, ActiveRecord::ConnectionNotEstablished
  false
end

RSpec.configure do |config|
  config.fixture_paths = [ File.join(NEWSMAST_GEM_ROOT, "spec/fixtures") ]
  config.use_transactional_fixtures = false
  config.infer_spec_type_from_file_location!
  config.filter_rails_from_backtrace!

  config.include FactoryBot::Syntax::Methods if defined?(FactoryBot)

  # Redis counters outlive transactional database examples. Keep each request
  # example independent while preserving limits across requests in one example.
  config.before(:each, type: :request) do
    next unless HOST_ENVIRONMENT_LOADED

    Object.new.extend(Redisable).with_redis do |redis|
      [ "patchwork:signup:*", "patchwork:reset:handle:*" ].each do |pattern|
        redis.keys(pattern).each { |key| redis.del(key) }
      end
    end
  end

  config.before(:suite) do
    # Like Mastodon's own suite: these specs use the database search, whether or
    # not the host was started with a search server (bin/upgrade does that).
    # Models that were loaded with search on keep their index callbacks, which
    # raise outside a request unless a strategy says what to do.
    if HOST_ENVIRONMENT_LOADED
      Chewy.settings[:enabled] = false
      Chewy.strategy(:bypass)
    end

    DatabaseCleaner.strategy = standalone_sqlite_test_mode? ? :truncation : :transaction
    if ActiveRecord::Base.connected?
      DatabaseCleaner.clean_with(:truncation)
      # The truncation also removes what Mastodon's db/seeds put in the host
      # database (user roles, the instance actor, the web app). Mastodon's
      # specs and fabricators expect it: :moderator_user looks up the
      # "Moderator" role and gets no role at all without it. Each example runs
      # in a transaction, so seeding once here is enough.
      Rails.application.load_seed if HOST_ENVIRONMENT_LOADED
    end
  rescue ActiveRecord::NoDatabaseError, ActiveRecord::ConnectionNotEstablished
    # DB may not exist yet; pending specs can still load.
  end

  # Mastodon caches settings (and more) in Rails.cache, a memory store in the
  # test environment. The database rollback doesn't reach it, so a setting
  # changed in one example (e.g. Setting.registrations_mode = "open") would
  # leak into every later one. Clear it after each example, like Mastodon's
  # own rails_helper.
  config.after do
    Rails.cache.clear if HOST_ENVIRONMENT_LOADED
  end

  # Examples tagged `no_database_cleaner: true` manage their own data, e.g.
  # migrations that need statements which can't run inside a transaction.
  config.around do |example|
    if !example.metadata[:no_database_cleaner] && database_available?
      DatabaseCleaner.cleaning { example.run }
    else
      example.run
    end
  end
end
