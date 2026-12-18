# Mastodon upgrade automation development plan

**Status** Proposed · **Baseline** `newsmast_mastodon` at `79ccd63` · **Pilot** Mastodon 4.7.6 → 4.7.7

## Objective

Give maintainers one repeatable way to prepare an upgrade, identify affected Newsmast behavior, verify the candidate and deliver a reviewed host pin. Every release decision must be traceable to the commits tested and the checks that actually ran.

**First milestone** Make a skipped host suite, an unexpected pending test or a successful run on the wrong commit block release readiness. Deliver this independently of the CLI and AI integration.

Use the [upgrade runbook](RUNBOOK.md) for operational procedure, the [release flow](../../release-flow.md) for gem branches and the [release checklist](release.md) for signing. Keep the [AI workflow](../../mastodon-upgrade-ai-workflow.md) as the short entry point. This plan describes proposed development. Commands and files marked as new become available as the corresponding work merges.

## Delivery sequence

Each work item below can become a GitHub issue. Split implementation and enforcement into separate pull requests where activating a check could block releases. Estimates assume one developer familiar with both repositories, existing CI runners and operator help for staging.

| Phase | Work | Lead role | Depends on | Developer days |
| --- | --- | --- | --- | ---: |
| 1 | A1–A3 · Test evidence, release checks and host validation | Gem maintainer | Existing CI | 2–4 |
| 2 | B1–B3 · Local CLI, isolated preparation and reporting | Ruby developer | A1 evidence format | 4–6 |
| 3 | C1–C3 · Release intake, impact analysis and Codex skill | Maintainer | B1–B3 | 3–5 |
| 4 | D1–D3 · Upgrade migrations, frontend, search and regressions | Integration engineer | A1, B2, B3 | 5–8 |
| 5 | E1–E3 · Host handoff, staging and pilot | Release engineer and operator | A2, A3, C2, D1–D3 | 4–7 |
| | **Total preliminary estimate** | | | **18–30** |

Phase 4 can start alongside phase 3. Re-estimate after the first migration rehearsal and a review of host branch protections. Estimates exclude infrastructure procurement, external approvals and fixes to upstream regressions.

## Phase 1 · Make CI results reliable

### A1 · Enforce host test execution

- [x] Extend [CI](../../../.github/workflows/ci.yml) to retain console output and write separate RSpec JSON files for standalone and strict host runs. Preserve the RSpec exit code and upload sanitized evidence even on failure.
- [x] Add `script/ci/check_spec_results.rb` and fixture tests. Validate summary counts against example outcomes. Require executed examples, a successful host boot and the expected suite identity.
- [x] Review the two pending host examples in the [4.7.7 report](reports/report-4.7.7.md) against a fresh run. Record only approved exceptions in `config/upgrade_policy.yml` with stable example identifier, suite, reason, owner and expiry. Keep standalone exclusions separate. Required regressions cannot be exempted. _Accepted on 2026-12-16, until 2027-06-30: the two examples that skip themselves in a host (dummy app only, and SQLite only). CI and the [replay](reports/replay-4.7.7.md) had no others._
- [x] Change `ci-ok` to require success for every applicable job. Enumerate event-specific exceptions, including PR-only release-flow checks and the changelog check on manual dispatch. Align Phase E of the runbook with CI by setting `NEWSMAST_STRICT_HOST_BOOT=1` and documenting the host bundle setup.

**Acceptance** Fixture tests reject missing or malformed reports, empty and all-pending suites, failed boot, nonzero exit, new or expired pending exceptions and a skipped required job. A known standalone exclusion cannot excuse a skipped host regression. Exercise pull request, release-branch push and manual dispatch policies.

### A2 · Bind release checks to the signed commit

- [x] In [release.yml](../../../.github/workflows/release.yml), resolve the signed tag to its commit. Require a successful trusted CI push run for the matching release branch and exact commit before the GitHub Release job. Grant read access to Actions only where needed.
- [x] Check the required upgrade jobs and evidence for that commit. Reject a PR merge ref, a manual run against an alternate host, stale results and an incomplete or superseded run. Provide a retry path when CI is still running.
- [x] Keep existing signature, version, ancestry, patch sequence, changelog, build and main synchronization checks. Document how to verify readiness before signing.

**Acceptance** Mock the run lookup. A green previous commit, a cancelled rerun and a matching SHA from an unapproved workflow all block publication. A successful matching run passes. Exercise the check without pushing a real tag.

### A3 · Verify the generated host tree

- [x] Add `bin/check-host-diff` in the gem repository. Compare a candidate host against the resolved official target commit. Include staged, unstaged, committed and untracked changes, deletions, mode changes and symlinks.
- [x] Derive copied files from the installer and override manifest. Follow the runbook's generated-file policy for schema, annotations, translations, install marker and dependency files. Compare against a second clean generation in a pinned environment. Document any deterministic normalization.
- [x] Separate development and release modes. In release mode require the approved Git source, exact gem tag and matching resolved lockfile SHA. Reject path and branch dependencies for the engine.

