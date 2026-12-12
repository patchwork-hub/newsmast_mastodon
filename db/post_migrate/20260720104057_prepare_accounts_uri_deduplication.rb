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
  include NewsmastMastodon::AccountUriDeduplication

  disable_ddl_transaction!

  MAMMOTH_TABLE = "mammoth_notification_tokens"

  def up
    return unless applicable?

    safely do
      drop_invalid_uri_index!
      reassign_blocking_account_references!
      cascade_mammoth_notification_tokens!
    end
  end

  def down; end

  private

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
end
