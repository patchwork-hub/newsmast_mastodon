# Features and the tests that show they work

`config/features` lists what this gem has to do. Each file is one feature with
its scenarios, and each scenario names the tests that show it works. The
`feature-report` job of `CI` compares that list with what the other jobs really
ran, and says what passed, failed or never ran.

The report doesn't block anything yet. `ci-ok` doesn't wait for it, and a problem
of the job itself doesn't fail the run.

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
  check and a search check have a name but no file.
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
- IDs are never reused, not even when a scenario is gone.
- `covers` has `routes`, `services`, `workers`, `flags` (settings that turn
  something on or off) and `modules` (what a running Mastodon has from the gem
  that `config/override_tests.yml` can't list).

## Adding or changing something

- **A new route, service, worker or setting:** add it to `covers` of a feature.
  `spec/compatibility/features_spec.rb` fails for a service, worker, setting or
  changed class without one. Routes are only known in a running Mastodon, so
  the report names those.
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
and of Mastodon, the run and its attempt, and a link to the job.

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
`config/override_tests.yml` in the results. It also says when a change is
declared, but isn't in effect in the tested Mastodon. A change that depends on a
setting names it in `applies_when`.

To write the report on your machine, download the artifacts of a run, each into
a directory with its name:

```bash
gh run download RUN_ID --dir evidence
ruby script/ci/feature_report.rb --evidence evidence --output report --base "$(git rev-parse origin/mastodon-4.7.7)"
```
