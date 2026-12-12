# frozen_string_literal: true

module NewsmastMastodon
  # Shared helpers for the migrations that prepare the database for Mastodon's
  # AddUniqueIndexOnAccountsUri (20260720104058). Meant to be included in an
  # ActiveRecord::Migration; SQL helpers are delegated to its connection.
  module AccountUriDeduplication
    STOCK_MIGRATION_VERSION = "20260720104058"
    INDEX_NAME = "index_accounts_on_uri"
    BLOCKING_DELETE_TYPES = %w[a r].freeze # NO ACTION, RESTRICT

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

    # [[kept_account_id, [duplicate_account_id, ...]], ...] using the same
    # ordering as AddUniqueIndexOnAccountsUri#deduplicate_accounts!: the last
    # account is the one kept.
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

    # Single-column, same-schema foreign keys to `table` that would block
    # deleting a row of it: [[source_table, column], ...]
    def blocking_references_to(table)
      select_rows(<<~SQL.squish).map { |source, column| [ source.to_s, column.to_s ] }
        SELECT DISTINCT src.relname, att.attname
        FROM pg_constraint con
        JOIN pg_class src ON src.oid = con.conrelid
        JOIN pg_attribute att ON att.attrelid = con.conrelid AND att.attnum = con.conkey[1]
        WHERE con.contype = 'f'
          AND con.confrelid = #{quote(table)}::regclass
          AND array_length(con.conkey, 1) = 1
          AND con.confdeltype IN (#{BLOCKING_DELETE_TYPES.map { |t| quote(t) }.join(", ")})
          AND src.relnamespace = (SELECT relnamespace FROM pg_class WHERE oid = #{quote(table)}::regclass)
        ORDER BY 1, 2
      SQL
    end

    def reassign_blocking_account_references!
      references = blocking_account_references
      return if references.empty?

      duplicate_groups.each do |reference_id, duplicate_ids|
        references.each do |table, column|
          duplicate_ids.each { |duplicate_id| reassign!(table, column, duplicate_id, reference_id) }
        end
      end
    end

    # Blocking foreign keys to accounts that the stock migration doesn't reassign.
    def blocking_account_references
      blocking_references_to("accounts").reject { |ref| excluded_reference?(ref) }
    end

    def excluded_reference?(reference)
      reference.first == "accounts" || STOCK_MERGED_COLUMNS.include?(reference)
    end

    # Points rows of table.column from from_id to to_id. Rows that would
    # violate a unique constraint (the target already has an equivalent row)
    # are deleted instead.
    def reassign!(table, column, from_id, to_id)
      table_sql = quote_table_name(table)
      column_sql = quote_column_name(column)

      begin
        connection.transaction(requires_new: true) do
          execute "UPDATE #{table_sql} SET #{column_sql} = #{Integer(to_id)} WHERE #{column_sql} = #{Integer(from_id)}"
        end
      rescue ActiveRecord::RecordNotUnique
        select_values("SELECT ctid::text FROM #{table_sql} WHERE #{column_sql} = #{Integer(from_id)}").each do |ctid|
          row = "ctid = #{quote(ctid)}::tid AND #{column_sql} = #{Integer(from_id)}"
          begin
            connection.transaction(requires_new: true) do
              execute "UPDATE #{table_sql} SET #{column_sql} = #{Integer(to_id)} WHERE #{row}"
            end
          rescue ActiveRecord::RecordNotUnique
            execute "DELETE FROM #{table_sql} WHERE #{row}"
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
end
