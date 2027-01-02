# CI Jobs

This repository uses multiple CI jobs for quality, compatibility, and security.

| Workflow | Job | Purpose | Requirements |
| --- | --- | --- | --- |
| `CI` | `changelog-policy` | Ensures changes that touch code/workflows update `CHANGELOG.md`. | Pull requests and pushes to main; passes without checking when the PR has the `no-changelog` label. |
| `CI` | `lint` | Runs RuboCop for style and static checks. | Ruby 3.3, 3.4, 4.0 matrix. |
| `CI` | `api-contract` | Verifies route/controller/Postman docs sync via `bundle exec rake api:verify`. | No external services required. |
| `CI` | `test` | Runs main RSpec suite (sqlite mode by default) and uploads coverage artifacts. | Redis service; Ruby 3.3, 3.4, 4.0 matrix. |
| `CI` | `test-postgres-subset` | Validates targeted model specs against real Postgres schema bootstrap. | Postgres + Redis services; Ruby 3.4. |
| `CI` | `compatibility` | Runs upgrade-safety and version-sync compatibility specs. | Ruby 3.4. |
| `CI` | `override-drift` | Compares the upstream files the gem overrides with upstream Mastodon at the gem's target version (`config/override_baselines.yml`). | Runs on every PR and push; no services. |
| `CI` | `host-integration` | Installs this checkout into upstream Mastodon at the target version, runs `newsmast_mastodon:install` and the gem's migrations, re-runs them with `newsmast_mastodon:repair_migrations` to check they can run twice, then runs the full spec suite in host mode. | Postgres + Redis services; host's Ruby version. Runs on every PR and push. |
| `CI` | `verification-scope` | Decides whether the upgrade verification and the staging rehearsal apply (`script/ci/verification_scope.rb`). On a pull request it also runs the quick checks that the long jobs wait for, see below. | No services. |
| `CI` | `upgrade-verification / database-upgrade` | Upgrades a database with data in it from released versions: one job per release that `script/upgrade/starting_points.rb` picks, see below. | Skipped when out of scope, see below. Postgres + Redis services. |
| `CI` | `upgrade-verification / frontend` | Builds the production frontend with the gem installed and checks translations, types and JavaScript tests. | As above; Node.js. |
| `CI` | `upgrade-verification / search` | Deploys the search indexes and checks what each search returns, also after posts were added and after a [rebuild with malformed old records](../testing/search.md). | As above; Elasticsearch and OpenSearch. |
| `CI` | `upgrade-verification / regressions` | Runs the tests that cover this Mastodon release's changes on the previous and the target version, and resolves the impact matrix from the results. | As above. |
| `CI` | `upgrade-verification / host-core-part` | Four parallel jobs. `specs-1` and `specs-2` each run half of Mastodon's own specs with the gem installed. `browser` runs Mastodon's browser and streaming tests, and `gem-browser` the gem's own browser tests (`spec/browser`). | As above; Node.js, and Chromium for the two browser jobs. |
| `CI` | `upgrade-verification / host-core` | Merges the results of the four parts, and is blocked when a part or a process is missing. | As above; no services. |
| `CI` | `staging-smoke / rehearse` | Runs the staging smoke checks and the live API checks against a production-mode Mastodon with the gem installed, and at the same time the [federation checks](../testing/federation.md) between two more. | As above; Node.js, OpenSearch and nginx. |
| `CI` | `frontend-reuse / check` | Builds the tests' frontend in one clean Mastodon, reuses it in a second one, and checks that both are the same. | Only for pull requests that change what the reuse depends on, see below. Postgres + Redis services; Node.js. |
| `CI` | `feature-coverage` | Checks that the other jobs have shown every registered feature to work, and reports it, see [features.md](features.md). | Skipped when the upgrade verification is; reads the other jobs' artifacts. |
| `CI` | `ci-ok` | Aggregates required CI jobs into one stable merge gate. | Runs after required CI jobs complete. |
| `Deliberate faults` | `check` | Breaks the gem on purpose and fails when the tests of a critical feature don't notice, see [deliberate-faults.md](../testing/deliberate-faults.md). | Not required. Weekly, by hand, and for pull requests that change the check itself. Postgres + Redis services. |
| `Security` | `dependency-review` | Detects risky dependency changes. | Pull requests, and pushes to main (compares the commit before the push with the pushed commit). |
| `Security` | `bundler-audit` | Scans resolved gem dependencies against RubySec advisories. | PR, push to main, and weekly schedule. |
| `Security` | `lint-workflows` | Lints workflows and composite actions with `actionlint` and `zizmor`, including zizmor's online audits (impostor or mismatched action SHAs). | PR, push to main, and weekly schedule. |
| `Security` | `codeql` | Runs scheduled and event-driven Ruby CodeQL static analysis. | `security-events: write` permission. |

## Checks before the long jobs

`host-integration`, `upgrade-verification`, `staging-smoke` and `frontend-reuse` start only once
`verification-scope` has passed. On a pull request that job also checks the
changelog entry (`script/ci/changelog_policy.rb`), the [feature list](../../FEATURES.md)
and PR impact entry (`script/ci/feature_catalog.rb`), the release flow
(`script/ci/check_release_flow.rb`), and that no spec is focused and the test
manifests can be read (`script/ci/preflight.rb`). A pull request that fails one
of them starts none of the long jobs, and `ci-ok` names the check that failed.
Pushes and manual runs skip these checks, so a release branch is always verified
in full.

