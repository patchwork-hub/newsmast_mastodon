# frozen_string_literal: true

require "rails_helper"
require "tmpdir"
require File.join(NEWSMAST_GEM_ROOT, "db/migrate/20260728145402_ensure_materialized_view_ownership")

RSpec.describe EnsureMaterializedViewOwnership, :no_database_cleaner do
  let(:spec_schema) { "newsmast_mv_owner_spec" }
  let(:owner_role) { "newsmast_mv_spec_owner" }
  let(:migrator_role) { "newsmast_mv_spec_migrator" }

  def connection = ActiveRecord::Base.lease_connection

  def owner_of(relation)
    connection.select_value("SELECT pg_get_userbyid(relowner) FROM pg_class WHERE oid = to_regclass('#{relation}')")
  end

  def drop_roles!
    [ migrator_role, owner_role ].each do |role|
      next unless connection.select_value("SELECT 1 FROM pg_roles WHERE rolname = '#{role}'")

      connection.execute("DROP OWNED BY #{role} CASCADE")
      connection.execute("DROP ROLE #{role}")
    end
  end

  # Runs the migration as the non-superuser migrator role, like a production
  # deployment whose database role isn't the views' owner.
  def migrate_as_migrator!(stock_migrations_ran: false)
    migration = described_class.new
    allow(migration).to receive(:migration_directories).and_return([ @stock_dir ])
    # A host test database built from Mastodon's schema.rb records the stock
    # migrations as already run, which turns this migration into a no-op. Show
    # it a schema_migrations table where they are still pending, like on an
    # instance that is being upgraded.
    allow_any_instance_of(ActiveRecord::SchemaMigration).to receive(:versions)
      .and_return(stock_migrations_ran ? NewsmastMastodon::MaterializedViewOwnership::STOCK_MIGRATION_VERSIONS : [])
    connection.execute("SET ROLE #{migrator_role}")
    migration.migrate(:up)
  ensure
    connection.execute("RESET ROLE")
  end

  def rename_index_as_migrator!
    connection.execute("SET ROLE #{migrator_role}")
    connection.execute("ALTER INDEX index_account_summaries_on_account_id RENAME TO tmp_index_account_summaries_on_account_id")
  ensure
    connection.execute("RESET ROLE")
  end

  around do |example|
    skip "requires PostgreSQL" unless connection.adapter_name.match?(/postg/i)
    unless connection.select_value("SELECT rolsuper OR rolcreaterole FROM pg_roles WHERE rolname = current_user")
      skip "requires a role that can create roles"
    end

    search_path_was = connection.schema_search_path
    verbose_was = ActiveRecord::Migration.verbose
    Dir.mktmpdir do |dir|
      FileUtils.touch(File.join(dir, "20260728145403_update_account_summaries_to_version_3.rb"))
      @stock_dir = dir

      connection.execute("DROP SCHEMA IF EXISTS #{spec_schema} CASCADE")
      drop_roles!
      connection.execute("CREATE ROLE #{owner_role} NOLOGIN")
      connection.execute("CREATE ROLE #{migrator_role} NOLOGIN NOSUPERUSER")
      connection.execute("CREATE SCHEMA #{spec_schema} AUTHORIZATION #{migrator_role}")
      connection.execute("GRANT CREATE, USAGE ON SCHEMA #{spec_schema} TO #{owner_role}")
      connection.execute("GRANT USAGE ON SCHEMA public TO #{migrator_role}")
      connection.execute("GRANT SELECT ON ALL TABLES IN SCHEMA public TO #{migrator_role}")
      connection.schema_search_path = "#{spec_schema}, #{search_path_was}"

      connection.execute(<<~SQL)
        CREATE TABLE accounts (id bigint PRIMARY KEY);
        ALTER TABLE accounts OWNER TO #{migrator_role};
        GRANT SELECT ON accounts TO #{owner_role};
        CREATE MATERIALIZED VIEW account_summaries AS SELECT id AS account_id FROM accounts;
        CREATE UNIQUE INDEX index_account_summaries_on_account_id ON account_summaries (account_id);
        CREATE MATERIALIZED VIEW global_follow_recommendations AS SELECT id AS account_id FROM accounts;
        CREATE MATERIALIZED VIEW instances AS SELECT id AS domain FROM accounts;
        GRANT SELECT ON account_summaries TO PUBLIC;
        ALTER MATERIALIZED VIEW account_summaries OWNER TO #{owner_role};
        ALTER MATERIALIZED VIEW global_follow_recommendations OWNER TO #{owner_role};
        ALTER MATERIALIZED VIEW instances OWNER TO #{owner_role};
      SQL
      ActiveRecord::Migration.verbose = false

      example.run
    ensure
      ActiveRecord::Migration.verbose = verbose_was
      connection.execute("RESET ROLE")
      connection.schema_search_path = search_path_was
      connection.execute("DROP SCHEMA IF EXISTS #{spec_schema} CASCADE")
      drop_roles!
      connection.schema_cache.clear!
    end
  end

  it "reproduces the production failure without the migration" do
    expect { rename_index_as_migrator! }.to raise_error(ActiveRecord::StatementInvalid, /must be owner of index/)
  end

  context "when the migration role is a member of the owner role" do
    before { connection.execute("GRANT #{owner_role} TO #{migrator_role}") }

    it "makes the migration role the owner so the stock migration can rename the index" do
      migrate_as_migrator!

      expect(owner_of("account_summaries")).to eq(migrator_role)
      expect(owner_of("global_follow_recommendations")).to eq(migrator_role)
      expect(owner_of("instances")).to eq(migrator_role)
      expect(connection.select_value("SELECT has_table_privilege('public', 'account_summaries', 'SELECT')")).to be(true)

      connection.execute("REVOKE #{owner_role} FROM #{migrator_role}")
      expect { rename_index_as_migrator! }.not_to raise_error
    end
  end

  context "when the migration role can't take ownership" do
    it "fails with the statements a superuser has to run and changes nothing" do
      expect { migrate_as_migrator! }.to raise_error(
        NewsmastMastodon::MaterializedViewOwnership::OwnershipError,
        /ALTER MATERIALIZED VIEW #{spec_schema}\.account_summaries OWNER TO #{migrator_role};\n.*ALTER MATERIALIZED VIEW #{spec_schema}\.global_follow_recommendations OWNER TO #{migrator_role};\n.*ALTER MATERIALIZED VIEW #{spec_schema}\.instances OWNER TO #{migrator_role};/m
      )

      expect(owner_of("account_summaries")).to eq(owner_role)
      expect(owner_of("global_follow_recommendations")).to eq(owner_role)
      expect(owner_of("instances")).to eq(owner_role)
    end

    it "only lists the views it can't take over" do
      connection.execute("ALTER MATERIALIZED VIEW global_follow_recommendations OWNER TO #{migrator_role}")

      expect { migrate_as_migrator! }.to raise_error(
        NewsmastMastodon::MaterializedViewOwnership::OwnershipError,
        satisfy { |message| message.include?("account_summaries OWNER TO") && !message.include?("global_follow_recommendations OWNER TO") }
      )
    end

    it "does nothing once the stock migrations have run" do
      expect { migrate_as_migrator!(stock_migrations_ran: true) }.not_to raise_error
      expect(owner_of("account_summaries")).to eq(owner_role)
    end

    it "does nothing when the views are already regular tables" do
      connection.execute(<<~SQL)
        DROP MATERIALIZED VIEW account_summaries;
        DROP MATERIALIZED VIEW global_follow_recommendations;
        DROP MATERIALIZED VIEW instances;
        CREATE TABLE account_summaries (account_id bigint);
        CREATE TABLE global_follow_recommendations (account_id bigint);
        CREATE TABLE instances (domain bigint);
        ALTER TABLE account_summaries OWNER TO #{owner_role};
        ALTER TABLE global_follow_recommendations OWNER TO #{owner_role};
        ALTER TABLE instances OWNER TO #{owner_role};
      SQL

      expect { migrate_as_migrator! }.not_to raise_error
      expect(owner_of("account_summaries")).to eq(owner_role)
    end
  end

  it "does nothing when the migration role already owns the views" do
    connection.execute("ALTER MATERIALIZED VIEW account_summaries OWNER TO #{migrator_role}")
    connection.execute("ALTER MATERIALIZED VIEW global_follow_recommendations OWNER TO #{migrator_role}")
    connection.execute("ALTER MATERIALIZED VIEW instances OWNER TO #{migrator_role}")

    expect { migrate_as_migrator! }.not_to raise_error
  end
end
