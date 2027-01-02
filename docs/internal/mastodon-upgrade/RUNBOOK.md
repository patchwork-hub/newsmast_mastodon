# Internal Runbook — Upgrading `newsmast_mastodon` for a New Mastodon Version

> **Audience: internal maintainers only.** This is for the team that develops
> and releases the `newsmast_mastodon` engine gem. It is **not** a guide for
> downstream consumers upgrading the gem dependency in their own app.

New here? Start with the [guide](./GUIDE.md), which has the whole flow as a short
checklist.

This is the single source of truth for upgrading the host Mastodon snapshot
(`patchwork-mastodon`) together with the `newsmast_mastodon` engine gem.

The outcome of every cycle is **one released gem version per Mastodon
version** (`X.Y.Z.N` for Mastodon `X.Y.Z`), so any developer running Mastodon
`X.Y.Z` can install the matching gem without modifying their own code.

> **Why this lives in the gem repo:** the gem defines the compatibility
> contract (`mastodon_version_requirement` metadata, shipped migrations,
> prepended concerns, vendored frontend/Chewy overrides). The host app only
> *consumes* a released, version-pinned gem. Keeping the runbook next to the
> contract it describes prevents the two from drifting apart.
>
> **Host modification policy:** `patchwork-mastodon` is treated as an
> upstream snapshot. The host upgrade branch is created directly from the
> upstream release tag and contains **no hand-written Patchwork/Newsmast
> code**. All customization lives in the engine gem. Deployment configuration
> is managed by DevOps outside this repository.
>
> The only files that may differ from the upstream tag are **generated
> artifacts** of installing the gem:
>
> | File(s) | Produced by |
> | --- | --- |
> | `Gemfile`, `Gemfile.lock` | adding/pinning `newsmast_mastodon` + `bundle install` |
> | `db/schema.rb`, model schema annotations | `bin/rails db:migrate` (gem migrations) |
> | `.newsmast_mastodon_installed` | `bin/rails newsmast_mastodon:install` |
> | `app/chewy/accounts_index.rb`, `app/chewy/statuses_index.rb`, `app/chewy/public_statuses_index.rb` | `bin/rails newsmast_mastodon:install` |
> | Compose JS/JSX overrides and `federated_dropdown*` (see Phase E.3) | `bin/rails newsmast_mastodon:install` |
> | `app/views/admin/shared/_status.html.haml` | `bin/rails newsmast_mastodon:install` |
> | `app/javascript/mastodon/locales/en.json` | `yarn i18n:extract` after installing frontend overrides, if needed |
>
> Any other diff against `v<TO_VERSION>` is a policy violation and must be
> moved into the gem. `bin/check-host-diff` (in this repository) enforces this
> policy. See Phase F.
>
> **How the gem modifies the host:**
>
> - *Runtime (no files touched):* migrations ship from `db/migrate/` and are
>   appended by `lib/newsmast_mastodon/engine.rb`; concerns, services,
>   serializers and controller overrides are `include`d/`prepend`ed at boot by
>   `config/initializers/prepend_concerns.rb`; the Doorkeeper password grant is
>   registered in `engine.rb`.
> - *Install-time (files copied):* `lib/tasks/newsmast_mastodon/install.rake`
>   copies the gem's Chewy indexes (`app/chewy/newsmast_mastodon/*.rb`) and
>   frontend/view overrides **over** the host's upstream files. (The boot-time
>   Chewy constant swap in `prepend_concerns.rb` is currently commented out.)
>
> Downstream consumers who add the gem to their own Mastodon host receive the
> same modifications through the same two mechanisms.

## How to use this document

Read-only plans keep intake and impact notes temporary. The following edits
start only after implementation is authorized at STOP 2.

1. On the work branch, update the **Release intake** block below in this
   file for the new versions.
2. Copy the intake block into a new file under [`reports/`](./reports/) named
   `report-<TO_VERSION>.md`.
3. Work top-to-bottom through the phases, checking items off in **your report
   copy** (not in this file). Record the Phase B.5 impact table in the report.
4. If a cycle reveals a missing or wrong step, fix it here so the next cycle
   benefits.

### Automation

Three tools do most of the local work. None of them pushes, tags or deploys.