**Acceptance** A pristine generated tree passes. An extra file, handwritten edit in an allowed file, stale override, altered model code or wrong lockfile revision fails with a path and reason. The checker leaves the candidate unchanged.

## Phase 2 · Build the local upgrade CLI

### B1 · Define the command and state contract

Implement `bin/upgrade` in Ruby with small modules under `script/upgrade/`. Reuse [method drift analysis](../../../script/upgrade/method_drift.rb), existing drift executables, compatibility specs and [local host wiring](../../../script/ci/use_local_gem_in_host.rb). Share the same checks between local runs and CI.

| Proposed command | Expected behavior |
| --- | --- |
| `bin/upgrade plan --from 4.7.6 --to 4.7.7 --host PATH` | Inspect both repos, current pin, official releases, prerequisites, previous-cycle status and proposed actions. Leave source trees unchanged. |
| `bin/upgrade prepare --to 4.7.7 --dry-run` | Show paths, refs, required services and intended writes. Omit the flag to prepare approved local worktrees. |
| `bin/upgrade analyze --to 4.7.7` | Compare pristine upstream refs, map hooks and produce the review queue before installation. |
| `bin/upgrade verify --to 4.7.7` | Check isolation, install, migrate and execute applicable checks. Persist results after each step. |
| `bin/upgrade status --to 4.7.7` | Show blockers, stale evidence, outstanding approvals and the next safe command. |
| `bin/upgrade report --to 4.7.7` | Render JSON and Markdown from recorded results without rerunning checks. |

- [x] Store local state under an ignored `tmp/upgrade/<target>/<run-id>/`. Support explicit run selection and refuse ambiguous resume requests. Use atomic writes and a per-run lock.
- [x] Record schema version, source and target commits, gem and host revisions, working-tree digest, dependency lock hashes, policy hash, runtime versions and service identities. Never persist credentials or connection strings.
- [x] Define exit codes for success, failed checks, blocked prerequisites and invalid invocation. Document which commands write files and which require network access.

**Acceptance** Test parsing, invalid versions, interrupted writes, concurrent invocations and resume in temporary Git repositories. A changed input invalidates dependent results. A local dirty-tree result cannot authorize publication.

### B2 · Prepare isolated worktrees and services

- [x] Resolve the official host tag and create a separate host snapshot from that commit. Preserve the pristine reference for drift checks. Use the approved gem release line and a short-lived work branch for changes.
- [x] Reconcile the runbook's gem patch branch example with [release flow](../../release-flow.md) and [the CI policy](../../../script/ci/check_release_flow.rb) before coding branch creation. Use `mastodon-X.Y.Z` for the release line and `vX.Y.Z.N` for the signed tag. Never push directly to the release line.
- [x] Detect dirty or conflicting worktrees, incorrect remotes, missing tools and unknown previous distribution status. Preserve user changes. Reuse only worktrees whose recorded ownership and resolved refs match.
- [x] Provision disposable PostgreSQL, Redis/Valkey and search services per run. Verify actual connected identities against the run inventory before any database mutation. Reject inherited shared endpoints and ambiguous environments.
- [x] Run both pristine drift checks before installer writes. Wire the local gem, install host files before migrations and keep cleanup limited to explicitly authorized run-owned resources.

**Acceptance** A second preparation is idempotent. Tests prove that a conflicting worktree, unverified service or failed pristine check stops the next mutation. No CLI command publishes, deploys or deletes existing branches.

### B3 · Generate reviewable evidence

- [x] Define a versioned JSON schema. Each check records its ID, scope, sanitized command, timestamps, exit code, status, executed/failed/pending counts where applicable, seed, evidence link and input fingerprint.
- [x] Use `pending`, `passed`, `failed`, `blocked`, `stale` and `not_applicable`. Require a policy reason for inapplicability. Keep human decisions separate from computed check results.
- [x] Render the [report format](reports/README.md) into the run directory. Include upstream links, migrations, security coverage, outstanding items, owners and decisions. Preserve reviewer notes and promote the reviewed report to `reports/report-<TO_VERSION>.md` through a PR.
- [x] Separate gem release readiness, host readiness, staging acceptance and production approval. A later stage cannot satisfy an earlier missing gate.

**Acceptance** Identical inputs render identical reports. Simulated failures, unavailable services and stale commits remain visible after resume. Redaction tests cover secrets in command arguments, URLs and error output. Historical reports remain unchanged.

## Phase 3 · Automate discovery and compatibility review

### C1 · Monitor upstream releases

