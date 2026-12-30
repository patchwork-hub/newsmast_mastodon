# Staging checks and go/no-go

How to check a staging deployment of Mastodon with `newsmast_mastodon`, and
record the decisions that take it to production. Run steps 1 to 5 after Phase F,
step 3 of the [runbook](RUNBOOK.md), and again after every new deployment. An
operator starts each step. Nothing here deploys, restores a backup or approves
production.

The smoke checks create accounts and posts. **Never run them in production.**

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

## 6. Decide on staging

Start a record from the report. This works only when it passed on staging:

```bash
ruby script/staging/deployment_decision.rb start --smoke tmp/staging/report/smoke.json --record tmp/staging/record.yml
```

Fill in `record.yml`. Each check done by hand needs a result, a note with what
was checked, who did it and when. Then fill in `staging_decision` and check it:

```bash
ruby script/staging/deployment_decision.rb check --stage staging --smoke tmp/staging/report/smoke.json --record tmp/staging/record.yml --out tmp/staging/decision.md
```

| Exit status | Meaning |
| --- | --- |
| 0 | The stage is complete |
| 1 | Something is missing, failed or was decided against; it says what |
| 2 | A file or option is wrong |

The record belongs to one report. After another deployment, run the checks again
and start a new record. A decision made before what it depends on doesn't count
either: decide again after repeating a check.

The script only reads what people wrote. It can't tell whether a note is true.

Don't write passwords, tokens or the addresses of backups in the record: keep
`decision.md` with the upgrade's report.

## 7. Decide on production

Production needs its own decision, after the one on staging. Fill in:

| In the record | What |
| --- | --- |
| `restore_rehearsal` | A backup was restored somewhere safe, and what was checked afterwards |
| `production` | The address, and the full ID of the host commit to deploy |
| `production_backup` | The backup, taken at most a day before the decision |
| `rollback` | Who decides on a rollback and leads it, the release and host commit to go back to, and the steps. Downgrading the code doesn't undo migrations, so say what happens to the database |
| `restart_steps` | What this release needs restarted or run, in order |
| `production_decision` | `go` or `no-go`, by whom and when |

Then run the same command with `--stage production`. Continue only on exit status 0.

On the production host, copy `script/staging/deployment_health.rb` and take two
samples at least a few minutes apart, less than a day before the deployment. It
only reads, and adds a line to the file each time:

```bash
RAILS_ENV=production bin/rails runner /path/to/deployment_health.rb health.jsonl
```

It asks the public address for `/health`. If the host can't reach that itself,
set `HEALTH_URL` to the web server's own address, such as
`http://localhost:3000/health`.

## 8. Confirm the production deployment

After deploying and restarting:

1. Put the time in `after_deployment.deployed_at`.
2. On the host, run `deployed_revision.rb` as in step 2. It only reads, too.
3. Take at least two more health samples, the last one 30 minutes or more after
   the deployment, and add them to the same file.
4. Fill in the rest of `after_deployment`: the checks, `web_errors` from your
   logs or monitoring, and `outcome` (`keep` or `roll back`).

```bash
ruby script/staging/deployment_decision.rb check --stage deployed --smoke tmp/staging/report/smoke.json --record tmp/staging/record.yml --revision tmp/staging/production-revision.json --health tmp/staging/health.jsonl --out tmp/staging/decision.md
```

It blocks when:

- production doesn't run the engine that was checked on staging, locked to the
  same Git object, or runs another host commit than the approved one;
- migrations are pending, `/health` doesn't answer 200, the search server is
  red, or a Sidekiq queue has no process;
- more than 5% of the jobs failed since the deployment, and more than twice as
  many as before;
- a queue is more than a minute behind, and more than twice as far as before;
- a check failed, or the outcome isn't `keep`.

It then names the rollback owner, who decides. Nothing is rolled back for you.

The limits are in `script/staging/health_trend.rb`.

## Adding a check

Add it to `ALL` in `script/staging/smoke_checks.rb` with a `check_<id>` method.
For a release's fix, give the release it is in, so that older hosts are
`not applicable` instead of failing.

The `Staging smoke rehearsal` workflow runs all of this against a
production-mode Mastodon on the runner. CI requires it for every change that isn't
only documentation or repository settings, and for a release. Its report is marked as a rehearsal and never counts for staging: a go/no-go
record can't be started from it.