- **`bin/upgrade`** runs a cycle as a resumable run, with recorded state.
  `plan` checks the gem, an optional host checkout and the prerequisites,
  then starts a run. `prepare`, `analyze` and `verify` run the steps of the
  script below in the run's own work directory. `verify` also runs
  `bin/check-host-diff` against the installed host. `status` shows what
  passed, failed or went stale, and the next command. `report` writes
  `report.json` and `report.md` from the recorded results, without rerunning
  anything:

  ```bash
  bin/upgrade plan --from <FROM_VERSION> --to <TO_VERSION> [--host PATH]
  bin/upgrade prepare --to <TO_VERSION> --run <ID> --dry-run
  bin/upgrade prepare --to <TO_VERSION> --run <ID>
  bin/upgrade analyze --to <TO_VERSION> --run <ID>
  bin/upgrade verify --to <TO_VERSION> --run <ID>
  bin/upgrade status --to <TO_VERSION> --run <ID>
  bin/upgrade report --to <TO_VERSION> --run <ID>
  ```

  For a tenant supply `--host PATH` and `--from`. Confirm its remote, branch,
  commit and deployed version independently. Planning reads the host version
  and a literal top-level Gemfile pin without executing it. Gemfile.lock must
  match the approved repository, version and local tag object or peeled commit.
  A branch, path, dynamic declaration, stale lock or absent tag blocks the
  tenant baseline. Verify official tag provenance separately. Without a host
  the run covers the gem alone.

  **Candidate verification.** After committing, start a new plan on the clean
  candidate. Save its ID and full commit SHA together. Resume only an interrupted
  run for the same inputs. Use
  `bin/upgrade report --to <TO_VERSION> --run <ID> --require-publishable <SHA>`.
  Normal report generation returns zero even for a failed verdict. Strict mode
  writes the reports and exits 3 on insufficient evidence, including a different
  candidate, dirty tenant or passed suite with missing or pending-only counts.
  Inspect `candidate_check`, `host_pin`, gates and blockers in report.json.
  Runs predating this feature need a new plan for strict verification. Neither
  mode supplies CI evidence or human approval.

  Each run lives in `tmp/upgrade/<TO_VERSION>/<run-id>/`, which Git ignores.
  `state.json` is written atomically after every step, so an interrupted
  phase keeps the steps that finished. `commands.jsonl` lists the commands
  that used the run, with their times and exit codes. A lock stops two commands from using
  one run at once. When more than one run exists, pass `--run <run-id>`; the
  command refuses to guess. Each result records what it depended on:
  - gem and host commits, and a digest of uncommitted changes;
  - lockfile and policy hashes;
  - the Ruby, Bundler and Node versions;
  - the host and port of the services. Never credentials or connection
    strings.

  A result whose inputs have changed since is stale and has to be run again.
  So is one whose run-owned tree (`work/pristine` or `work/host`) changed
  outside `bin/upgrade` after its last step: the run records each tree's
  commit, uncommitted changes and lockfiles after every step, so the files
  its own steps generate don't count as a change. Rerunning a step that
  rewrites a tree or the database (`fetch`, `host-bundle`, `host-install`,
  `host-db`), or one that no longer passes, makes the results of the steps
  that depend on it stale. A step runs only after every step it needs,
  directly or through another, has passed on the current inputs; otherwise
  it is recorded as blocked. Both pristine drift checks
  (`method-drift`, `override-drift`) must pass before anything is installed
  into the host, and `host-diff` must pass before migrations run.

  A run uses only the PostgreSQL and Redis it starts itself. `prepare`,
  `analyze` and `verify` refuse to start while `DATABASE_URL`, `DB_HOST`,
  `REDIS_URL`, `CACHE_REDIS_URL`, `SIDEKIQ_REDIS_URL` or similar variables
  are set, and steps run without them. `verify` stops the services and the
  search node when it ends, so the next command it suggests for a retry
  includes `services` (and `search` where the retried steps need it).

  `plan` blocks on missing tools: `git`, `ruby`, `bundle`, the PostgreSQL
  and Redis binaries, and a search engine that can start. Homebrew's
  Elasticsearch 7 has lost its own Java: set `ES_JAVA_HOME` to an installed
  one. Once the host is fetched, `analyze` also fails when the Ruby it needs
  isn't installed. `plan` also blocks when this checkout has no
  `v<FROM_VERSION>.N` tag, since then what the host runs now is unknown. It
  flags a gem checkout that is on a release line itself. Its findings are
  redacted, since a host pin can hold an authenticated Git URL. `status` and
  `report` check its blockers again, so one fixed since no longer fails the
  run; the report keeps the original findings under `plan_history`.

  Before `host-db` and `host-specs` write anything, the run checks that the
  PostgreSQL and Redis on its sockets keep their data in its own
  `work/services`. If they don't, the step is blocked.

  `verify` also starts a search node for the run (`search` step), using
  OpenSearch or Elasticsearch, whichever is on `PATH`. The node listens on
  127.0.0.1 only, keeps its data in `work/services/search`, and its cluster
  name is derived from the run id. Before the host steps write anything,
  the run checks that the node on the recorded port answers with that name.
  Host steps then run with `ES_ENABLED=true` against it. The gem's specs
  don't use the index, as most of Mastodon's own don't. Without either
  engine the step is blocked; to accept that, list `search` under
  `upgrade_steps.not_applicable` in `config/upgrade_policy.yml` with a
  reason.

  `prepare` reuses the run's `work/` trees only when this run created them
  and they are still at the commits recorded when they were made. That is
  the upstream tag's commit for `pristine`, which must also still fetch from
  upstream Mastodon unchanged, and the snapshot's commit for `host`.
  It resets the host only when `bin/check-host-diff` says no more than that
  the install is missing or incomplete. Edited copies, Gemfile edits, any
  other violation or a checker error stop it, so hand edits are never
  discarded. The run claims `work/` before `fetch` creates anything, so an
  interrupted fetch resumes; trees nobody claimed are still refused. No
  command deletes branches, pushes, publishes or deploys.
  `host-specs` passes only when `script/ci/check_spec_results.rb` accepts its
  RSpec report and boot identity under `config/upgrade_policy.yml`: a pending
  example the policy doesn't list, or a required regression that didn't
  pass, fails it.
  `publishable` is true only when every step passed on current inputs from
  clean trees. A result from a dirty tree never counts as evidence for a
  release.

  `report` writes evidence with a versioned schema (`schema_version` 1).
  - Each check records:
    - its ID and scope;
    - the command, with secrets redacted;
    - start and finish times and the exit code;
    - example, failure and pending counts, and the seed, where it ran RSpec;
    - the log it wrote;
    - its input fingerprint.
  - A check is `pending`, `passed`, `failed`, `blocked`, `stale` or
    `not_applicable`. A check is not applicable only when
    `config/upgrade_policy.yml` lists it under
    `upgrade_steps.not_applicable` with a reason.
  - The report has four gates, in order: gem release readiness, host
    readiness, staging acceptance and production approval. The first two
    are computed from checks. The last two need a human decision, recorded
    apart from the checks:

    ```bash
    bin/upgrade decide --to <TO_VERSION> --gate staging_acceptance \
      --decision approved --by @name --note "<what was checked, with links>"
    ```

    A gate is never ready while an earlier one isn't. A decision counts only
    for the inputs and work trees it was recorded on: after the code
    changes, the gate is pending again until someone decides anew.
  - The report lists three more things:
    - the migrations upstream added between the two tags (recorded by
      `intake`);
    - how each required regression in the host suite ran (recorded by
      `host-specs`). One that failed, has pending examples or is missing
      from a finished suite blocks the report, also when the policy marks
      `host-specs` not applicable;
    - the allowed pending exceptions, with their owners and review dates.
  - The same results and inputs always render the same report.
  - Re-rendering keeps the `## Reviewer notes` section of `report.md`. To
    keep a reviewed report, copy it to `reports/report-<TO_VERSION>.md` in
    a pull request. `bin/upgrade` never writes to `reports/`.

  | Command | Writes | Network |
  | --- | --- | --- |
  | `plan` | the new run's `state.json` | no |
  | `prepare --dry-run`, `status` | nothing | no |
  | `prepare`, `analyze`, `verify` | the run's `state.json`, `commands.jsonl` and `work/` | `prepare` and `analyze` fetch upstream; `verify` runs `bundle install` |
  | `report` | the run's `report.json` and `report.md` | no |
  | `decide` | the run's `state.json` | no |

  Exit status: 0 success, 1 a check failed, 2 invalid invocation, 3 blocked.
  Blocked covers a prerequisite missing, a step skipped because one it needs
  didn't pass, no run to resume, or the run in use.

