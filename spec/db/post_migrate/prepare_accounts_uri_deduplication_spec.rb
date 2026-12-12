# frozen_string_literal: true

require "rails_helper"
require "tmpdir"
require File.join(NEWSMAST_GEM_ROOT, "db/post_migrate/20260720104057_prepare_accounts_uri_deduplication")

RSpec.describe PrepareAccountsUriDeduplication, :no_database_cleaner do
  # The tables live in their own schema, so this works next to a real Mastodon
  # `accounts` table in host mode.
  let(:spec_schema) { "newsmast_dedup_spec" }

  def connection = ActiveRecord::Base.lease_connection
  def ids(sql) = connection.select_values(sql).map(&:to_i).sort

  def index_validity
    connection.select_value(<<~SQL)
      SELECT i.indisvalid FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid
      WHERE c.relname = 'index_accounts_on_uri' AND i.indrelid = 'accounts'::regclass
    SQL
  end

  def delete_types(table)
    connection.select_values(<<~SQL)
      SELECT confdeltype FROM pg_constraint
      WHERE contype = 'f' AND conrelid = '#{table}'::regclass AND confrelid = 'accounts'::regclass
    SQL
  end

  def create_account(id, uri, webfingered_at: nil)
    connection.execute(<<~SQL)
      INSERT INTO accounts (id, uri, last_webfingered_at, created_at)
      VALUES (#{id}, #{connection.quote(uri)}, #{connection.quote(webfingered_at)}, now())
    SQL
  end

  def create_table_referencing_accounts(name, on_delete: nil, unique: false)
    connection.execute(<<~SQL)
      CREATE TABLE #{name} (
        id bigserial PRIMARY KEY,
        account_id bigint NOT NULL REFERENCES accounts (id) #{"ON DELETE #{on_delete}" if on_delete},
        token varchar
        #{", UNIQUE (account_id, token)" if unique}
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
        CREATE TABLE accounts (
          id bigint PRIMARY KEY,
          uri varchar,
          last_webfingered_at timestamp,
          created_at timestamp NOT NULL
        )
      SQL
      ActiveRecord::Migration.verbose = false

      example.run
    ensure
      ActiveRecord::Migration.verbose = verbose_was
      connection.schema_search_path = search_path_was
      connection.execute("DROP SCHEMA IF EXISTS #{spec_schema} CASCADE")
      connection.schema_cache.clear!
    end
  end

  context "with duplicate account URIs and a blocking mammoth_notification_tokens table" do
    before do
      uri = "https://social.example/users/alice"
      create_account(1, uri)
      create_account(2, uri, webfingered_at: Time.utc(2026, 1, 1))
      create_account(3, uri, webfingered_at: Time.utc(2026, 6, 1)) # kept by the stock migration
      create_account(4, "https://social.example/users/bob")

      create_table_referencing_accounts("mammoth_notification_tokens", unique: true)
      create_table_referencing_accounts("cascading_settings", on_delete: "CASCADE")
      create_table_referencing_accounts("follows") # reassigned by the stock migration itself

      connection.execute(<<~SQL)
        INSERT INTO mammoth_notification_tokens (account_id, token) VALUES
          (1, 'moved'), (2, 'shared'), (3, 'shared'), (4, 'other');
        INSERT INTO cascading_settings (account_id, token) VALUES (1, 'setting');
        INSERT INTO follows (account_id, token) VALUES (1, 'follow');
      SQL
    end

    it "moves blocking rows to the kept account so the duplicates can be deleted" do
      migrate!

      expect(connection.select_rows("SELECT account_id, token FROM mammoth_notification_tokens ORDER BY account_id, token"))
        .to eq([ [ 3, "moved" ], [ 3, "shared" ], [ 4, "other" ] ])
      expect(ids("SELECT account_id FROM cascading_settings")).to eq([ 1 ])
      expect(ids("SELECT account_id FROM follows")).to eq([ 1 ])
      expect(delete_types("mammoth_notification_tokens")).to eq([ "c" ])

      connection.execute("DELETE FROM follows")
      expect { connection.execute("DELETE FROM accounts WHERE id IN (1, 2)") }.not_to raise_error
      expect(ids("SELECT account_id FROM mammoth_notification_tokens")).to eq([ 3, 3, 4 ])
    end

    it "drops a leftover INVALID index_accounts_on_uri" do
      expect { connection.execute("CREATE UNIQUE INDEX CONCURRENTLY index_accounts_on_uri ON accounts (uri)") }
        .to raise_error(ActiveRecord::RecordNotUnique)
      expect(index_validity).to be(false)

      migrate!

      expect(index_validity).to be_nil
    end

    it "does nothing once the stock migration has run" do
      migrate!(stock_migration_ran: true)

      expect(ids("SELECT account_id FROM mammoth_notification_tokens")).to eq([ 1, 2, 3, 4 ])
      expect(delete_types("mammoth_notification_tokens")).to eq([ "a" ])
    end
  end

  context "without a mammoth_notification_tokens table or duplicates" do
    before do
      create_account(1, "https://social.example/users/alice")
      create_table_referencing_accounts("cascading_settings", on_delete: "CASCADE")
      connection.execute("INSERT INTO cascading_settings (account_id) VALUES (1)")
      connection.execute("CREATE UNIQUE INDEX index_accounts_on_uri ON accounts (uri)")
    end

    it "leaves the database unchanged" do
      expect { migrate! }.not_to raise_error

      expect(connection.table_exists?("mammoth_notification_tokens")).to be(false)
      expect(index_validity).to be(true)
      expect(delete_types("cascading_settings")).to eq([ "c" ])
      expect(ids("SELECT account_id FROM cascading_settings")).to eq([ 1 ])
    end
  end
end