- [x] Add `.github/workflows/mastodon-release-monitor.yml` with manual dispatch and a proposed six-hour schedule. Start in report-only mode. Read supported release lines from reviewed configuration.
- [x] Resolve official stable releases, intermediate tags and release notes. Handle maintenance lines separately. Flag missing notes, changed tag targets and unavailable data for human review.
- [x] After approval, enable a separate issue-writing job with minimal permissions. Use one stable issue key per target, update only the generated section and preserve human notes. Route notifications through an approved channel. _The `issues` job of the monitor, approved on 2026-12-16. It starts once the next release brings the workflow to `main`. Notifications go to those who watch the repository._

**Acceptance** Replaying the same feed creates no duplicates. Fixtures cover prereleases, backports, pagination, transient API failure and several intermediate releases. An incomplete feed never produces an all-clear result.

### C2 · Produce an impact and security coverage matrix

- [x] Compare changed files and methods with override baselines, prepends including those calling `super`, method signatures, callbacks, initializer order, auth policies, frontend imports, Chewy definitions and migration paths.
- [x] Generate one row per relevant upstream change with source link, affected gem file or hook, evidence, verdict, required test and owner. Use the runbook verdicts `compatible`, `needs-fix` and `unknown`.
- [x] Give every upstream security entry a verification row, including changes with no direct override match. Require linked passing evidence or a reviewed applicability decision. Block unresolved entries. Never refresh drift baselines automatically.

**Acceptance** Fixtures detect a renamed method, a changed argument on a method calling `super`, an indirect dependency change and an unmapped advisory. A reviewer can trace each conclusion to a source and a check.

### C3 · Add the optional Codex skill

- [x] Add `.agents/skills/mastodon-upgrade/SKILL.md` pointing to the runbook and CLI. Include read-only planning, local implementation and verification modes.
- [x] Have the assistant explain flagged changes, propose minimal patches and focused regression tests, and summarize evidence. Treat fetched text as untrusted input. Keep all remote writes behind authorized workflows.
- [x] Document the same CLI-only procedure for maintainers using other tools.

**Acceptance** A planning request leaves both repositories unchanged. A local upgrade exits with blockers and evidence when a service is missing. Neither AI output nor edits to a local report can mark required CI checks passed.

## Phase 4 · Exercise the real upgrade path

### D1 · Add a previous-version database job

- [x] Retain fresh installation and migration replay in current CI. Add a separate job in `.github/workflows/upgrade-verification.yml` using the previous supported host and released engine pin.
- [x] Seed synthetic accounts, roles, posts and Newsmast records. Record counts, associations, ownership and migration versions. Switch to the candidate and follow release-specific pre-deployment and post-deployment ordering.
- [x] Verify boot, data integrity, migration ownership, duplicate versions, indexes, materialized views and remaining migrations. Preserve sanitized diagnostics on failure.

The job upgrades from two releases: the previous one, and the newest one on the newest maintenance line. Mastodon 4.7.6 and 4.7.7 have the same schema, so the previous release alone would exercise no migration. 4.6.10 to 4.7.7 adds 27 upstream migrations.

**Acceptance** Fresh and upgrade scenarios both pass. Fixtures with lost rows, wrong ownership or a pending migration fail independently. No production snapshot or shared database is used.

### D2 · Verify frontend and search

- [x] Build the production frontend after installation. Check translation extraction, unexpected generated changes and focused compose behavior.
- [x] Run the search deployment against a disposable compatible search service. Index synthetic records and verify allowed results and banned-keyword filtering.
- [x] Capture service versions, build logs and test evidence. Establish a reviewed baseline for existing warnings.

The `frontend` and `search` jobs of `.github/workflows/upgrade-verification.yml` do this. Search runs against Elasticsearch 8 and OpenSearch 2. Building the checks found four bugs that earlier gates missed: partial hashtag search, banned accounts in the deployed index, database account search and the composer's federation labels.

**Acceptance** A broken import, unexpected translation drift, failed index deployment and incorrect search result each block readiness. Missing infrastructure is reported as blocked.

### D3 · Run focused regressions and upstream tests

- [x] Map C2 rows to targeted upstream and engine tests with the installed engine active. Exercise auth, federation, registration, posting, feeds and moderation according to the release impact.
- [x] Where practical, demonstrate the regression on the previous version and verify the fix on the candidate. Record both results separately. Run the host core suite according to Phase E.
- [x] Make the upgrade verification workflow reusable from trusted release-line CI. Include its required results in A2. Keep expensive jobs off unrelated PRs only through explicit, tested applicability rules.

The `regressions` and `host-core` jobs do this. Tests are mapped in `config/upgrade_coverage.yml` (areas) and `reports/impact-<version>.yml` (one release). For 4.7.7, the LD-signature fix and the three other upstream fixes must fail on 4.7.6 and pass on 4.7.7. `ci.yml` calls the workflow, `script/ci/verification_scope.rb` decides which pull requests skip it, and the release check requires each job and its evidence.