- **`script/upgrade/local_host_check.sh`** runs the local gates of Phases
  B.5, C (version sync, migration guard), D and E.1 to E.4 against a fresh
  `v<TO_VERSION>` checkout:

  ```bash
  script/upgrade/local_host_check.sh --from <FROM_VERSION> --to <TO_VERSION> --prepare-dev
  ```

  It installs this gem checkout into the host with a `path:` source and uses
  its own PostgreSQL and Redis on Unix sockets, so no shared database is
  touched. Results go to `~/.cache/newsmast-upgrade/<TO_VERSION>/summary.md`
  (step table for the report) with a log per step. It needs the host's Ruby
  (`.ruby-version`), PostgreSQL and Redis binaries, and for `--prepare-dev`
  the host's Node. `--help` lists the options; `--only` and `--skip` re-run
  single steps. With `--prepare-dev`, `start-dev.sh` in the same folder
  starts the upgraded host on `http://localhost:3000` for the Phase E.8
  smoke checks.
- **An AI assistant** can work through this runbook with
  [`ai-upgrade-procedure.md`](./ai-upgrade-procedure.md): intake, impact
  analysis, gem changes, the script above, API and smoke checks, and the
  report ([template](./reports/report-template.md)). It stops for a human
  after intake, after the impact table and before opening the pull request,
  and leaves review, tagging and deployment to maintainers. The
  [AI upgrade guide](./ai-upgrade-guide.md) says how to start it from Claude
  Code (`/upgrade-mastodon`), GitHub Copilot (`/upgrade-mastodon` prompt) or
  any other agent, and how to check its work.

The script does not cover reading release notes and advisories, manual
review of `include`d concerns and callbacks, Chewy with Elasticsearch, or the
smoke checklist. Those remain part of the cycle.

---

## Dependency model (canonical)

The gem is not published to RubyGems. The host app pins an **exact release
tag** as a git source — never a floating constraint and never a long-lived git
branch in production:

```ruby
# patchwork-mastodon/Gemfile
gem "newsmast_mastodon",
    git: "https://github.com/patchwork-hub/newsmast_mastodon.git",
    tag: "vX.Y.Z.N"
```

A git `branch:` source is permitted **only** during active upgrade development
(Phase C). It must be replaced with the release tag pin before staging
(Phase F). This matches the gem `README.md` policy and avoids unplanned
compatibility drift.

Versioning is compatibility-first (see [`release.md`](./release.md)):
`X.Y.Z` = target Mastodon version, `N` = gem patch level for that line. A new
Mastodon target always resets to `.0`.

## Branch & tag naming (canonical)

| Repo                 | Purpose            | Pattern                       | Example                          |
| -------------------- | ------------------ | ----------------------------- | -------------------------------- |
| `newsmast_mastodon`  | release line       | `mastodon-X.Y.Z`              | `mastodon-4.6.10`                |
| `newsmast_mastodon`  | work branch        | short-lived, merged by PR     | `akp/upgrade-host-diff-check`    |
| `newsmast_mastodon`  | release tag        | `vX.Y.Z.N` (signed, annotated)| `v4.6.10.0`, patch `v4.6.10.1`   |
| `patchwork-mastodon` | upgrade branch     | `patchwork-mastodon-X.Y.Z`    | `patchwork-mastodon-4.6.10`      |
| `patchwork-mastodon` | deploy branch      | `csidnet-X.Y.Z-<stage>`       | `csidnet-4.6.10-production`      |

The `patchwork-mastodon` upgrade branch is a **clean upstream snapshot**
created from `v<TO_VERSION>` plus only the generated artifacts listed in the
host modification policy.

Do not introduce ad-hoc suffixes (e.g. `mastodon-4512-signup`). Upgrade work,
features and patch fixes are made on short-lived branches and merge into
`mastodon-X.Y.Z` through pull requests, and nothing is pushed directly to a
release line. A gem patch is another tag on the same line (`vX.Y.Z.N`); there
are no `mastodon-X.Y.Z.N` branches. See
[`docs/release-flow.md`](../../release-flow.md).

---

## Release intake (update at the start of each cycle — copy into your report)

```text
BACKLOG_ISSUE:   NM-2158
FROM_VERSION:    4.7.7
TO_VERSION:      4.7.10
TARGET_TAG:      https://github.com/mastodon/mastodon/releases/tag/v4.7.10
BASE_BRANCH:     patchwork-mastodon-4.7.7
UPGRADE_BRANCH:  patchwork-mastodon-4.7.10
CORE_REMOTE:     https://github.com/mastodon/mastodon.git
GEM_REPO:        https://github.com/patchwork-hub/newsmast_mastodon
GEM_BASE_BRANCH: mastodon-4.7.7    # release line for FROM_VERSION
GEM_DEV_BRANCH:  mastodon-4.7.10    # release line for TO_VERSION; changes land by PR only
GEM_WORK_BRANCH: feat/mastodon-4.7.10 # where the upgrade is made; never mastodon-…
GEM_VERSION:     4.7.10.0           # planned gem version, not yet released
HOST_MODIFICATION_POLICY: upstream snapshot + generated gem artifacts only;
                          all customization ships via newsmast_mastodon
```

### Finding the next release

The `Mastodon release monitor` workflow
(`.github/workflows/mastodon-release-monitor.yml`) runs every six hours and on
demand. It reports which upstream releases are newer than the gemspec's
`mastodon_version_requirement` on the lines in `config/upstream_releases.yml`.
Run the same check locally with `bin/check-upstream-releases`, which needs
`gh` and only reads. The report lists:

- the upgrade target and every intermediate release, each with its tag
  commit and whether its release notes exist or mention security fixes;
