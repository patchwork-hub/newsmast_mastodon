# Troubleshooting

## Missing newsmast_mastodon tables or columns

Errors such as `relation "server_settings" does not exist` or
`unknown attribute 'alttext_enabled' for User` mean the gem's migrations are
recorded as run but never ran. Older versions of the gem had this problem when
the database was created from Mastodon's `db/schema.rb` (`db:setup`,
`db:prepare`, `db:schema:load` or `mastodon:setup`) instead of `db:migrate`.

Upgrade the gem, then re-run its migrations. They only create what is missing:

```bash
RAILS_ENV=production bin/rails newsmast_mastodon:repair_migrations
```

## `must be owner of index index_account_summaries_on_account_id`

`db:migrate` fails at Mastodon's `UpdateAccountSummariesToVersion3`
(`20260728145403`) or `ConvertMaterializedViewsToTables` (`20260804081821`)
with `PG::InsufficientPrivilege`. This means the `account_summaries` and
`global_follow_recommendations` materialized views belong to a different
PostgreSQL role than the one running the migrations. Only the owner can rename
or drop their indexes.

The usual cause is a database restored as `postgres` with
`pg_restore --no-owner` (without `--role=<app_role>`), followed by an
ownership fix-up that only covered tables, sequences and views. Materialized
views and their indexes stay owned by `postgres`. Grants such as `GRANT ALL`
don't help, because only the owner can rename or drop them.

The gem's `EnsureMaterializedViewOwnership` migration runs first. It makes the
migration role the owner when it can, which requires the migration role to be a
superuser or a member of the owner role. Otherwise it stops with an
`OwnershipError` that lists the statements to run. To list every object the
migration role doesn't own, run this as that role:

```sql
SELECT c.relname, c.relkind, pg_get_userbyid(c.relowner) AS owner
FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public' AND c.relowner <> (SELECT oid FROM pg_roles WHERE rolname = current_user);
```

Have a database superuser (or the current owner) run, once:

```sql
ALTER MATERIALIZED VIEW public.account_summaries OWNER TO <migration_role>;
ALTER MATERIALIZED VIEW public.global_follow_recommendations OWNER TO <migration_role>;
ALTER MATERIALIZED VIEW public.instances OWNER TO <migration_role>;
```

Then deploy again. No environment variables are needed.

To avoid this on future restores, restore as the app role, or pass it explicitly:

```bash
sudo -u postgres pg_restore --no-owner --role=<migration_role> -d <database> <dump>
```

## Commit fails with GPG signing error

If commit signing is enabled but GPG is not configured correctly, commits can
fail with errors such as `failed to write commit object`.

Use one of the following:

```bash
git commit --no-gpg-sign -m "<message>"
# or disable signing for this repository
git config commit.gpgsign false
```

## Host-integration workflow warnings in editors

Some editors warn about unknown workflow inputs or context keys in
`.github/workflows/ci.yml` for optional host-integration jobs. This is expected
when host-related values are not configured locally.

For manual host integration runs, provide the workflow dispatch inputs defined
in `.github/workflows/ci.yml`.

## `bundle exec rake api:verify` route/doc mismatch on `{{id}}`

If Postman paths use `{{id}}`, route verification should normalize that to
`:id`. Ensure the verifier includes normalization for both explicit id aliases
and bare `id` placeholders.
