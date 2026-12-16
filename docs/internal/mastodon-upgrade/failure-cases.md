# Failure cases

What must be blocked, and the test that shows it is. This is the review of plan
item E3, step 3, on 2026-12-16, for maintainers to read before more checks become
required. The tests run in CI's `test` job.

## Cases

Paths are under `spec/script/`. **New** marks a test this review added.

| Item | Blocked | Test |
| --- | --- | --- |
| A1 | Missing report, empty or all-pending suite, failed boot, nonzero exit, new or expired pending example, skipped required job, per event | `ci/spec_results_spec.rb`, `ci/required_jobs_spec.rb` |
| A1 | A report cut off while RSpec wrote it | **New** in `ci/spec_results_spec.rb` |
| A2 | A green older commit, a cancelled rerun, another workflow, a moved tag | `release/ci_evidence_spec.rb` |
| A2 | A GitHub Release that doesn't wait for that evidence | **New** `ci/repository_rules_spec.rb` |
| A3 | An extra file, hand edit, stale override, changed model or wrong lockfile revision | `upgrade/host_diff_spec.rb` |
| B1 | Invalid versions, interrupted writes, a second command at once, changed inputs, a dirty tree | `upgrade/cli_spec.rb` |
| B2 | A conflicting work tree, an unverified service, a failed pristine check | `upgrade/work_guard_spec.rb`, `upgrade/service_identity_spec.rb`, `upgrade/cli_spec.rb` |
| B2 | A second `prepare` that changes the result | **New** `upgrade/fetch_step_spec.rb`, and in `upgrade/cli_spec.rb` |
| B2 | A command that publishes, deploys, or deletes a branch or tag | **New** in `upgrade/cli_spec.rb` |
| B3 | Failures and stale results that disappear on resume, secrets in reports | `upgrade/evidence_spec.rb` |
| B3 | A missing service that disappears on resume, a changed historical report | **New** in `upgrade/cli_spec.rb` |
| C1 | Duplicates, an all-clear from an incomplete feed | `upstream/` |
| C2 | A renamed method, changed arguments under `super`, an indirect import, an unmapped advisory | `upgrade/impact_matrix_spec.rb` |
| C3 | An edited local report, or a local run, that counts as evidence | **New** in `upgrade/cli_spec.rb` and `ci/repository_rules_spec.rb` |
| D1 | Lost rows, a wrong owner, a pending migration, each on its own | `upgrade/database_upgrade_spec.rb` |
| D2 | A broken import, translation drift, a failed index deployment, a wrong search result | `upgrade/verification_spec.rb` |
| D3 | A required example that didn't run, whatever else passed | `upgrade/coverage_spec.rb` |
| E1 | A failed release, a moved tag, an unexpected file, a local gem | `release/host_pin_spec.rb` |
| E2 | A mismatched deployment, a failed smoke test, a missing approval | `staging/` |
| All | Write access for a workflow that wasn't approved for it | **New** `ci/repository_rules_spec.rb` |

Each new safeguard was broken on purpose once, and its test failed.

## GitHub's rules

The active rulesets match `.github/rulesets/`, apart from the change below.
`ci-ok` is the right job name: it exists once, runs on every pull request and
fails when a job it needs was skipped or failed.

**Found:** the rule accepted `ci-ok` from any source. Anyone with write access,
or a tool using their token, could post a passing `ci-ok` status without CI
having run. `release-branches.json` now accepts it only from GitHub Actions. **It
applies once an admin runs `script/ci/apply_rulesets.sh`.**

## For maintainers to decide

| Question | Recommendation |
| --- | --- |
| Require the `Security` jobs (`codeql`, `bundler-audit`, `dependency-review`, `lint-workflows`)? They run on every pull request, but a failed one doesn't block merging. | Yes, except `bundler-audit`: a newly published advisory would block every pull request, related or not. |
| Require `rehearse` (staging smoke tests)? | Not as it is. It runs only when certain files change, so every other pull request would wait for it forever. Make it a job that `ci-ok` needs, with a scope check like `upgrade-verification`. |
| Protect `main`? Only deleting it and force-pushing are refused today; a direct push isn't. | Yes, if the account behind `MAIN_SYNC_TOKEN` may still merge releases into it. |