- maintenance-line releases (backports), which are never targets;
- prereleases, which are ignored;
- what needs a human: missing notes or releases, a newer line that isn't
  tracked, and a tag that moved since the last complete run.

A failed or truncated read makes the report `incomplete` and fails the job.
An incomplete report is never an all-clear.

The workflow then keeps one issue per target in this repository, "Upgrade to
Mastodon X.Y.Z", and opens one for a newer release line that isn't tracked yet:

- It changes only the generated section of issues it opened itself. Write notes
  below it.
- A newer release gets its own issue. Close the older one when you take the newer.
- A closed issue is left alone and not opened again.
- It mentions and assigns nobody. GitHub notifies those who watch the repository.

To stop it, set the repository variable `MASTODON_RELEASE_ISSUES` to `off`. To see
the issue without writing it, run the check locally with `--issue-preview PATH`.
Scheduled runs use the workflow on `main`, so a change here takes effect with the
next release.

## What to collect for each release

- [ ] Release-notes delta for `FROM_VERSION -> TO_VERSION` (read **every**
      patch release in the range, not just the target).
- [ ] Upstream `### Security` entries and GHSA IDs in the range. Each one must
      be checked against the gem in Phase B.5 — a gem override can silently
      undo a security fix.
- [ ] Count and names of upstream core migrations introduced in the range
      (`git diff --name-only v<FROM> v<TO> -- db/migrate db/post_migrate`).
- [ ] Ruby / Node version bumps (`.ruby-version`, `.nvmrc`, `Dockerfile`)
      versus the gemspec `required_ruby_version` and the gem CI matrix.
- [ ] Major dependency jumps (especially the auth/session stack).
- [ ] Phase B.5 hook-point impact table.
- [ ] Upstream changes to any file the gem **vendors** (see Phase E.3).
- [ ] Estimated risk summary for this cycle.

---

## Coordinated release sequence (read first)

The upgrade spans two repos and must happen in this order:

```mermaid
flowchart TD
    A[Phase A-B: host creates clean branch from upstream tag] --> A2[Phase B.5: hook-point impact analysis]
    A2 --> B[Phase C: gem work branch + host points at branch]
    B --> C[Phase D-E: migrate, boot, verify, drift check]
    C --> D[Phase RELEASE: signed tag vX.Y.Z.N on mastodon-X.Y.Z]
    D --> E[Phase F: host swaps branch -> release tag pin, ship to staging]
    E --> F[Phase G: production]
```

The gem is **released first**; the host then pins the release tag. Never ship
a host deploy that points at a git branch.

---

## Pre-flight

- [ ] Clean working tree in both repos: `git status`.
- [ ] `upstream` remote on the host matches `CORE_REMOTE`, and
      `git fetch upstream --tags` shows `v<TO_VERSION>`.
- [ ] `GEM_BASE_BRANCH` contains every released gem patch for `FROM_VERSION`
      (check `CHANGELOG.md` / tags), and is merged to `main` or noted in the report.
- [ ] Backup the staging database before any migration.
- [ ] Credentials/env available for boot, migration, and test runs in both repos.
- [ ] Gem CI is green on `GEM_BASE_BRANCH` before starting.
- [ ] Confirm with DevOps that deployment configuration for the target stage
      is ready and will be injected outside this repository.

## Phase A-B — Create host snapshot branch (host)

The host upgrade branch is created directly from the upstream release tag.
No merge is performed and no hand-written Patchwork code is added to the host.

```bash
cd patchwork-mastodon
git fetch upstream --tags
git checkout -b <UPGRADE_BRANCH> v<TO_VERSION>
```

Then:

- [ ] Confirm `lib/mastodon/version.rb` reports `TO_VERSION`.
- [ ] Confirm `git log --oneline -1` shows the upstream release commit.
- [ ] Confirm the working tree is clean except for env/config files excluded
      by `.gitignore`.

## Phase B.5 — Hook-point impact analysis (gem vs upstream)

This phase answers: **did upstream change code that the gem customizes?** Do
it before touching the gem, and record the result in the report.

`bin/check-upgrade-impact` drafts the table for you from a Mastodon checkout
that has both tags. It reads them with `git show` and changes nothing,
baselines included:

```bash
bin/check-upgrade-impact /path/to/mastodon --from <FROM_VERSION> --to <TO_VERSION> \
  --decisions docs/internal/mastodon-upgrade/reports/impact-<TO_VERSION>.yml \
  [--evidence engine=gem-specs.json] [--evidence upstream=mastodon-specs.json] [--json impact.json]
```

Commit that decisions file with the upgrade: list every advisory and fix of the
release in it, with the tests that cover them. CI's `regressions` job runs those
tests and the ones in
[`config/upgrade_coverage.yml`](../../../config/upgrade_coverage.yml), and
fails until every row resolves to a test that ran and passed. Where a test can
run on the previous Mastodon, say how it must fail there (`previous`).

It writes one row per relevant upstream change. Each row has its source
link, the gem file or hook it affects, the evidence, a verdict
(`compatible`, `needs-fix` or `unknown`), the test that must cover it and an
owner. Rows cover:

- each release in the range that no advisory names, until the decisions file lists it
  under `releases_without_advisories` (an upgrade can skip releases);
- every prepended gem method whose upstream method changed. A replaced body
  is `needs-fix`, and so is a method renamed or removed, or a changed
  signature on a method the gem calls `super` on;
- callbacks and validations of hooked classes;
- installed overrides that changed;
- upstream modules an override imports that changed (indirect
  dependencies);
- boot configuration, auth policies, Chewy indexes and migrations;
- each area of behaviour (auth, registration, posting, feeds, federation,
  moderation) whose files upstream changed;
- every advisory in the range.

The decisions file
([example](./impact-decisions.example.yml)) lists the range's advisories
and verdicts decided by hand, each with who decided and why. A security row
is resolved only by passing evidence for its mapped tests or a reviewed
not-applicable decision. Without an advisory list it stays open, because
upstream fix commits rarely say "security" (4.7.7's JSON-LD fix doesn't).
The command exits 1 until every row is compatible. Keep the steps below for
what the table can't decide.

