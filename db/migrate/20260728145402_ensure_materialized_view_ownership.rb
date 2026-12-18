# frozen_string_literal: true

# Runs right before Mastodon's UpdateAccountSummariesToVersion3 (20260728145403).
#
# That migration and ConvertMaterializedViewsToTables (20260804081821) rename
# and drop indexes of the account_summaries and global_follow_recommendations
# materialized views. PostgreSQL only allows that for the views' owner, so on
# databases where the views belong to another role than the one running the
# migrations they fail in a loop with
# "PG::InsufficientPrivilege: must be owner of index index_account_summaries_on_account_id".
# This happens after a `pg_restore --no-owner` run as `postgres` whose
# ownership fix-up only covered tables. The `instances` materialized view is
# checked too.
#
# When the migration role is a superuser or a member of the owner role, this
# makes it the owner of the views (their indexes follow, grants are kept).
# Otherwise it stops with the exact ALTER ... OWNER TO statements a database
# superuser has to run once. It changes nothing when the owners already match,
# the views don't exist or both stock migrations have already run.
class EnsureMaterializedViewOwnership < ActiveRecord::Migration[8.1]
  include NewsmastMastodon::MaterializedViewOwnership

  def up
    ensure_materialized_view_ownership!
  end

  def down; end
end
