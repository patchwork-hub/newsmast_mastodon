# Features and the tests that show they work

`config/features` lists what this gem has to do. Each file is one feature with
its scenarios, and each scenario names the tests that show it works. The
`feature-coverage` job of `CI` compares that list with what the other jobs really
ran, and says what passed, failed or never ran. `ci-ok` and the release check
need it.

The [central feature list](../../FEATURES.md) is generated from the registry.
Run `ruby script/ci/feature_catalog.rb --write` after edits and add a new impact
entry on every PR. The required `verification-scope` job checks both on the proposed
merge, even for documentation, release PRs and PRs with `no-changelog`.
It matches changed feature files and registered controllers, services and workers to area IDs.
Reviewers must verify the description and coverage of other paths.

## What blocks

The job fails, and lists each reason, when:

- a case failed, was skipped, is missing or has a name that several tests share;
- a suite has no report, its job failed, or it ran another commit or with other
  features;
- a test is skipped in every suite that has it, registered or not;
- something has no feature: a route, service, worker, setting or changed class;
- a class of Mastodon that the gem changes is gone, or doesn't have the change;
- a pull request requires less than before without a reason, or its base can't be
  read;
- an ID is used twice, or the registry has another mistake;
- a known gap has expired.

It doesn't fail for a known gap until the day after its date. The report lists
under "To look at, without blocking":

- gaps that expire in the next 30 days. Close them in time: from the day after,
  every pull request and release fails, not only the one that is about them;
- changes of Mastodon that aren't in effect, where that is accepted for now;
- jobs that failed or were cancelled, and passed when they were run again. Find
  out why before you trust the result.

The job is skipped together with the upgrade verification: for a pull request that
only touches documentation or repository settings, and for `main`. A run that you
start by hand against another Mastodon needs every feature to work there too. Such
a run never counts for a release.

To fix a failure, fix the test or the code first. Change the registry only when
the requirement itself changed. When a job stopped for a reason of its own, such as
a lost runner, run it again: `feature-coverage` then runs again too.

## What is where

| File | What it says |
| --- | --- |
| `config/features/<feature>.yml` | A feature, its scenarios and the tests of each. |
| `config/feature_suites.yml` | The suites, their environments, and which CI artifact has their results. |
| `config/feature_changes.yml` | Why a scenario requires less than it did before. |
| `config/override_tests.yml` | The tests of each class and file of Mastodon that the gem changes, and the scenarios that need the change. |
| `config/upgrade_coverage.yml` | The areas that an upgrade can affect, and the scenarios that show they work. |

## A feature

```yaml
id: drafts                    # the name of the file
title: Drafts
owner: "@TheNewsmastFoundation/newsmast"
criticality: critical         # critical, high or normal
covers:                       # what belongs to it
  routes:
    drafted_statuses: [ index, create, publish ]
scenarios:
  - id: DRAFT-002
    expected: A rejected publish preserves the draft, its text and its attachments.
    required_suites: [ host_request ]
    cases:
      - id: DRAFT-002.1
        suite: host_request
        file: spec/requests/drafted_statuses_spec.rb
        name: "DraftedStatuses … keeps the draft when it is rejected for no content"
```

- `name` is the whole name of the test, as RSpec or Vitest reports it. A smoke
  check, a live API check, a federation check and a search check have a name but no file.
- Every suite in `required_suites` needs a case, a gap, or both when its tests
  show only a part of what is expected:

  ```yaml
      gaps:
        - suite: host_request
          reason: No test calls this yet.
          expires: 2027-03-31
  ```

  The report lists a gap until it is closed, and as a finding once it has
  expired. The feature's owner has to close it, unless it names another `owner`.
  A pull request that adds a gap needs an entry in `config/feature_changes.yml`,
  and a critical scenario can't get one: it needs a test. The gaps that critical
  scenarios had before this rule can get more time, with an entry too.
- IDs are never reused, not even when a scenario is gone.
- `covers` has `routes`, `services`, `workers`, `flags` (settings that turn
  something on or off) and `modules` (what a running Mastodon has from the gem
  that `config/override_tests.yml` can't list).

## Adding or changing something

- **A new route, service, worker or setting:** add it to `covers` of a feature.
  `spec/compatibility/features_spec.rb` fails for a service, worker, setting or
  changed class without one. Routes are only known in a running Mastodon, so
  `feature-coverage` checks those.
- **A renamed test:** change its `name` too. The same spec fails when a name
  doesn't exist in a file that it has loaded.
- **Less than before:** a removed scenario or case, another expected result,
  another test, a gap and so on needs an entry in `config/feature_changes.yml`
  with the reason. The report compares a pull request with the commit it starts
  from, which the pull request can't change.

## The report

It is on the summary page of the `CI` run, and in the `feature-report` artifact
as `feature-report.md` and `feature-results.json`. For each case it has the
scenario, suite, environment, status, duration, services, the commits of the gem
and of Mastodon, the run and its attempt, and a link to the job. For a pull request
it also lists the scenarios that were added, changed and removed.

| Status of a case | Meaning |
| --- | --- |
| `passed`, `failed` | The test ran. |
| `skipped` | The test was skipped or is pending. |
| `missing` | The suite ran, but not this test: it is gone, renamed or never started. |
| `ambiguous` | Several tests have this name. |
| `not_run` | There are no usable results of the suite. |
| `unaccepted` | The test passed, but its results don't count: the job failed, didn't accept them itself, or ran another commit. The findings say which. |

A scenario passed only when every case passed in every environment and it has no
gap. The test's name in its source doesn't count, only a result.

For the changed classes and files of Mastodon, the report looks up the tests of
`config/override_tests.yml` in the results, and checks that the change is in effect
in the tested Mastodon. A change that depends on a setting, or on a class that only
some versions have, names it in `applies_when`. One that should work but doesn't can
have `not_in_effect` with a `reason` and a date in `expires`, and needs an entry in
`config/feature_changes.yml`.

To write the report on your machine, download the artifacts of a run, each into
a directory with its name:

```bash
gh run download RUN_ID --dir evidence
ruby script/ci/feature_report.rb --evidence evidence --output report --base "$(git rev-parse origin/mastodon-4.7.7)"
```