1. List upstream Ruby/config files changed in the range:

   ```bash
   cd patchwork-mastodon
   git diff --name-only v<FROM_VERSION> v<TO_VERSION> -- app lib config/initializers \
     | grep -v -e '/locales/' -e '\.json$' -e '\.scss$' -e '^spec/'
   ```

2. List the host classes the gem hooks into:

   ```bash
   grep -nE '^\s*[A-Z][A-Za-z:]+\.(prepend|include)\(' \
     ../newsmast_mastodon/config/initializers/prepend_concerns.rb
   grep -n 'class_eval' ../newsmast_mastodon/config/initializers/prepend_concerns.rb
   ```

3. For every changed upstream file whose class appears in step 2:

   - List the methods the gem module defines: `grep -n 'def ' <gem module file>`.
   - Diff the upstream file: `git diff v<FROM_VERSION> v<TO_VERSION> -- <file>`.
   - If a changed upstream method is **redefined** by the gem, read both
     versions side by side.

4. Run the **replaced-method drift check** against a pristine checkout of
   `v<TO_VERSION>`. A gem method that takes the place of Mastodon's without
   calling it replaces the upstream method, so upstream fixes inside it
   (security fixes included) are silently dropped. The check finds every such
   instance method (`Account#name`), class method and scope (`Account.name`)
   automatically from
   `config/initializers/prepend_concerns.rb` and compares each upstream method
   body with the baseline in
   [`config/method_baselines.yml`](../../../config/method_baselines.yml):

   ```bash
   bin/check-method-drift /absolute/path/to/pristine-mastodon-v<TO_VERSION>
   ```

   It reports four kinds of problem:

   | Report | Meaning | Action |
   | --- | --- | --- |
   | Upstream changed | An upstream method the gem replaces changed in this range | Diff it (`git diff v<FROM_VERSION> v<TO_VERSION> -- <file>`), port the fix into the gem copy, add a spec |
   | No longer defines | Upstream renamed or removed a replaced method | The override may be dead or attached to the wrong method; fix the gem |
   | Now defines | Upstream added a method the gem recorded as gem-only | The gem now shadows new upstream behaviour; rename the gem method or call `super` |
   | Untracked / stale | The gem's overrides and the manifest disagree | Re-record after review |

   Every reported method becomes a **Needs fix** row. After resolving each one,
   re-record the baselines and commit `config/method_baselines.yml`:

   ```bash
   bin/check-method-drift /absolute/path/to/pristine-mastodon-v<TO_VERSION> --update
   ```

   The CI `override-drift` job runs the same check against the upstream tag
   in the gemspec's `mastodon_version_requirement`, and
   `spec/compatibility/method_baselines_spec.rb` fails when a replacing
   override is added without a baseline.

   The check covers `def`s and `attr_*` accessors in prepended modules. On
   the upstream side it only looks at instance methods defined directly in
   the host class's body, so a method moved into `class << self` or a nested
   class counts as removed. It hashes the exact method source, so any textual
   change (including whitespace inside heredocs) is reported.

   Limits: the check reads the upstream class's own file (for example
   `app/services/post_status_service.rb`). It does not follow methods that
   upstream defines in an included concern or a parent class, and it does not
   cover `class_eval` blocks or modules added with `include`. Review those
   by hand in step 3.

   Note that `before_action`s on an overridden controller action still run, so
   upstream fixes in those callbacks are inherited.

   Also check **callback ordering**: gem `class_eval`/`before_action`
   additions run *after* upstream callbacks unless they use
   `prepend_before_action`.

   Prefer refactoring these into small `super`-calling hooks when touched.

5. Also check, in the same diff range:

   - `app/chewy/` (gem copies replace these files — see Phase E.5).
   - `config/initializers/doorkeeper.rb` and `devise.rb` (the gem registers a
     Doorkeeper password grant in `engine.rb`).
   - `app/controllers/concerns/auth/` and `app/controllers/auth/` (the gem
     prepends session/token behavior).

6. Record the result in the report:

   ```markdown
   | Upstream file | Gem hook | Changed methods overlap gem? | Verdict (Compatible / Needs fix / Fixed) |
   | --- | --- | --- | --- |
   ```

Every **Needs fix** row becomes a Phase C task.

## Phase C — Gem changes & temporary wiring

1. A maintainer creates the release line from the head of `GEM_BASE_BRANCH`. It
   is protected at once: changes land by pull request, and it can't be deleted.

   ```bash
   cd newsmast_mastodon
   git fetch origin
   git push origin origin/<GEM_BASE_BRANCH>:refs/heads/<GEM_DEV_BRANCH>
   ```

   Make the upgrade on a work branch, and merge it by pull request into
   `GEM_DEV_BRANCH`:

   ```bash
   git fetch origin
   git switch --no-track -c <GEM_WORK_BRANCH> origin/<GEM_DEV_BRANCH>
   ```

2. Update the compatibility contract:

   - [ ] `lib/newsmast_mastodon/version.rb` → `VERSION = "<GEM_VERSION>"`
   - [ ] `newsmast_mastodon.gemspec` → `mastodon_version_requirement = "<TO_VERSION>"`
   - [ ] `README.md` compatibility section
   - [ ] `CHANGELOG.md` (`Unreleased` → new section; make sure every earlier
         gem patch release is also listed)

   Run the sync check to confirm all four agree:

   ```bash
   bundle exec rspec spec/compatibility/version_sync_spec.rb
   ```

3. Fix every **Needs fix** row from the Phase B.5 table (patched concerns,
   services, controllers, serializers) and add a spec for each upstream
   behavior the fix must preserve.

4. If upstream changed any `app/chewy/*` index the gem replaces, re-base the
   gem copy under `app/chewy/newsmast_mastodon/` onto the new upstream file and
   re-apply the fork-specific scopes (e.g. `without_banned`).
   `install.rake` copies these files over the host's `app/chewy/`.

5. Guard every gem migration (see Phase D). Run:

   ```bash
   bundle exec rspec spec/compatibility/migration_guard_spec.rb
   ```

6. **Temporarily** point the host Gemfile at the pushed work branch for integration,
   using the same repository defined in `GEM_REPO` from the Release intake block:

   ```ruby
   gem "newsmast_mastodon",
       git: "<GEM_REPO>",
       branch: "<GEM_WORK_BRANCH>"
   ```

   ```bash
   cd ../patchwork-mastodon && bundle install
   ```

