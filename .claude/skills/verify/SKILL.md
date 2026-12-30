---
name: verify
description: How to check that a change to newsmast_mastodon works before calling it done. Use after changing code, specs, migrations or the API docs, and before opening a pull request.
---

# Verify a change

`script/check.sh` is the minimum. It runs RuboCop, `rake api:verify` and the
standalone spec suite (SQLite, no Mastodon host) in about a minute, and the
stop hook runs it for you before you finish. A pass there is not the whole
story, because CI also runs jobs this machine can't:

| CI job | What it covers | Locally |
| --- | --- | --- |
| `test-postgres-subset` | Specs that need real Postgres behaviour | Only with a Postgres server and `DATABASE_URL` set |
| `host-integration` | The gem's specs inside a real Mastodon host | Use the shared upgrade procedure for local strict host checks and confirm CI separately |
| `override-drift` | Vendored overrides and replaced methods against upstream Mastodon | `bin/check-override-drift` and `bin/check-method-drift` with an upstream checkout |
| `compatibility` | Migration idempotency and version sync | `bundle exec rspec spec/compatibility` |
| `changelog-policy` | A `CHANGELOG.md` entry for changes under `app/`, `lib/`, `bin/`, `db/`, `spec/`, the Gemfile, gemspec, Rakefile or workflows | Read the diff |

## Steps

1. Write or update a spec that fails without your change, then passes with
   it. Many specs that touch host classes (`Account`, `Status`, `Feed`, …) are
   `pending` in standalone mode, so a pending spec proves nothing: say so
   rather than counting it as tested.
2. Run `script/check.sh` and read the failures it lists; it runs every step
   even after one fails.
3. If you changed routes, controllers or the Postman collections,
   `rake api:verify` must pass; regenerate the docs rather than editing the
   check.
4. If you changed an override of a Mastodon file or method, say that
   `override-drift` and `host-integration` will decide it in CI.
5. Add a `CHANGELOG.md` entry under Unreleased when the changelog policy
   above asks for one.

When you report, list what you ran, what passed, and which CI-only jobs still
have to pass. Don't edit `script/check.sh`, the stop hook or the specs'
expectations to make a failure go away; fix the cause or report it.