## Upgrade verification

`CI` calls `.github/workflows/upgrade-verification.yml`, and `ci-ok` and the
release check need its jobs. They take about ten minutes, so
`script/ci/verification_scope.rb` leaves them out when a pull request only
touches documentation or repository settings, and on `main`, which only
receives verified releases. Any other file runs them, and so does every push
to a `mastodon-X.Y.Z` branch. `ci-ok` accepts the skip only with that answer.

The specs of `regressions` and `host-core-part` need a built frontend.
`.github/actions/test-frontend` builds it once and keeps it in the cache. The key
covers every file of the Mastodon checkout with the gem installed, except those
listed in the action's `build_key.sh`. To force a new build, delete the caches
that start with `test-frontend-`. `frontend` and `staging-smoke` never use it.

`frontend-reuse` tests both paths of that action in real Mastodon checkouts: the
saved files must stay unchanged, Rails must make the same assets without Vite and
without a database, the same pages must load the same files, a build without one of
Vite's manifests must be refused, and a changed input must give another key. It
runs for pull requests that change the action, its key, the installer or the
workflows (`FRONTEND_REUSE` in `script/ci/verification_scope.rb`), and every week.
A push skips it, because the pull request already ran it.

`database-upgrade` starts from the release for the previous Mastodon, the newest
one of a maintenance line, the newest one for the same Mastodon (an update of only
the gem), and every release in `config/deployed_releases.yml`. A release that is
several of these runs once. Each job checks the commits it started from and ended
at, because a branch keeps the last release's version, and then uses the upgraded
data: it shows old accounts and registers new ones, with and without an owner. Its
`summary.json` names both commits and, under `deployments`, the deployments it
speaks for. That list is empty while no operator has confirmed what is deployed, see
section 7 of the [release runbook](../internal/mastodon-upgrade/release.md). It
speaks for the deployment's gem and Mastodon version on an unmodified Mastodon: a
change that only the real host has isn't rehearsed.

Run the `Upgrade verification` workflow manually to rehearse an upgrade from
another release tag, also one for the same Mastodon. A manual run never counts for
a release.

## Feature coverage

`feature-coverage` runs after the jobs above, also when one of them failed, and
under the same conditions. It fails when a feature in `config/features` has no
evidence from this run. [features.md](features.md) says what blocks and what to do
about it.

## Host pin

The manual `Prepare host pin` workflow prepares the host's pull request for a
release, with read-only access. See section 7 of the
[release runbook](../internal/mastodon-upgrade/release.md). Pull requests that
change it or its generation script rehearse it with the newest release. It isn't
part of `ci-ok`.

## Staging smoke rehearsal

`Staging smoke rehearsal` runs the [staging checks](../internal/mastodon-upgrade/staging-checks.md)
against a production-mode Mastodon with this checkout installed. `CI` calls it
under the same conditions as the upgrade verification, and `ci-ok` and the release
check need it. It can also be run by hand. It takes a health sample of that host
too, and checks that its report can't start a go/no-go record. It never contacts a
deployed host.

The same job then sends the requests of the API collection to that host and checks
what they change. See the
[API guide](../testing/api-validation-and-system-testing.md).

## Required security checks

A pull request into a release branch also needs `dependency-review`,
`lint-workflows` and `CodeQL`. `CodeQL` is GitHub's own check: it fails on new
alerts, while the `codeql` job only shows that the analysis ran. `bundler-audit`
isn't required, because a new advisory would block unrelated pull requests.

## Host integration

`host-integration` runs on every pull request and push to `main`, and is part
of `ci-ok`. By default it uses `mastodon/mastodon` at
`v<mastodon_version_requirement>` from the gemspec. It:

1. rewrites the host `Gemfile` to load this checkout
   (`script/ci/use_local_gem_in_host.rb`) and runs `bundle install`;
2. runs `bin/rails newsmast_mastodon:install`;
3. runs `db:prepare`, which also runs the gem's migrations after loading the
   host schema (`NewsmastMastodon::SchemaLoadMigrations`);
4. runs `bundle exec rspec` from the gem with `MASTODON_ROOT` set, so specs
   that call `require_host!` run instead of being skipped.

To test against another host, such as a Patchwork deployment branch, run the
`CI` workflow manually and set `host_mastodon_repo` and `host_mastodon_ref`.

### Running host mode locally

```bash
git clone --depth 1 --branch v4.6.5 https://github.com/mastodon/mastodon.git ../mastodon-host
ruby script/ci/use_local_gem_in_host.rb ../mastodon-host .
cd ../mastodon-host
bundle install
RAILS_ENV=test bin/rails newsmast_mastodon:install
RAILS_ENV=test bin/rails db:prepare
cd ../newsmast-mastodon
BUNDLE_GEMFILE=../mastodon-host/Gemfile MASTODON_ROOT=../mastodon-host RAILS_ENV=test bundle exec rspec
```

## Performance

The `CI performance` workflow measures how long CI takes. See
[CI performance](performance.md).