7. Verify host-mode CI targets the intended release. The current workflow
   defaults to the upstream `v<mastodon_version_requirement>` tag when
   `host_mastodon_ref` is empty; provide a host repository and ref explicitly
   when testing a customized host snapshot.

> Because the host repo is an upstream snapshot, **every** Patchwork/Newsmast
> customization must be present in the gem. If a feature currently relies on a
> file that was previously committed to the host fork, that file must be moved
> into the gem (concern, override, rake task, or initializer) before release.

## Phase D — Database and boot (host)

0. Install first. The gem's installation guard
   (`lib/newsmast_mastodon/installation_guard.rb`) refuses to boot the app,
   including `db:migrate`, until the install marker and copied files exist:

   ```bash
   RAILS_ENV=development bin/rails newsmast_mastodon:install
   ```

   Check that the target database is really at `FROM_VERSION`:
   `bin/rails db:migrate:status | grep 'NO FILE'` must be empty on the new
   snapshot. Entries there mean the DB was migrated by a newer Mastodon. Use
   a different DB, or load the base branch's schema into a scratch DB:

   ```bash
   git show <BASE_BRANCH>:db/schema.rb > /tmp/schema-base.rb
   DB_NAME=<scratch_db> bin/rails db:create
   DB_NAME=<scratch_db> SCHEMA=/tmp/schema-base.rb bin/rails db:schema:load
   ```

1. Apply migrations against a **staging clone first**:

   ```bash
   bin/rails db:migrate
   ```

   Then `git diff <BASE_BRANCH> -- db/schema.rb` should show only changes
   caused by new upstream or gem migrations in this range.

   > No migration files may be added to the host repo. All schema changes
   > ship from the gem engine and must be idempotent.

2. Confirm no collision with columns that upstream may now ship natively:
   - `status_edits.quote_id`
   - `statuses.fetched_replies_at`
   - `statuses.local_only`
   - `announcements.notification_sent_at`
   - any column/table introduced by the upstream migrations collected above

   All gem migrations must be idempotent (`if_not_exists` / `column_exists?` /
   `table_exists?`); the `migration_guard_spec` enforces this in CI.

3. Build the frontend with the gem overrides installed in step 0:

   ```bash
   yarn i18n:extract --throws   # regenerate en.json; fails on a message ID with two texts
   yarn build:development       # or build:production
   ```

   The `frontend` job of the `Upgrade verification` workflow does the same with
   the production build. When it reports an intended translation, or a warning
   that an unmodified Mastodon prints too, add it under `frontend` in
   [`config/upgrade_policy.yml`](../../../config/upgrade_policy.yml). When it
   reports a gem file that is not in the production build, upstream renamed or
   stopped importing that file: move the override to where the code is now.

   After running install, `git status` in the host repo should show only the
   generated artifacts listed in the host modification policy.

4. Verify boot and version:

   ```bash
   bin/rails runner 'puts Mastodon::Version.to_s'
   ```

   Watch the log for the gem's runtime compatibility assertion. A mismatch
   between `Mastodon::Version` and the gem's `mastodon_version_requirement`
   warns in development/test and **aborts** in production.

> The `Upgrade verification` workflow rehearses step 1 with synthetic data: it
> upgrades databases from the previous release, the newest maintenance-line
> release, the newest release for the same Mastodon, and each release in
> [`config/deployed_releases.yml`](../../../config/deployed_releases.yml) to the
> checkout under test. A result speaks for a deployment only when `deployments` in its
> `summary.json` names it. Read the
> `verification-database-upgrade-*` evidence before migrating the staging clone. When it
> reports a change to existing data or to the schema's shape that upstream
> intended, add the printed key to `database_upgrade.allowed_changes` in
> [`config/upgrade_policy.yml`](../../../config/upgrade_policy.yml) with a
> reason, owner and expiry date. It doesn't replace the staging clone: its
> database is tiny, so it says nothing about locks or run time.

## Phase E — Verification gates

Steps 1 and 2 run the same way as the CI `test` and `host-integration` jobs. A
run only counts when
[`script/ci/check_spec_results.rb`](../../../script/ci/check_spec_results.rb)
accepts it. It fails on a nonzero RSpec exit, a suite where no example ran or
every example was pending, a host run that didn't boot Mastodon in strict
mode, a failed required regression, and any pending example that
[`config/upgrade_policy.yml`](../../../config/upgrade_policy.yml) doesn't
list. Pending host examples need an exception with a reason, owner and expiry
date, reviewed like code. Standalone pending reasons never excuse a host
example.

1. Gem suite (standalone):

   ```bash
   cd newsmast_mastodon
   mkdir -p tmp/spec-evidence
   NEWSMAST_SPEC_IDENTITY_PATH=tmp/spec-evidence/identity.json \
     bundle exec rspec --format progress --format json --out tmp/spec-evidence/results.json
   ruby script/ci/check_spec_results.rb --suite standalone --exit-code $? \
     --results tmp/spec-evidence/results.json --identity tmp/spec-evidence/identity.json
   ```

2. Gem suite against the upgraded core (strict host mode). Set the host up
   first, as CI does: point the host's Gemfile at this checkout, install the
   host bundle and the gem's files, and prepare a disposable test database.

   ```bash
   HOST=/absolute/path/to/patchwork-mastodon
   ruby script/ci/use_local_gem_in_host.rb "$HOST" "$PWD"
   (cd "$HOST" && bundle install && RAILS_ENV=test bin/rails newsmast_mastodon:install \
     && RAILS_ENV=test bin/rails db:prepare)

   mkdir -p tmp/spec-evidence
   BUNDLE_GEMFILE="$HOST/Gemfile" MASTODON_ROOT="$HOST" RAILS_ENV=test \
     NEWSMAST_STRICT_HOST_BOOT=1 NEWSMAST_SPEC_IDENTITY_PATH="$PWD/tmp/spec-evidence/identity.json" \
     bundle exec rspec --format progress --format json --out tmp/spec-evidence/results.json
   ruby script/ci/check_spec_results.rb --suite host --exit-code $? \
     --results tmp/spec-evidence/results.json --identity tmp/spec-evidence/identity.json \
     --expect-mastodon-version <TO_VERSION>
   ```

   `NEWSMAST_STRICT_HOST_BOOT=1` makes a failed host boot abort instead of
   falling back to the dummy app, which would otherwise mark every
   host-dependent example pending. The `use_local_gem_in_host.rb` edit and
   the installed files belong in a throwaway host worktree only; don't commit
   them to the host.

