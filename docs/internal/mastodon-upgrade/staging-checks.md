# Staging checks

How to check a staging deployment of Mastodon with `newsmast_mastodon`. Run it
after Phase F, step 3 of the [runbook](RUNBOOK.md), and again after every new
deployment. An operator starts each step. Nothing here deploys, restores a
backup or approves production.

The checks create accounts and posts. **Never run them in production.**

## 1. Record the approved deployment

On your computer, in a checkout of this repository that has the release tag,
write `tmp/staging/deployment.json`. `tmp/` is ignored by Git.

```json
{
  "environment": "staging",
  "url": "https://staging.example.com",
  "mastodon_version": "X.Y.Z",
  "gem_tag": "vX.Y.Z.N",
  "host_revision": "<full commit ID of the deployed host>",
  "approved_by": "@operator",
  "approved_at": "2026-01-31T10:00:00Z"
}
```

`approved_by` is the person who approved this staging deployment, and
`approved_at` is when, before it was deployed.

## 2. Record what the host runs

Deploy, and **restart web and Sidekiq**. Then copy
`script/staging/deployed_revision.rb` and `script/staging/smoke_accounts.rb` to
the host, and run there, in the Mastodon directory with the environment its
services use:

```bash
RAILS_ENV=production bin/rails runner /path/to/deployed_revision.rb revision.json
```

```bash
SMOKE_ENVIRONMENT=staging RAILS_ENV=production bin/rails runner /path/to/smoke_accounts.rb create accounts.json <LOCAL_DOMAIN>
```

The second command creates three accounts whose names start with `smoke_`. One
has a role that can only open the dashboard and the account list. Copy both files
to `tmp/staging/`.

`accounts.json` holds passwords and access tokens. Don't commit it, send it or
attach it to anything.

## 3. Run the checks

```bash
ruby script/staging/run_smoke_checks.rb --deployment tmp/staging/deployment.json --revision tmp/staging/revision.json --accounts tmp/staging/accounts.json --out tmp/staging/report
```

It first compares the host with the approved deployment:

- the Mastodon version, both as installed and as the running server reports it;
- the host's commit;
- the engine's version, and that Bundler locked it to the approved release tag;
- the domain, pending migrations, and whether `newsmast_mastodon:install` ran;
- that the record is newer than the approval and at most a day old.

When anything differs, every check is `blocked` and the accounts aren't used.

The host's commit comes from `SOURCE_COMMIT`, which Mastodon's container images
set when they are built with it, or from the Git checkout. If the host has
neither, the check can't pass: set `SOURCE_COMMIT` in the build.

The record describes the installed engine. The server doesn't report which
engine a running process loaded, so a process that wasn't restarted isn't detected.

Then it checks sign-in on the web and in apps, posting, editing, drafts, double
submission, local-only posts, the home, local, profile and For You feeds, search,
admin access, and fixes of recent releases. A check that can't apply to the host
says why. Examples are full-text search without a search server, and app
sign-in on a host that only lets channel admins in.

Nothing is sent to other servers: posts are unlisted or local-only. They are
removed at the end.

| Exit status | Meaning |
| --- | --- |
| 0 | Every check that applies passed |
| 1 | A check failed, or the deployment doesn't match |
| 2 | A file or option is wrong; nothing was contacted |

`report/smoke.md` is for people and `report/smoke.json` for tools. Neither holds
passwords or tokens.

## 4. Check the rest by hand

`smoke.md` ends with the checks that a script can't do here, such as federation,
two-factor sign-in, mail and the mobile apps. They stay part of staging acceptance.

## 5. Remove the accounts

On the host:

```bash
SMOKE_ENVIRONMENT=staging RAILS_ENV=production bin/rails runner /path/to/smoke_accounts.rb remove accounts.json <LOCAL_DOMAIN>
```

Then delete your own copy of `accounts.json`.

## Adding a check

Add it to `ALL` in `script/staging/smoke_checks.rb` with a `check_<id>` method.
For a release's fix, give the release it is in, so that older hosts are
`not applicable` instead of failing.

The `Staging smoke rehearsal` workflow runs all of this against a
production-mode Mastodon on the runner, on pull requests that change the checks or
the gem's code. Its report is marked as a rehearsal and never counts for staging.
