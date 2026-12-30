# Upgrade and release guide

> **Audience: internal maintainers.** Start here to bring `newsmast_mastodon` to a
> new Mastodon version, release it and get it to the servers. This page gives the
> order and who does what. The linked documents have the details; when they
> disagree with this page, follow them and fix it.

| You want to | Go to |
| --- | --- |
| Upgrade to a new Mastodon version | The [checklist](#checklist) below |
| Make an ordinary change | [Release flow, section 1](../../release-flow.md#1-everyday-change) |
| Release a gem fix for the same Mastodon version | [Release flow, section 3](../../release-flow.md#3-releasing-a-patch-level-xyzn--xyzn1), then steps 7 to 9 below |
| Let an AI assistant do the upgrade work | The checklist, with the [AI guide](./ai-upgrade-guide.md) for steps 2 to 4 |

## How it fits together

Two repositories change, in this order:

1. **`newsmast_mastodon`** (this gem) has all our customizations. Each Mastodon
   version has its own release line, the protected branch `mastodon-X.Y.Z`.
2. **`patchwork-mastodon`** (the host) is an unmodified Mastodon with the gem
   installed. It pins one released gem version, never a branch.

```mermaid
flowchart LR
    A[New Mastodon version] --> B[Upgrade PR into mastodon-X.Y.Z]
    B --> C[Signed tag vX.Y.Z.N]
    C --> D[GitHub Release, and main is updated]
    D --> E[Host PR that pins the tag]
    E --> F[Staging]
    F --> G[Production]
```

Gem version `X.Y.Z.N` is for Mastodon `X.Y.Z`; `N` counts the gem's own releases and
starts at 0. Nothing is published to RubyGems. **Merging a pull request releases
nothing**, and a release deploys nothing.

## Who does what

| Role | Responsible for |
| --- | --- |
| Developer | The upgrade branch, fixes, tests, report and pull request |
| Reviewer | Approving each change to code the gem replaces, and reviewing the pull request |
| Maintainer | The release line, merging, and the signed tag |
| Operator | The host, backups, staging and production |

One person can have several roles. An AI assistant can do the developer's work, but
approvals, the go-ahead for a tag, and deployments are always decided by a person.

## Checklist

The commands use the 4.7.7 to 4.7.10 upgrade as the example. Replace both versions
with yours. The [report](./reports/report-4.7.7.md) and
[impact file](./reports/impact-4.7.7.yml) of 4.7.7 show what finished ones look like.

### Skipping versions

Upgrade straight to the version you want: 4.7.7 to 4.7.10 is one upgrade, with one
branch, one report and one release. The versions in between get none of these. Every
tool takes any `--from` that is older than `--to`.

- `--from` is always the version that the hosts run now, with a released gem.
- Skipped versions still count. Read all their release notes, and follow their upgrade
  steps. The impact file covers all of them: `bin/check-upgrade-impact` and CI block
  until each one is listed.
- Bigger jumps bring more changes to the code that the gem replaces. For a new minor or
  major line (4.7 to 5.0), run `analyze` first and plan the work from its result. Add
  the line to `tracked_lines` in
  [`config/upstream_releases.yml`](../../../config/upstream_releases.yml) in the same
  pull request.

### 1. Choose the version (developer)

```bash
bin/check-upstream-releases
```

- [ ] Read the release notes of **every** version after the current one, and each
      security advisory.
- [ ] Check that the gem was released for the version the hosts run, and that no step is
      open in its report.

Once a release has brought the `Mastodon release monitor` workflow to `main`, it
also opens an "Upgrade to Mastodon X.Y.Z" issue for each new version.

### 2. Create the branches (maintainer, then developer)

A maintainer creates the release line from the head of the line you upgrade from, which
is not always the one with the highest number. It is protected at once and can't be deleted, so check the version first:

```bash
git fetch origin --tags
```

```bash
git push origin origin/mastodon-4.7.7:refs/heads/mastodon-4.7.10
```

The developer works on a separate branch. Its name must not start with `mastodon-`:

```bash
git fetch origin && git switch --no-track -c feat/mastodon-4.7.10 origin/mastodon-4.7.10
```

### 3. Find and make the changes (developer)

[Prepare your machine](./ai-upgrade-guide.md#1-prepare-your-machine-once-per-mastodon-version)
first. For tenant work append `--host PATH` to both plan commands and verify
the tenant's actual checkout and locked pin. Without it the examples below
are gem rehearsals. Replace placeholders with the ID printed by each plan
and the full SHA of the clean candidate. If `plan` says that Elasticsearch can't start, set `ES_JAVA_HOME` to an
installed Java. Then:

```bash
bin/upgrade plan --from 4.7.7 --to 4.7.10
bin/upgrade prepare --to 4.7.10 --run <run-id>
bin/upgrade analyze --to 4.7.10 --run <run-id>
```

`analyze` fails when Mastodon changed code that the gem replaces or copies. That is
how it finds your work.

- [ ] Port each of those changes into the gem, with a test.
- [ ] Set the new version in `lib/newsmast_mastodon/version.rb`, the gemspec, the README and
      a dated `CHANGELOG.md` entry, with an empty `Unreleased` above it.
- [ ] Write `reports/impact-4.7.10.yml` from the
      [example](./impact-decisions.example.yml): every advisory and every affected
      part of the gem, with the tests that cover it, and each release in between.
- [ ] **Reviewer:** approve each `needs-fix` row. The file records who approved it
      and why.
- [ ] Only after that approval, record the new baselines with
      `bin/check-method-drift` and `bin/check-override-drift` and the option `--update`.

[Runbook, phases B.5 and C](./RUNBOOK.md#phase-b5--hook-point-impact-analysis-gem-vs-upstream)

### 4. Prove that it works (developer)

Commit your changes, so that the result belongs to that commit. Then start a new run
with `plan`, which prints its run ID, and go through all the phases:

```bash
bin/upgrade plan --from 4.7.7 --to 4.7.10
bin/upgrade prepare --to 4.7.10 --run <run-id>
bin/upgrade analyze --to 4.7.10 --run <run-id>
bin/upgrade verify --to 4.7.10 --run <run-id>
bin/upgrade report --to 4.7.10 --run <run-id> --require-publishable <candidate-sha>
```

`verify` takes about 15 minutes.

- [ ] The strict report exits zero. Check the full SHA, run ID, `candidate_check.passed`,
      `publishable`, suite counts and pending reasons. The verdict is `passed`.
- [ ] Let an AI assistant [explore the app in a browser](./ai-exploration.md), or do it by
      hand. Decide about every open finding.
- [ ] Write `reports/report-4.7.10.md` from the [template](./reports/report-template.md)
      and add it to the [list](./reports/README.md). Name what wasn't tested.

### 5. Open the upgrade pull request (developer)

- [ ] Open it **into `mastodon-4.7.10`**, with signed commits.
- [ ] Every check is green. `regressions` runs the tests from the impact file on
      both Mastodon versions. Other jobs run Mastodon's own tests, upgrade databases
      of earlier releases, and rehearse staging.
- [ ] The review threads are resolved. A maintainer merges it.

### 6. Check before the release (maintainer)

CI and the Security workflow run again on the merged commit. The release needs
those runs, not the pull request's:

```bash
git switch mastodon-4.7.10 && git pull --ff-only --tags
```

```bash
ruby script/release/check_ci_evidence.rb --repo patchwork-hub/newsmast_mastodon --sha "$(git rev-parse HEAD)" --version 4.7.10.0 --wait 5400
```

- [ ] It says that the commit is ready.
- [ ] The date in `CHANGELOG.md` is the release date. If not, correct it in a pull
      request, then repeat this step.

### 7. Release (maintainer)

A release tag can't be moved or reused. Be sure, then:

```bash
git tag -s v4.7.10.0 -m "Release v4.7.10.0"
```

```bash
git push origin v4.7.10.0
```

- [ ] The `Verify release tag` workflow passes. It checks the tag, creates the GitHub
      Release and merges the newest release into `main`.

If only its `sync-main` job fails, the release itself is fine. The job says what to
fix. [Release runbook](./release.md#5-release-procedure)

### 8. Update the host (operator)

```bash
gh workflow run prepare-host-pin.yml --repo patchwork-hub/newsmast_mastodon -f tag=v4.7.10.0
```

- [ ] Download its `host-pin-v4.7.10.0` artifact and follow `APPLY.md`. It opens a
      draft pull request in `patchwork-mastodon`.
- [ ] Don't edit host files by hand. A customization belongs in the gem.

[Release runbook, section 7](./release.md#7-hand-the-release-to-the-host)

### 9. Staging, then production (operator)

- [ ] Back up the staging database, deploy to staging, and restart web and Sidekiq.
- [ ] Run the [staging checks](./staging-checks.md) and do the rest by hand. Never run
      the smoke checks in production.
- [ ] Record the decision on staging.
- [ ] Before production: a rehearsed restore, a fresh backup, a rollback owner and a
      separate go decision.
- [ ] Deploy, confirm the deployment, and complete the report.
- [ ] Complete the release's record of the [`bin/upgrade` trial](./reports/trial/README.md).

## Never

- Deploy a host that points at a branch of the gem.
- Push directly to `main` or a `mastodon-X.Y.Z` branch, or start a work branch's name
  with `mastodon-`.
- Record a new baseline without porting and reviewing the change. It hides a missing
  fix.
- Move, reuse or delete a release tag that a host may have pinned.
- Put passwords, tokens or production data in a report, a pull request or an AI chat.

## When something goes wrong

| Problem | What to do |
| --- | --- |
| `bin/upgrade` is blocked or failed | `bin/upgrade status --to X.Y.Z` names the next command |
| A branch, version or changelog check fails | [When a rule was broken](../../release-flow.md#when-a-rule-was-broken) |
| `Verify release tag` fails | [Release runbook, section 8](./release.md#8-rollback-and-incident-playbooks) |
| A released version is broken | Don't move its tag. Release the next `N` with the fix |
| Staging or production fails | The rollback owner decides. [Runbook, Rollback](./RUNBOOK.md#rollback) |

## All the documents

| Document | Use it for |
| --- | --- |
| [Release flow](../../release-flow.md) | Branch, version and tag rules, and what enforces them |
| [Runbook](./RUNBOOK.md) | Every upgrade step in detail; the source of truth |
| [AI guide](./ai-upgrade-guide.md) | Machine setup, working with an AI assistant and checking its work |
| [AI procedure](./ai-upgrade-procedure.md) | What the assistant itself follows |
| [Exploring an upgrade](./ai-exploration.md) | Trying the upgraded app in a browser before a release |
| [Release runbook](./release.md) | Tagging, the release workflow and the host handoff |
| [Staging checks](./staging-checks.md) | Smoke checks and the go/no-go record |
| [Failure cases](./failure-cases.md) | What must block an upgrade or a release, and the tests for it |
| [Reports](./reports/README.md) | Past upgrades |
| [CLI trial](./reports/trial/README.md) | How `bin/upgrade` did on real releases, and when the team reviews it |