3. **Override drift check** — the gem vendors copies of upstream files. The
   drift manifest in [`config/override_baselines.yml`](../../../config/override_baselines.yml)
   must include every upstream file copied by
   [`lib/tasks/newsmast_mastodon/install.rake`](../../../lib/tasks/newsmast_mastodon/install.rake).
   Drift is detected by comparing the upstream file in the host snapshot
   against the recorded baseline. If upstream changed any tracked file in this
   range, re-base the vendored copy, then re-record the baseline.

   Tracked upstream override paths:
   - `app/javascript/mastodon/actions/compose.js`
   - `app/javascript/mastodon/reducers/compose.js`
   - `app/javascript/mastodon/features/compose/components/compose_form.jsx`
   - `app/javascript/mastodon/features/compose/containers/compose_form_container.js`
   - `app/javascript/mastodon/features/status/components/detailed_status.tsx`
   - `app/views/admin/shared/_status.html.haml`
   - `app/chewy/accounts_index.rb`
   - `app/chewy/statuses_index.rb`
   - `app/chewy/public_statuses_index.rb`

   Gem-only files (no upstream counterpart, `upstream: false`):
   - `app/javascript/mastodon/features/compose/components/federated_dropdown.jsx`
   - `app/javascript/mastodon/features/compose/containers/federated_dropdown_container.js`

   Run the check against a **clean** `v<TO_VERSION>` checkout (before
   `newsmast_mastodon:install` overwrites the files), or compare with
   `git show v<TO_VERSION>:<path>`:

   ```bash
   bin/check-override-drift /absolute/path/to/patchwork-mastodon
   ```

4. **Override-manifest completeness check** — confirm every upstream file
   copied by `install.rake` (frontend, views **and** Chewy) has a matching
   `upstream: true` entry in `config/override_baselines.yml`. New overrides
   added to the rake task must also be added to the manifest before the drift
   check can protect them.

5. **Chewy compatibility gate** — compare upstream `app/chewy/*` and Chewy
   gem/DSL changes in this release range against the gem copies under
   `app/chewy/newsmast_mastodon/`. Confirm custom scopes (e.g.
   `without_banned`) are still valid after `newsmast_mastodon:install`, and
   that `bin/tootctl search deploy` succeeds. The `search` jobs of the
   `Upgrade verification` workflow run that command on synthetic records, with
   Elasticsearch and OpenSearch, and check what each index and search returns.
   Both `verification-search-*` artifacts must say `passed`; `blocked` means the check did
   not run. Account search SQL in `account_search_concern.rb` is a copy the
   drift checks don't cover; `spec/integration/search_spec.rb` compares it with
   upstream's.

6. Concern/prepend ordering boot check — confirm no `already defined` /
   `NoMethodError` from `config/initializers/prepend_concerns.rb`.