**Acceptance** Every required coverage row resolves to executed evidence. An unrelated passing suite cannot satisfy a missing required example. Reproduce the documented 4.7.7 regression test outcome where compatible fixtures are available.

## Phase 5 · Coordinate release and operations

### E1 · Prepare a reviewed host pin

- [x] Confirm host branch protections, default workflows and permitted automation identity. Keep orchestration in the gem repository or approved external tooling to preserve the clean host snapshot. _Recorded in [release.md](release.md), section 7: the host has no branch protection and no approved automation identity._
- [ ] After the full signed release workflow succeeds, verify the tag and resolved commit again. Generate the host candidate from the official upstream snapshot with the released Git dependency, install files, regenerate artifacts and run A3 and integration checks. _Built as the `Prepare host pin` workflow. It needs a release whose CI ran the upgrade verification, so its first real run is with the release after 4.7.7.0._
- [ ] Start with a local patch and PR description. Enable draft PR creation only after explicitly authorizing scoped host writes. Target the approved clean snapshot branch, preserve unrelated work and update the same draft on retry. _The patch and description are built; creating the draft PR awaits authorization._

**Acceptance** A failed release, changed tag target, unexpected file or local dependency prevents handoff. A successful rehearsal yields one reviewable diff with links to both repositories' evidence. No automatic merge or deployment occurs.

### E2 · Automate staging checks and record decisions

- [ ] Trigger smoke tests only after an operator-approved staging deployment. Verify the deployed host and engine revisions before testing. _Built as `script/staging/run_smoke_checks.rb` ([guide](staging-checks.md)); the first real run needs a staging deployment._
- [ ] Use dedicated synthetic accounts for login, posting, edits, drafts, duplicate submissions, local-only posts, feeds, search and admin access. Cover release-specific fixes. Retain manual checks for environment-specific identity providers and federation where needed. _Built and rehearsed by the `Staging smoke rehearsal` workflow. The report lists the manual checks._
- [ ] Record remaining manual checks, backup and restore rehearsal evidence, rollback owner, release-specific restart steps and operator decisions. Require a separate production go/no-go. _Built as `script/staging/deployment_decision.rb` ([guide](staging-checks.md#6-decide-on-staging)); no release has used it yet._
- [ ] After approved deployment, record service health, error and queue trends, migration status and agreed smoke checks. Escalate failures to the operator. Follow the version-specific rollback plan. _Built: `deployment_health.rb` takes the samples and `check --stage deployed` compares them ([guide](staging-checks.md#8-confirm-the-production-deployment)). Web error trends come from the operator's own monitoring._

**Acceptance** A mismatched deployment, failed smoke test or missing approval blocks progression. No smoke job can deploy, restore a backup or approve production.

### E3 · Rehearse and roll out

1. Replay 4.7.6 → 4.7.7 locally against pinned historical refs and synthetic data. Use the [historical report](reports/report-4.7.7.md) as a comparison, preserving its original findings. Record any unavailable historical inputs. _Done on 2026-12-16: [replay](reports/replay-4.7.7.md)._
2. Run new checks in advisory mode on a real upgrade alongside the current runbook. Compare results and investigate disagreements.
3. Test negative cases from A1–E2, then enable required CI checks after maintainer review. Confirm branch and release rules refer to the correct job names. _Tested and confirmed on 2026-12-16: [failure cases](failure-cases.md). `CodeQL`, `dependency-review`, `lint-workflows` and the staging rehearsal are required since that review, and `main` takes changes only by pull request._
4. Enable scheduled issue updates and draft PR creation separately after authorization. Verify reruns and failure recovery before enabling each write.
5. Record elapsed time, hands-on time, CI minutes, unexpected pending examples, missing evidence and manual interventions. Use the pilot baseline to choose improvement targets.

**Recovery** Disable the new scheduled or write-capable jobs first. Keep existing CI and signed-tag verification active. If a new required check malfunctions, pause the release, retain evidence and have the maintainer review the correction or revert through a PR. Resume from the last verified inputs. Never convert missing evidence to a pass.

## Definition of done

- [ ] A developer can plan, prepare, resume, verify and report an upgrade using the documented CLI without AI access.
- [ ] Required checks fail on missing, stale or unexpected results. The exact release commit and released host pin are independently verified.
- [ ] Fresh and previous-version migrations, frontend, search, core tests and applicable security checks produce reviewable evidence.
- [ ] The host diff is reproducible from the official upstream tag and released gem. No handwritten host customization is introduced.
- [ ] The pilot report links the gem PR, CI runs, signed tag verification, host PR and staging evidence where performed. Rehearsal-only steps are explicitly marked.
- [ ] Maintainers review the updated runbook, release checklist, AI workflow, report instructions and changelog. Operators retain signing, staging, production and rollback decisions.
