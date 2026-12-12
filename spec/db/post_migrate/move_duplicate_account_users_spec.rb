# frozen_string_literal: true

require "rails_helper"
require "tmpdir"
require File.join(NEWSMAST_GEM_ROOT, "db/post_migrate/20260720104056_move_duplicate_account_users")

RSpec.describe MoveDuplicateAccountUsers, :no_database_cleaner do
  let(:spec_schema) { "newsmast_dedup_users_spec" }

  def connection = ActiveRecord::Base.lease_connection
  def rows(sql) = connection.select_rows(sql).map { |row| row.map { |v| v.is_a?(String) && v.match?(/\A\d+\z/) ? v.to_i : v } }

  def create_account(id, uri, webfingered_at: nil)
    connection.execute(<<~SQL)
      INSERT INTO accounts (id, uri, last_webfingered_at, created_at)
      VALUES (#{id}, #{connection.quote(uri)}, #{connection.quote(webfingered_at)}, now())
    SQL
  end

  def create_user(id, account_id, signed_in_at: nil)
    connection.execute("INSERT INTO users (id, account_id, current_sign_in_at) VALUES (#{id}, #{account_id}, #{connection.quote(signed_in_at)})")
  end

  def create_memberships_table
    connection.execute(<<~SQL)
      CREATE TABLE mammoth_communities_users (
        id bigserial PRIMARY KEY,
        user_id bigint NOT NULL REFERENCES users (id),
        community_id bigint NOT NULL,
        UNIQUE (user_id, community_id)
      )
    SQL
  end

  def migrate!(stock_migration_ran: false)
    migration = described_class.new
    allow(migration).to receive(:migration_directories).and_return([ @stock_dir ])
    # A host test database built from Mastodon's schema.rb records the stock
    # migration as already run, which turns this migration into a no-op. Show
    # it a schema_migrations table where the stock migration is still pending,
    # like on an instance that is being upgraded.
    allow_any_instance_of(ActiveRecord::SchemaMigration).to receive(:versions)
      .and_return(stock_migration_ran ? [ described_class::STOCK_MIGRATION_VERSION ] : [])
    migration.migrate(:up)
  end

  around do |example|
    skip "requires PostgreSQL" unless connection.adapter_name.match?(/postg/i)

    search_path_was = connection.schema_search_path
    verbose_was = ActiveRecord::Migration.verbose
    Dir.mktmpdir do |dir|
      FileUtils.touch(File.join(dir, "#{described_class::STOCK_MIGRATION_VERSION}_add_unique_index_on_accounts_uri.rb"))
      @stock_dir = dir

      connection.execute("DROP SCHEMA IF EXISTS #{spec_schema} CASCADE")
      connection.execute("CREATE SCHEMA #{spec_schema}")
      connection.schema_search_path = "#{spec_schema}, #{search_path_was}"
      connection.execute(<<~SQL)
        CREATE TABLE accounts (id bigint PRIMARY KEY, uri varchar, last_webfingered_at timestamp, created_at timestamp NOT NULL);
        CREATE TABLE users (
          id bigint PRIMARY KEY,
          account_id bigint NOT NULL REFERENCES accounts (id) ON DELETE CASCADE,
          current_sign_in_at timestamp
        );
      SQL
      ActiveRecord::Migration.verbose = false

      uri = "https://social.example/users/alice"
      create_account(1, uri)
      create_account(2, uri, webfingered_at: Time.utc(2026, 6, 1)) # kept by the stock migration
      create_account(3, "https://social.example/users/bob")

      example.run
    ensure
      ActiveRecord::Migration.verbose = verbose_was
      connection.schema_search_path = search_path_was
      connection.execute("DROP SCHEMA IF EXISTS #{spec_schema} CASCADE")
      connection.schema_cache.clear!
    end
  end

  context "when users are referenced by a blocking table" do
    before { create_memberships_table }

    it "moves the duplicate's user to the kept account so its login and memberships survive" do
      create_user(10, 1)
      create_user(30, 3)
      connection.execute("INSERT INTO mammoth_communities_users (user_id, community_id) VALUES (10, 1), (10, 2), (30, 1)")

      migrate!

      expect(rows("SELECT id, account_id FROM users ORDER BY id")).to eq([ [ 10, 2 ], [ 30, 3 ] ])
      expect { connection.execute("DELETE FROM accounts WHERE id = 1") }.not_to raise_error
      expect(rows("SELECT user_id, community_id FROM mammoth_communities_users ORDER BY 1, 2"))
        .to eq([ [ 10, 1 ], [ 10, 2 ], [ 30, 1 ] ])
    end

    it "moves blocking rows to the kept account's user when it already has one" do
      create_user(10, 1)
      create_user(20, 2)
      connection.execute("INSERT INTO mammoth_communities_users (user_id, community_id) VALUES (10, 1), (10, 2), (20, 2)")

      migrate!

      expect(rows("SELECT id, account_id FROM users ORDER BY id")).to eq([ [ 10, 1 ], [ 20, 2 ] ])
      expect(rows("SELECT user_id, community_id FROM mammoth_communities_users ORDER BY 1, 2")).to eq([ [ 20, 1 ], [ 20, 2 ] ])
      expect { connection.execute("DELETE FROM accounts WHERE id = 1") }.not_to raise_error
    end
  end

  it "leaves users alone when nothing references them without cascading" do
    create_user(10, 1)

    migrate!

    expect(rows("SELECT id, account_id FROM users")).to eq([ [ 10, 1 ] ])
  end

  it "moves rows in blocking foreign keys to accounts, for databases where 20260720104057 already ran" do
    connection.execute(<<~SQL)
      CREATE TABLE mammoth_community_filter_keywords (id bigserial PRIMARY KEY, account_id bigint REFERENCES accounts (id));
      INSERT INTO mammoth_community_filter_keywords (account_id) VALUES (1), (3);
    SQL

    migrate!

    expect(rows("SELECT account_id FROM mammoth_community_filter_keywords ORDER BY 1")).to eq([ [ 2 ], [ 3 ] ])
  end
end
