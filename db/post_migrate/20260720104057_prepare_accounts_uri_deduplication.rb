# frozen_string_literal: true

# Runs right before Mastodon's AddUniqueIndexOnAccountsUri (20260720104058),
# which merges accounts sharing a `uri` and then destroys the extras. That
# migration only reassigns rows in tables stock Mastodon knows about, so any
# other table with a NO ACTION/RESTRICT foreign key to accounts (e.g.
# mammoth_notification_tokens) makes the destroy fail. Because that failure is
# raised from inside its `rescue`, it also leaves an INVALID
# index_accounts_on_uri behind, and the next attempt fails with
# "relation already exists".
#
# This migration:
#   1. drops a leftover INVALID index_accounts_on_uri (a valid one is never touched);
#   2. reassigns rows in blocking, non-stock foreign keys from each duplicate
#      account to the account the stock migration keeps (rows that would
#      violate a unique constraint are deleted instead);
#   3. if mammoth_notification_tokens exists, makes its foreign key to accounts
#      ON DELETE CASCADE.
#
# Every step is a no-op when there is nothing to fix, so instances without
# duplicates or without those tables are unaffected.
class PrepareAccountsUriDeduplication < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  STOCK_MIGRATION_VERSION = "20260720104058"
  INDEX_NAME = "index_accounts_on_uri"
  MAMMOTH_TABLE = "mammoth_notification_tokens"

  # Foreign keys AddUniqueIndexOnAccountsUri#merge_accounts! already reassigns.
  STOCK_MERGED_COLUMNS = {
    "account_id" => %w[
      statuses status_pins media_attachments polls reports tombstones favourites
      follows follow_requests blocks mutes account_moderation_notes account_pins
      account_stats list_accounts poll_votes mentions account_deletion_requests
      account_notes follow_recommendation_suppressions appeals tag_follows quotes
      collections collection_items
    ],
    "from_account_id" => %w[notifications notification_permissions notification_requests],
    "target_account_id" => %w[follows follow_requests blocks mutes account_moderation_notes account_pins account_notes],
    "reference_account_id" => %w[canonical_email_blocks],
    "local_account_id" => %w[severed_relationships],
    "remote_account_id" => %w[severed_relationships],
    "quoted_account_id" => %w[quotes]
  }.flat_map { |column, tables| tables.map { |table| [ table, column ] } }.to_set.freeze

  def up
    return unless applicable?

    safely do
      drop_invalid_uri_index!
      reassign_blocking_references!
      cascade_mammoth_notification_tokens!
    end
  end

  def down; end

  private

  def applicable?
    connection.adapter_name.match?(/postg/i) &&
      table_exists?(:accounts) &&
      column_exists?(:accounts, :uri) &&
      stock_migration_pending?
  end

  def stock_migration_pending?
    return false if connection.pool.schema_migration.versions.include?(STOCK_MIGRATION_VERSION)

    migration_directories.any? { |dir| Dir.glob(File.join(dir, "#{STOCK_MIGRATION_VERSION}_*.rb")).any? }
  end

  def migration_directories
    dirs = Array(ActiveRecord::Migrator.migrations_paths) + Array(ActiveRecord::Tasks::DatabaseTasks.migrations_paths)
    dirs += Rails.application.config.paths["db/migrate"].to_a
    dirs.map { |dir| File.expand_path(dir.to_s, Rails.root.to_s) }.uniq
  end

  def drop_invalid_uri_index!
    valid = select_value(<<~SQL.squish)
      SELECT i.indisvalid
      FROM pg_index i
      JOIN pg_class c ON c.oid = i.indexrelid
      WHERE c.relname = #{quote(INDEX_NAME)}
        AND i.indrelid = 'accounts'::regclass
    SQL
    return if valid.nil? || boolean(valid)

    say_with_time "Dropping leftover INVALID #{INDEX_NAME}" do
      execute "DROP INDEX CONCURRENTLY IF EXISTS #{quote_table_name(INDEX_NAME)}"
    end
  end

  def reassign_blocking_references!
    references = blocking_references
    return if references.empty?

    duplicate_groups.each do |reference_id, duplicate_ids|
      references.each do |table, column|
        duplicate_ids.each { |duplicate_id| reassign!(table, column, duplicate_id, reference_id) }
      end
    end
  end

  # Single-column foreign keys to accounts that would block deleting an
  # account and that the stock migration doesn't reassign.
  def blocking_references
    rows = select_rows(<<~SQL.squish)
      SELECT DISTINCT src.relname, att.attname
      FROM pg_constraint con
      JOIN pg_class src ON src.oid = con.conrelid
      JOIN pg_attribute att ON att.attrelid = con.conrelid AND att.attnum = con.conkey[1]
      WHERE con.contype = 'f'
        AND con.confrelid = 'accounts'::regclass
        AND array_length(con.conkey, 1) = 1
        AND con.confdeltype IN ('a', 'r')
        AND src.relnamespace = (SELECT relnamespace FROM pg_class WHERE oid = 'accounts'::regclass)
      ORDER BY 1, 2
    SQL

    rows.map { |table, column| [ table.to_s, column.to_s ] }.reject { |ref| excluded_reference?(ref) }
  end

  def excluded_reference?(reference)
    reference.first == "accounts" || STOCK_MERGED_COLUMNS.include?(reference)
  end

  # Same ordering as AddUniqueIndexOnAccountsUri#deduplicate_accounts!: the
  # last account is the one kept.
  def duplicate_groups
    uris = select_values("SELECT uri FROM accounts WHERE uri IS NOT NULL GROUP BY uri HAVING count(*) > 1")

    uris.map do |uri|
      ids = select_values(<<~SQL.squish).map { |id| Integer(id) }
        SELECT id FROM accounts
        WHERE uri = #{quote(uri)}
        ORDER BY COALESCE(last_webfingered_at, 'epoch'::date), created_at, id
      SQL
      reference_id = ids.pop
      [ reference_id, ids ]
    end
  end

  def reassign!(table, column, from_id, to_id)
    table_sql = quote_table_name(table)
    column_sql = quote_column_name(column)

    begin
      connection.transaction(requires_new: true) do
        execute "UPDATE #{table_sql} SET #{column_sql} = #{to_id} WHERE #{column_sql} = #{from_id}"
      end
    rescue ActiveRecord::RecordNotUnique
      # Some rows collide with rows the kept account already has; move them
      # one by one and drop the ones that can't be moved.
      select_values("SELECT ctid::text FROM #{table_sql} WHERE #{column_sql} = #{from_id}").each do |ctid|
        row = "ctid = #{quote(ctid)}::tid AND #{column_sql} = #{from_id}"
        begin
          connection.transaction(requires_new: true) do
            execute "UPDATE #{table_sql} SET #{column_sql} = #{to_id} WHERE #{row}"
          end
        rescue ActiveRecord::RecordNotUnique
          execute "DELETE FROM #{table_sql} WHERE #{row}"
        end
      end
    end
  end

  def cascade_mammoth_notification_tokens!
    return unless table_exists?(MAMMOTH_TABLE)

    constraints = select_rows(<<~SQL.squish).map { |name, column, delete_type, validated| [ name, column, delete_type.to_s, boolean(validated) ] }
      SELECT con.conname, att.attname, con.confdeltype, con.convalidated
      FROM pg_constraint con
      JOIN pg_attribute att ON att.attrelid = con.conrelid AND att.attnum = con.conkey[1]
      WHERE con.contype = 'f'
        AND con.conrelid = #{quote(MAMMOTH_TABLE)}::regclass
        AND con.confrelid = 'accounts'::regclass
        AND array_length(con.conkey, 1) = 1
    SQL

    constraints.group_by { |_, column, _, _| column }.each do |column, fks|
      non_cascading = fks.reject { |_, _, delete_type, _| delete_type == "c" }
      next if non_cascading.empty?

      say_with_time "Making #{MAMMOTH_TABLE}.#{column} foreign key ON DELETE CASCADE" do
        table_sql = quote_table_name(MAMMOTH_TABLE)

        if fks.none? { |_, _, delete_type, _| delete_type == "c" }
          name = "fk_#{MAMMOTH_TABLE}_#{column}_cascade"[0, 63]
          execute <<~SQL.squish
            ALTER TABLE #{table_sql}
            ADD CONSTRAINT #{quote_column_name(name)}
            FOREIGN KEY (#{quote_column_name(column)}) REFERENCES accounts (id)
            ON DELETE CASCADE NOT VALID
          SQL
          # Only validate if the old key was validated, so pre-existing
          # orphans can't make this migration fail.
          if non_cascading.all? { |_, _, _, validated| validated }
            execute "ALTER TABLE #{table_sql} VALIDATE CONSTRAINT #{quote_column_name(name)}"
          end
        end

        non_cascading.each do |name, _, _, _|
          execute "ALTER TABLE #{table_sql} DROP CONSTRAINT #{quote_column_name(name)}"
        end
      end
    end
  end

  def boolean(value)
    ActiveModel::Type::Boolean.new.cast(value)
  end

  def safely(&block)
    respond_to?(:safety_assured, true) ? safety_assured(&block) : yield
  end
end