7. Host core suite:

   ```bash
   cd patchwork-mastodon && bundle exec rspec
   ```

   Mastodon leaves out its browser and streaming tests by default. They need the
   built frontend, and Chromium from `yarn run playwright install chromium`:

   ```bash
   LOCAL_DOMAIN=localhost:3000 LOCAL_HTTPS=false bundle exec rspec spec/system --tag js --tag streaming
   ```

   The gem's own browser tests are in `spec/browser` of this repository: the composer,
   feeds, filters and search, accounts, and the admin pages that the gem changes. They
   also fail when the server answers with an error, a job fails, or anything is logged as
   an error. Run them from the host too:

   ```bash
   LOCAL_DOMAIN=localhost:3000 LOCAL_HTTPS=false \
     ruby <gem>/script/ci/run_host_core.rb --dir tmp/gem-browser --gem-browser 1
   ```

   [`config/override_tests.yml`](../../../config/override_tests.yml) names the tests of
   everything the gem changes in Mastodon. Add a line there with each new override: the
   gem's specs fail without one, or when a test it names is gone. Name the scenarios
   of [`config/features`](../../../config/features) that need it too
   ([guide](../../ci/features.md)).

   CI's four `host-core-part` jobs run all of these for a clean Mastodon with the gem
   installed, and `host-core` checks that nothing was left out. When a browser test fails,
   the `screenshots` folder of the `verification-host-core-part-browser` artifact
   (`verification-host-core-part-gem-browser` for the gem's tests) shows what the browser
   did. For the gem's tests it also has a recording, for
   `yarn run playwright show-trace FILE`.
   The `verification-host-core` artifact must say `passed`. When an example
   fails because the gem changes that behaviour on purpose, list it under
   `host_core.known_failures` in
   [`config/upgrade_policy.yml`](../../../config/upgrade_policy.yml) with a
   reason, owner and expiry date. Anything else is a regression to fix. An
   example that covers an advisory or a fix by name can't be listed.

   The `regressions` job runs the tests of this release's changes on the
   previous Mastodon and on the target. Its `verification-regressions`
   artifact has both results and the resolved impact matrix (`impact.md`).

8. Manual smoke checklist. [Exploring an upgrade](./ai-exploration.md) covers
   most of it with a browser, by an AI assistant or by hand:
   - [ ] Login / session (web)
   - [ ] Login with 2FA enabled
   - [ ] LDAP / PAM / SSO login (if enabled for this deployment)
   - [ ] OAuth token issuance (Doorkeeper password grant)
   - [ ] Account registration via `POST /api/v1/accounts` (with and without
         `SSO_ACCOUNT_SIGN_UP`)
   - [ ] Password change / reset flow
   - [ ] Post create / edit / draft create & publish
   - [ ] Double-submit of a post with the same `Idempotency-Key`
   - [ ] Local-only post behavior
   - [ ] Custom feeds / timelines (home, public, tag, list, account)
   - [ ] Banned-keyword filtering and search (`without_banned`)
   - [ ] Admin authentication / dashboard (incl. a disabled moderator is denied)
   - [ ] Deep links (`apple-app-site-association`, `assetlinks.json`)
   - [ ] One check per upstream **Security** entry collected for this cycle

9. Classify any failure as:
   - [ ] Environment/infrastructure (missing services, credentials, tooling)
   - [ ] Regression in the upstream snapshot for this version
   - [ ] Regression in patched gem behavior
   - [ ] Vendored-override drift

## Phase RELEASE — Tag the gem

Only after all Phase E gates pass and the upgrade pull request is merged into
`<GEM_DEV_BRANCH>`:

1. Confirm the consumer-facing deliverables, so any Mastodon `<TO_VERSION>`
   instance can install the gem without extra help:
   - [ ] `README.md` contains "`<GEM_VERSION>` is the first gem release for
         Mastodon `<TO_VERSION>`" or the appropriate patch mapping or pin
         (checked by `version_sync_spec`).
   - [ ] `CHANGELOG.md` section for `<GEM_VERSION>` lists upstream-driven fixes
         and any new migrations / install steps.
   - [ ] Host install snippet is still accurate:

     ```ruby
     gem "newsmast_mastodon",
         git: "<GEM_REPO>",
         tag: "v<GEM_VERSION>"
     ```

     ```bash
     bundle install
     bin/rails newsmast_mastodon:install
     bin/rails db:migrate
     yarn build:production
     ```

2. Check that the `<GEM_VERSION>` entry in `CHANGELOG.md` has the release date. If
   not, correct it through a PR into `<GEM_DEV_BRANCH>`; require green CI.
3. Check that CI passed on the merged commit, then tag it, per
   [`release.md`](./release.md#5-release-procedure):

   ```bash
   git checkout <GEM_DEV_BRANCH> && git pull --ff-only
   git tag -s v<GEM_VERSION> -m "Release v<GEM_VERSION>"
   git push origin v<GEM_VERSION>
   ```

4. Confirm the `Verify release tag` workflow passed for `v<GEM_VERSION>` and
   created its GitHub Release. The gem is not published to RubyGems.

## Phase F — Pin & ship to staging (host)

1. Replace the temporary branch source with the release tag pin:

   ```ruby
   gem "newsmast_mastodon",
       git: "<GEM_REPO>",
       tag: "v<GEM_VERSION>"
   ```

   ```bash
   bundle install
   ```

2. Before committing, check that the host differs from the upstream tag only
   by generated artifacts. Run this from the gem checkout:

   ```bash
   bin/check-host-diff /path/to/host --upstream v<TO_VERSION> \
     --release v<GEM_VERSION> --reference /path/to/clean-host
   ```

   The candidate is never modified. Each violation is printed with its path
   and the reason.

   What may differ:
   - `Gemfile`: exactly the one release pin, and nothing else.
   - `Gemfile.lock`: the engine resolved from the approved repository at the
     release tag. Bundler records the annotated tag's object ID as `revision:`,
     not the commit it points to; the check accepts either.
   - `db/schema.rb`, and model schema annotations (model code itself may not
     change).
   - `.newsmast_mastodon_installed`.
   - `en.json`.
   - The files `newsmast_mastodon:install` copies, which must match the
     release tag byte for byte.

   The comparison covers the host's committed, staged, unstaged and untracked
   files, deletions, mode changes and symlinks.

   `--reference` is a second host generated the same way, from the same
   upstream tag and gem tag, in a clean environment with the same Ruby, Node
   and Bundler. The generated files must match it byte for byte, apart from
   the install marker's timestamp. Without `--release`, the check runs in
   development mode: local `path:` pins are accepted, and generated files are
   checked only for shape. CI runs that mode in `host-integration`.

3. Commit, push `<UPGRADE_BRANCH>`, deploy `csidnet-<TO_VERSION>-staging`.
4. Run the [staging checks](staging-checks.md), then the rest of the smoke
   checklist by hand.
5. Record the decision on staging in the go/no-go record
   ([step 6](staging-checks.md#6-decide-on-staging)), and add `decision.md` to
   your report.

## Phase G — Production

1. Complete the production part of the go/no-go record
   ([step 7](staging-checks.md#7-decide-on-production)): restore rehearsal,
   backup, rollback owner and steps, restart steps, and a separate go decision.
   Don't deploy while `check --stage production` reports anything.
2. Deploy `csidnet-<TO_VERSION>-production`.
3. Confirm the deployment
   ([step 8](staging-checks.md#8-confirm-the-production-deployment)). If it is
   blocked, the rollback owner decides.
4. Record deployment time and any issues in the report.

---

## High-risk watchlist (every release)

- [ ] Upstream **security fixes** inside methods the gem overrides (Phase B.5).
- [ ] **Replaced methods** in the gem (Phase B.5 step 4,
      `bin/check-method-drift`) — they silently drop upstream fixes made
      inside the replaced method.
- [ ] Auth stack: Devise / Doorkeeper / session strategy / 2FA / token flow
      changes (the gem registers a Doorkeeper password grant in `engine.rb`
      and prepends session/token controllers).
- [ ] Controller/service signature changes where gem concerns prepend/override.
- [ ] Model API changes affecting patched `Status`, `Quote`, `MediaAttachment`,
      `User`, `Account`, `Tag`, `Notification` concerns.
- [ ] Serializer/autoload constant changes that break gem namespace loading.
- [ ] Migration collisions where gem columns may already exist in core schema.
- [ ] Upstream changes to any **vendored** frontend/view/Chewy file (drift check).
- [ ] Override-manifest mismatch: any upstream file copied by `install.rake`
      but missing from `config/override_baselines.yml` reduces drift-check
      coverage.
- [ ] Ruby version bumps outside the gemspec `required_ruby_version` range.
- [ ] Upstream security hardening that changes request validation, federation,
      or URL checks.

## Rollback

Because the host branch is an upstream snapshot, rollback does not require
reverting merged code.

- [ ] Abandon `<UPGRADE_BRANCH>` if the release is blocked.
- [ ] Restore the database from the pre-migration backup snapshot.
- [ ] Re-pin the host Gemfile to the last known-good release tag and `bundle install`.
- [ ] Re-point deploy configuration to the last known-good branch/tag.
- [ ] Record the rollback reason and remediation tasks in the report.
