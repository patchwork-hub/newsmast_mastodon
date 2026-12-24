# CI performance

The `CI performance` workflow measures CI every week and on demand. The report is
in the summary of its run, and the `ci-performance` artifact has the times of
every run and job as JSON. It only reads. Locally, with `gh auth login`:

```bash
ruby script/ci/performance_report.rb --repo patchwork-hub/newsmast_mastodon
```

It reads the newest runs of `ci.yml` until each group has 20 comparable ones, but
at most 150 runs. Use `--since YYYY-MM-DD` to measure only what came after a
change to CI. GitHub only offers and schedules a workflow that is on `main`, so
until a release has brought it there, run the script locally.

## Groups

| Group | Runs |
| --- | --- |
| Code pull requests | `verification-scope` passed, and the upgrade verification ran. |
| Documentation pull requests | `verification-scope` passed and left the upgrade verification out. |
| Release pushes | Pushes to a `mastodon-X.Y.Z` branch. |

Other runs are counted but not measured: manual runs, pushes to `main`, and pull
requests that stopped before their scope was known, such as one with an invalid
changelog.

Times come only from runs that passed at the first attempt. Failed, cancelled and
repeated runs are counted next to them. With fewer than 20 runs, p95 is the slowest
one, so don't draw conclusions from it.

## Times

| Time | From the creation of the run until |
| --- | --- |
| First feedback | The first failed job, or `host-integration` passed: the first job that runs the gem's features in a real Mastodon. |
| Until `ci-ok` | `ci-ok` finished. |
| Until the last security check | The last check that `.github/rulesets/release-branches-security.json` requires finished. `CodeQL` counts only on pull requests, because GitHub doesn't report it on pushes. |

"Job time" adds up the running time of CI's jobs, as a measure of cost. "Waiting
for a runner" is the time from when the jobs that a job needs were done until it
started. Jobs run side by side, so their times don't add up to how long a run took.

## Reuse of the frontend build

A run is `warm` when every job that needs the tests' frontend build reused a saved
one, `cold` when every job built it, and `mixed` otherwise. The step "Reused the
saved frontend build" records it: it runs only after a reuse. Runs from before that
step was added are `unrecorded`.

The `Frontend reuse` workflow tests that a reused build is as good as a new one.
See [CI jobs](jobs.md#upgrade-verification).

## Changes made because of the measurements

One change at a time. Keep it only if CI gets faster without losing a check, and
revert it if p95 or the job time gets worse without a benefit. Compare similar
runs with `--since`.

### Federation checks next to the smoke checks

Before (24 December 2026, medians of the 8 passed runs since the federation checks
were added):

| Measured | Time |
| --- | --- |
| Until `ci-ok` | 6m 50s |
| Until `staging-smoke / rehearse` finished, the last job in all 8 | 6m 06s |
| Until `upgrade-verification / host-core` finished, usually the second to last | 4m 29s |
| Job time | 50m 36s |

The federation checks waited until the smoke and live API checks were done, although
they don't depend on them. Those take about 70 seconds, mostly waiting for the
search index. Now both run at the same time in the same job, so no other runner is
needed and no check is left out.

The other ideas weren't worth a change at that time:

| Idea | Measured |
| --- | --- |
| Shorter queues | Jobs waited 7 to 13 seconds (median) for a runner. |
| One build of the tests' frontend | 7 of the 8 runs reused the saved build in all five jobs. |
| Another split of Mastodon's specs | `specs-1` and `specs-2` ran for 3m 45s and 3m 51s (median). |
