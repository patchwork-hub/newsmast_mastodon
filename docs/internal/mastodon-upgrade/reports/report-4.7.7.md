# Mastodon 4.7.6 to 4.7.7 upgrade report

**Status: development; host integration, security tests and release gates are
not yet verified. No release or deployment has been performed.**

## Intake

```text
FROM_VERSION:    4.7.6
TO_VERSION:      4.7.7
TARGET_TAG:      v4.7.7
TARGET_COMMIT:   9ba2d5bba7c5bc09846951e4d0423a74fb7eecb2
GEM_BASE_BRANCH: mastodon-4.7.6
GEM_DEV_BRANCH:  mastodon-4.7.7
GEM_VERSION:     4.7.7.0 (unreleased)
UPGRADE_BRANCH:  patchwork-mastodon-4.7.7 (local)
```

The previous [4.7.6 report](./report-4.7.6.md) has unchecked validation gates.
RubyGems listed `4.6.5.1` as the available release when checked; no matching
`v4.7.6*` or `v4.7.7*` tags were returned from the configured gem origin.
Confirm the actual distribution and previous release status before release.

## Upstream change analysis

- [Official release notes](https://github.com/mastodon/mastodon/releases/tag/v4.7.7)
  and [critical GHSA-5j82-r5fw-73xp](https://github.com/mastodon/mastodon/security/advisories/GHSA-5j82-r5fw-73xp):
  LD-signature verification forgery is fixed in the host, not by a gem version
  bump. The host must actually run 4.7.7.
- The tag diff contains 18 changed files, no `db/migrate` or `db/post_migrate`
  changes, and no changes to `Gemfile.lock`, `yarn.lock`, `.ruby-version` or
  `.nvmrc`. Target runtime files specify Ruby 4.0.10 and Node 24.19.
- Upstream also fixes access to suspended users' collections, non-public trend
  notifications to FASPs, and single-object remote profile fields.

| Upstream surface | Gem interaction reviewed | Verdict |
| --- | --- | --- |
| JSON-LD helper, signature verifier, safe RDF, application initialization | No direct matching prepend identified; ActivityPub create relay hook calls `super` | Signed ambiguous document rejected in host integration test; broader verification pending |
| Collections controller and policy | No direct matching prepend identified | Upstream policy tests passed; end-to-end checks pending |
| FASP trend worker | No direct matching prepend identified; gem also customizes a trends controller | Upstream worker tests passed |
| ActivityPub account processing | No direct matching prepend identified | Upstream service tests passed |
| Installed frontend/view/Chewy files | No upstream tracked-file changes | Nine pristine baseline hashes match; integration pending |

This mapping is not proof that indirect behavior is unaffected. Verify all
upstream fixes with the gem loaded before approving the release.

## Local preparation and checks

- Created an isolated host worktree from the target tag and configured a local
  path dependency on the gem checkout. The gem installer copied its overrides.
  The local path dependency must not be used as a production pin.
- A pristine-target `bin/check-override-drift` run matched all nine tracked
  upstream files.
- Gem version-sync, migration-guard and manifest checks: 102 examples,
  0 failures.
- Standalone gem suite: 543 examples, 0 failures, 138 pending. Pending
  examples do not establish host compatibility.
- After an initial authentication failure with the shared PostgreSQL server,
  a separate socket-only PostgreSQL/Redis pair and disposable test database
  were used. `db:prepare` completed and the host boot reported Mastodon
  4.7.7 and gem 4.7.7.0.
- Targeted upstream signature, collection, FASP and profile tests with the gem
  installed: 58 examples, 0 failures. The gem's host-mode signature regression
  test accepted an unambiguous valid signature and rejected a signed document
  with repeated JSON-LD identifiers: 1 example, 0 failures on 4.7.7; the same
  example fails on 4.7.6 because the signed ambiguous document is accepted.
  Host prepend and Chewy wiring: 7 examples, 0 failures.
- Full strict host-mode gem suite: 542 examples, **11 failures, 2 pending**.
  Failures involve migration deduplication/ownership, schema migration-path
  expectations, and account suspension request authorization. All 11 also
  failed with this gem checkout on a 4.7.6 host in a comparison run with a
  different random seed; that comparison does not establish root causes.
  Resolved; see [Strict host-mode failures](#strict-host-mode-failures).
- With Node 24.19, `yarn install --immutable` completed with peer dependency
  warnings, and `yarn build:development` completed successfully.
- FormatJS extraction from the installed overrides reproduced the previous
  host's two extra English translation keys, but warned about duplicate
  `compose.federated` and `compose.local_only_long` IDs with different
  defaults. Review and resolve this pre-existing translation ambiguity before
  treating the generated locale as a verified release artifact.

## Strict host-mode failures

CI run 48753472262 (`host-integration`, PR #29) reproduced the same 11
failures. None came from v4.7.7 or Ruby 4.0. Most were in the specs, which
expected a database state that the host test database doesn't have. Fixing
them exposed one bug in the gem's code (see the ownership row). They also fail on a 4.7.6 host, and only went
unnoticed because no PR ran `host-integration` after these specs were added.

| Failures | Cause | Fix |
| --- | --- | --- |
| `account_suspensions_spec.rb:12`, `:80` (403 instead of 200) | Two causes. (1) The gem's `rails_helper` truncates every table before the suite, which also removed what `db:prepare` seeded: user roles, the instance actor and the web app. Mastodon's `:moderator_user` fabricator found no "Moderator" role and created a user without a role, so `AccountPolicy#suspend?`/`#unsuspend?` refused. (2) With Mastodon's default `registrations_mode: 'none'`, fabricated users are unapproved, so the app owner wasn't "functional" and authentication refused. The spec only passed when an earlier example had cached `registrations_mode = 'open'` in `Rails.cache`, which the suite never cleared, so the result depended on the random order: run 48753472262 hit (1); the first run of PR #30 (seed 15304) hit (2) on all 5 examples that reach authentication. | In host mode the suite loads `db/seeds` again after the truncation and clears `Rails.cache` after each example, like Mastodon's own `rails_helper`. The spec approves the app owners itself, and the "cannot suspend" example checks that the refusal comes from the permission check. The controller is unchanged. |
| `ensure_materialized_view_ownership_spec.rb:100`, `:114`, `:125` | The migration only acts while `20260728145403`/`20260804081821` are pending. A host database built from `schema.rb` records them as run, so the migration correctly did nothing. The specs only stubbed the migration directories, not `schema_migrations`. | The specs stub `schema_migrations` with the stock versions absent (or present, for the "already ran" example), like an instance being upgraded. Once the migration really ran, strong_migrations rejected its `ALTER MATERIALIZED VIEW ... OWNER TO`, so taking ownership had never worked in a Mastodon host; the statement is now wrapped in `safety_assured`. The "already regular tables" example now shadows all three views, so the names don't resolve to the host's own views. |
| `move_duplicate_account_users_spec.rb:80`, `:93`, `:114`; `prepare_accounts_uri_deduplication_spec.rb:104`, `:118` | Same as above for `20260720104058` (`AddUniqueIndexOnAccountsUri`). | Same as above. |
| `schema_load_migrations_spec.rb:217` | `SchemaLoadMigrations.migration_paths` has included `db/post_migrate` since the deduplication migrations were added (`be15cad`); the spec still expected `db/migrate` alone. | The spec expects both directories and every migration in them. |

## Outstanding gates

- [ ] Verify previous-cycle and distribution status and run green CI.
- [x] Resolve the 11 strict host-mode gem failures (see above).
- [ ] Review the two pending host-mode examples; run additional security and
      behavior checks.
- [ ] Resolve the translation-extraction warnings and rebuild the frontend.
- [ ] Verify Chewy search deployment, auth, federation and manual smoke tests.
- [ ] Review, publish the gem, pin the released version, then complete staging
      and production approval separately.
