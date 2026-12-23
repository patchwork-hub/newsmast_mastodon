# Failure cases

What must be blocked, and the test that shows it is. This is the review of plan
item E3, step 3, on 2026-12-16. The tests run in CI's `test` job.

## Cases

Paths are under `spec/script/`. **New** marks a test this review added.

| Item | Blocked | Test |
| --- | --- | --- |
| A1 | Missing report, empty or all-pending suite, failed boot, nonzero exit, new or expired pending example, skipped required job, per event | `ci/spec_results_spec.rb`, `ci/required_jobs_spec.rb` |
| A1 | A report cut off while RSpec wrote it | **New** in `ci/spec_results_spec.rb` |
| A1 | A removed or skipped case, a missing browser or search report, results of another commit, a new feature flag without a feature, a weaker requirement without a reason | `ci/check_feature_coverage_spec.rb` |
| A2 | A green older commit, a cancelled rerun, another workflow, a moved tag | `release/ci_evidence_spec.rb` |
| A2 | A planned job that never ran, such as OpenSearch, a host part or a database; evidence without a field of its origin, or of another run, attempt or pull request; a missing or failed Security run | `release/ci_evidence_spec.rb`, `release/release_matrix_spec.rb` |
| A2 | A GitHub Release that doesn't wait for that evidence | **New** `ci/repository_rules_spec.rb` |
| A3 | An extra file, hand edit, stale override, changed model or wrong lockfile revision | `upgrade/host_diff_spec.rb` |
| B1 | Invalid versions, interrupted writes, a second command at once, changed inputs, a dirty tree | `upgrade/cli_spec.rb` |
| B2 | A conflicting work tree, an unverified service, a failed pristine check | `upgrade/work_guard_spec.rb`, `upgrade/service_identity_spec.rb`, `upgrade/cli_spec.rb` |
| B2 | A second `prepare` that changes the result | **New** `upgrade/fetch_step_spec.rb`, and in `upgrade/cli_spec.rb` |
| B2 | A command that publishes, deploys, or deletes a branch or tag | **New** in `upgrade/cli_spec.rb` |
| B3 | Failures and stale results that disappear on resume, secrets in reports | `upgrade/evidence_spec.rb` |
| B3 | A missing service that disappears on resume, a changed historical report | **New** in `upgrade/cli_spec.rb` |
| C1 | Duplicates, an all-clear from an incomplete feed | `upstream/` |
| C1 | A duplicate issue, lost notes, or a write to somebody else's issue | `upstream/write_release_issues_spec.rb` |
| C2 | A renamed method, changed arguments under `super`, an indirect import, an unmapped advisory | `upgrade/impact_matrix_spec.rb` |
| C3 | An edited local report, or a local run, that counts as evidence | **New** in `upgrade/cli_spec.rb` and `ci/repository_rules_spec.rb` |
| D1 | Lost rows, a wrong owner, a pending migration, each on its own | `upgrade/database_upgrade_spec.rb` |
| D1 | An upgrade that started from or ended at another commit, or upgraded data that the app can't use | `upgrade/database_upgrade_spec.rb` |
| D1 | A deployed release that nobody confirmed, or whose commit isn't the tag's | `upgrade/starting_points_spec.rb` |
| D2 | A broken import, translation drift, a failed index deployment, a wrong search result | `upgrade/verification_spec.rb` |
| D3 | A required example that didn't run, whatever else passed | `upgrade/coverage_spec.rb` |
| E1 | A failed release, a moved tag, an unexpected file, a local gem | `release/host_pin_spec.rb` |
| E1 | A release that reaches `main` past its rules, or with other commits than the release | `release/sync_main_spec.rb` |
| E2 | A mismatched deployment, a failed smoke test, a missing approval | `staging/` |
| All | Write access for a workflow that wasn't approved for it | **New** `ci/repository_rules_spec.rb` |

Each new safeguard was broken on purpose once, and its test failed.

## GitHub's rules

| Required on a release branch | Reported by | Ruleset |
| --- | --- | --- |
| `ci-ok`, which needs every CI job, the upgrade verification and the staging smoke rehearsal | GitHub Actions | `release-branches.json` |
| `CodeQL`: no new high-severity alert or error | GitHub code scanning | `release-branches-security.json` |
| `dependency-review`, `lint-workflows` | GitHub Actions | `release-branches-security.json` |

- **Each check counts only from the app that runs it.** Until 2026-12-16 the rule
  accepted `ci-ok` from any source: anyone with write access, or a tool using their
  token, could post it without CI having run.
- **`CodeQL` isn't the `codeql` job.** The job passes when the analysis ran,
  whatever it found. On
  [#66](https://github.com/patchwork-hub/newsmast_mastodon/pull/66) it passed while
  `CodeQL` reported a high-severity alert.
- **`bundler-audit` isn't required.** A new advisory for a gem we already use would
  block every pull request, related or not. It still runs on each one and weekly.
- **The security checks don't apply to creating a release branch**, because `CodeQL`
  reports only on pull requests. `ci-ok` does.

An admin applies changes to these files with `script/ci/apply_rulesets.sh`.

`main` takes changes only by pull request, with `ci-ok` green (`main.json`). **Nobody
is excepted, admins and the release job included**: most direct pushes to `main` came
from admins. The release job opens a pull request instead.
