# frozen_string_literal: true

# Runs before Mastodon's AddUniqueIndexOnAccountsUri (20260720104058).
#
# Deleting a duplicate account cascades to its `users` row. On instances with
# extra tables that reference users without ON DELETE CASCADE (e.g. Mammoth's
# mammoth_communities_users), that cascade is blocked and the stock migration
# fails. Those instances also have local logins attached to remote accounts,
# which the stock migration would otherwise delete.
#
# For each duplicate group, when such blocking tables exist:
#   * if the kept account has no user, the most recently signed-in user of the
#     duplicates is moved to it (with everything that hangs off the user);
#   * blocking rows of any other duplicate user are moved to the kept user.
#
# It also repeats the idempotent clean-up steps of 20260720104057 (dropping a
# leftover INVALID index_accounts_on_uri and moving rows in blocking foreign
# keys to accounts), because databases where that migration already ran won't
# run it again.
#
# Stock Mastodon's foreign keys to users all cascade or nullify, so on
# instances without such tables the user step is a no-op.
class MoveDuplicateAccountUsers < ActiveRecord::Migration[8.1]
  include NewsmastMastodon::AccountUriDeduplication

  disable_ddl_transaction!

  def up
    return unless applicable?

    safely do
      drop_invalid_uri_index!
      reassign_blocking_account_references!
      move_duplicate_users!
    end
  end

  def down; end

  private

  def move_duplicate_users!
    return unless table_exists?(:users) && column_exists?(:users, :account_id)

    references = blocking_references_to("users")
    return if references.empty?

    duplicate_groups.each do |kept_account_id, duplicate_account_ids|
      next if duplicate_account_ids.empty?

      duplicate_user_ids = select_values(<<~SQL.squish).map { |id| Integer(id) }
        SELECT id FROM users
        WHERE account_id IN (#{duplicate_account_ids.join(", ")})
        ORDER BY #{"current_sign_in_at DESC NULLS LAST, " if column_exists?(:users, :current_sign_in_at)}id DESC
      SQL
      next if duplicate_user_ids.empty?

      kept_user_id = select_value("SELECT id FROM users WHERE account_id = #{kept_account_id} ORDER BY id LIMIT 1")

      if kept_user_id.nil?
        kept_user_id = duplicate_user_ids.shift
        say "Moving user #{kept_user_id} to account #{kept_account_id}"
        execute "UPDATE users SET account_id = #{kept_account_id} WHERE id = #{kept_user_id}"
      end

      duplicate_user_ids.each do |user_id|
        references.each { |table, column| reassign!(table, column, user_id, kept_user_id) }
      end
    end
  end
end
