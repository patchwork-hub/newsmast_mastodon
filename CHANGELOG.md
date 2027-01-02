# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project uses compatibility-first versioning (`X.Y.Z.N`, where `X.Y.Z`
tracks the target Mastodon version and `N` is the gem patch level).

## [Unreleased]

## [4.7.10.0] - 2026-12-31

### Added

- List custom features, tests and known gaps in FEATURES.md. CI requires a current list and a new feature impact entry on every pull request.

### Changed

- Require tenant opt-in and trusted local application IDs for immediate API signup approval after OTP on moderated servers. Configure intended tenants before upgrading or new registrations will wait for review.
- Declare the engine HTML controller’s existing CSRF exception policy explicitly.
- Target Mastodon 4.7.10. Use its native hashtag validation and search scope.
  Skip invalid hashtags while preserving valid tags and existing moderation filters.

### Fixed

- Isolate composer browser checks from unrelated posts and verify that edits and deletions affect only the intended post.
- Configure the long-post limit before browser login and allow for slower local-only post delivery in the composer test.
- Cover both account deletion outcomes and password updates through PUT in host request tests.
- Keep grouped feeds available without the optional dashboard tables and reject unconfigured WordPress webhooks with 401.
- Distinguish SECURITY.md-only commits in upgrade reports. Scope Chewy to each concurrent tag test worker and support running upstream ML-DSA examples with `NEWSMAST_TEST_ML_DSA=true` on capable hosts.
- Stop the upgrade comparison when Git cannot read a tracked file. Missing paths and directories still count as absent.

## [4.7.7.2] - 2026-12-30

### Fixed

- Restore immediate access after signup OTP verification for API registrations on approval-required servers. This applies to all API clients using the registering application’s token. Web registrations and individual IP, email domain and username moderation rules still require approval. Previously confirmed accounts awaiting review stay pending.

- Push notifications use the sender's display name when available, and direct-message previews include that name. The app title uses `NOTIFICATION_SENDER_NAME` when set and defaults to `CAMFED` for standard Mastodon notifications.
- New accounts interpret `DEFAULT_EMAIL_NOTIFICATIONS_ENABLED` as a boolean, so values such as `1` enable email notifications and an unset, empty or false value disables email notifications for new accounts, including moderator emails. Operators can use `rake newsmast_mastodon:backfill_email_notification_settings` to apply the default to existing users without saved preferences. The task skips Admin and Owner roles and runs in dry-run mode by default.

### Added

- Shared development and upgrade instructions for Codex, Claude and Copilot.
  Upgrade planning checks the tenant's locked gem against the release tag.
  `bin/upgrade report --require-publishable SHA` checks a named run against a clean candidate.

- Added `GET /api/v1/timelines/image_local_timeline` for public, image-only posts by local accounts. The endpoint uses a separate Redis feed and shuffles each page while preserving pagination cursors. Enable it per instance with `IMAGE_LOCAL_TIMELINE_ENABLED=true` and use `rake newsmast_mastodon:image_local_timeline:backfill` to include existing posts.

### Security

- Channel servers refuse a web sign-in (`is_web_login`) of a suspended or deleted channel account, as they already did for the app sign-in. Before, such an account still got a token while its channel existed. An account without a channel can still sign in on the web to create one.

## [4.7.7.1] - 2026-12-28

Security release for Mastodon 4.7.7. Update every server that runs an earlier version.

### Added

- Tests that follow a post from the API to the boost by the channel's account (`spec/requests/channel_boosts_spec.rb`): custom channels with hashtags, authors, words and post types, group channels, Newsmast channels, posts from other servers, and what must not be boosted. Before, these tests used stubs.
- A scorecard for trying out `bin/upgrade` on three or four real upgrade releases (`script/upgrade/trial_scorecard.rb`, guide in `docs/internal/mastodon-upgrade/reports/trial/README.md`). Each release gets one record. The script fills in what the CLI knows about each run, names what is still missing, and asks for an explanation when the CLI and CI or staging disagree. After the third release it says that the review is due and what speaks for a fourth. For this, `bin/upgrade` now logs its commands, with times and exit codes, in the run's `commands.jsonl`.
- A weekly `Deliberate faults` workflow breaks the gem on purpose, one mistake at a time, and fails when the tests of local-only posts, brand accounts, content filters or drafts don't notice (`config/deliberate_faults.yml`, `script/ci/deliberate_faults.rb`, guide in `docs/testing/deliberate-faults.md`). Time-outs and errors are counted apart and never as noticed. It isn't required for a merge. It showed three gaps that now have tests: an answer to a local-only post stays local-only when the app doesn't say so, a rejected profile change doesn't change the owner of a brand account, and a changed owner shows up at once.
- The search jobs of `Upgrade verification` also check hashtags in five writing systems, of the longest accepted length and longer, and what Mastodon's scheduler makes of changes that wait in its queue. They then build all indexes again from the database, with old hashtags in it that Mastodon wouldn't accept now, and fail when a valid post is missing afterwards. The limit is read from the Mastodon under test. Guide in `docs/testing/search.md`.
- The staging rehearsal in CI now also starts two Mastodons that federate with each other, and checks what one sends to the other (`script/federation`, guide in `docs/testing/federation.md`). Public posts, pictures, replies, edits and deletions must arrive. Local-only posts must not, nor their pictures, replies, edits, boosts and redrafts, and the other server must be told that such a post doesn't exist. A check passes only if public posts arrived before and after it and neither server has anything left to send. CI also cuts the connection and requires every check to fail. The checks are the new `federation` suite of `config/features`.
- The staging rehearsal in CI now also sends 44 of the 60 requests of the API collection to a real Mastodon in production mode (`script/staging/run_api_checks.rb`, guide in `docs/testing/api-validation-and-system-testing.md`). It checks the exact status, the answer and what is stored afterwards. The 16 other requests are listed with a reason, and a request that is in neither list fails the specs. A feature that is turned off fails its check. The checks are the new `live_api` suite of `config/features`, and close seven known gaps: phones and their removal, the choice of mails, private messages, reactions, chosen posts and the For You feed.
- Tests of what each setting does when it is on, off, missing or unusable, and of what happens to accounts and posts that are already there when it changes: brand account ownership, local-only posts, registration, content and spam filters, and Cognito (`spec/requests/feature_flags_spec.rb`). They also cover every pair of the settings that change a sign-up, and close the gaps for the welcome mail and Cognito's sign-out address.
- The release check (`script/release/check_ci_evidence.rb`) now works out which jobs a release needs, from the new `config/release_matrix.yml` and the release tags, and compares them with the jobs that ran. Before, a Ruby version, search engine, host part or database that never ran went unnoticed. Each evidence artifact now says which run, attempt, job and commits it comes from (`provenance.json`), and a missing or different value blocks the release. After a partial rerun, only evidence of the attempt that ran the job counts. The Security workflow's push run for the same commit must have passed too. A commit from before this change can't pass the check.
- CI also rehearses the database upgrade for an update of only the gem: from the newest release for the same Mastodon version, such as v4.7.7.0, to the commit under test. It also starts from each release that an operator has confirmed as deployed in the new `config/deployed_releases.yml`. That list is still empty, so for now every result says that it proves nothing about a deployment. `script/upgrade/starting_points.rb` picks the releases, runs one that has several roles only once, and refuses a deployed release whose tag, commit or Mastodon version don't belong together. The `database-upgrade` jobs now fail when the upgrade starts from or ends at another commit than expected, also when both have the same version. After the upgrade they use the data: existing accounts, posts and drafts, accounts without an owner record, and new registrations with and without an owner.
- The new `feature-coverage` job replaces `feature-report` and is required by `ci-ok` and the release check. It fails when a registered feature has no evidence from the same run and commit: a failed, skipped, missing or duplicate case, a missing report, a test that every suite skips, code without a feature, a change of Mastodon that isn't in effect, an expired gap, or a pull request that requires less than before without a reason. Known gaps don't block until they expire, and a critical scenario can't get a new one. The report also lists the scenarios that a pull request adds, changes and removes, jobs that failed before they passed, and gaps that expire within 30 days. The PostgreSQL specs now upload their results. Pull requests that only touch documentation still skip the job.
- A list of the gem's features (`config/features`, guide in `docs/ci/features.md`) names the scenarios of each and the tests that show they work. The new `feature-report` job compares it with the results of the other CI jobs: what passed, failed, was skipped or never ran, with the commits and a link to the job. It also names routes, services, workers, settings and changes of Mastodon without a feature, changes that aren't in effect, known gaps with an owner and an end date, and anything that a pull request requires less of than before without a reason. It only reports; `ci-ok` doesn't wait for it.
- A weekly `CI performance` workflow (`script/ci/performance_report.rb`, guide in `docs/ci/performance.md`) measures CI from the runs that GitHub keeps: time to the first feedback, to `ci-ok` and to the last required security check, waiting and running time of each job, retries, and whether the tests' frontend build was reused. Code pull requests, documentation pull requests and release pushes are reported separately, each with its sample size, median and p95. It only reads.
- A `frontend-reuse` job builds the tests' frontend in one clean Mastodon, reuses the saved build in a second one without a database, and compares the files and the pages. It also checks that an incomplete build is refused and that a changed input is never served an old build. It runs for pull requests that change the action, its key, the installer or the workflows, and every week.
- Added env-gated CAMA Cognito web SSO, ID-token exchange, and HMAC-signed account lifecycle endpoints. New CAMA accounts are assigned a permissionless Mastodon `Pending` role (`CAMFED_PENDING_ROLE`, created by `newsmast_mastodon:camfed:setup`), and `POST /api/v1/camfed/members/:sub/role` removes it, along with any legacy `Status: Pending` profile field. Distinct Cognito subjects sharing a verified email address (any domain) can be provisioned through `/session` or `/provision` using separate `+nN` plus aliases.

- Brand/organization account ownership ("Only Humans"), controlled by `BRAND_ACCOUNT_OWNERSHIP_ENABLED` (default off). Signup (`POST /api/v1/accounts`) and `PATCH /api/v1/accounts/update_credentials` accept the owner's `first_name`, `last_name` and an `authenticated_owner` checkbox, the registrant's statement that they are the human who signs in to the account (for example WeekEndBretagne, Adidas or LeStadeRennais). Owners are stored in the new `patchwork_account_owners` table, one per account. A checked box requires both names, and invalid owner input returns 422 without creating the account or changing the profile. Sending empty names with the box unchecked removes the owner. On signup, `brand_name` sets the account's display name, but only when the box is checked; otherwise it is ignored. A `brand_name` longer than Mastodon's display name limit returns 422 without creating the account. Every account JSON (`REST::AccountSerializer`, credential and muted accounts, and accounts embedded in statuses, notifications and search results) includes `"owner": {"first_name", "last_name", "authenticated"}` for local accounts that have one; the key is omitted otherwise, so existing clients are unaffected. Run the engine migrations, and sync `patchwork_account_owners` into the dashboard schema.
- An upgrade can skip Mastodon versions, such as 4.7.7 to 4.7.10. `bin/check-upgrade-impact`, and with it CI's `regressions` job, blocks until each release in between has its advisories in the decisions file or is listed under `releases_without_advisories`. The local intake lists the release notes to read, and the upgrade guide says how to skip versions.
- An AI assistant, or a developer, can explore the upgraded app in a browser before a release (`docs/internal/mastodon-upgrade/ai-exploration.md`). `script/explore/start.sh` starts a local Mastodon with test accounts and content, `script/explore/missions.yml` lists what to try, and `script/explore/exploration.rb check` says what is still missing: a mission without a verdict or screenshot, a fix without a test, an unexplained error in the server's log, or a finding that a person has to decide about. The first report is `reports/exploration-4.7.9.yml`.
- Browser tests of what the gem changes in Mastodon's web app (`spec/browser`), run by the `host-core` job on a clean Mastodon: the composer, feeds, filters and search, accounts, and admin pages. A test also fails on errors in the browser's console, server errors, failed jobs and logged errors, and each failure keeps a screenshot and a recording. `config/override_tests.yml` names the tests of every override, and the gem's specs fail when one has none. Overrides that only the apps use got API tests (`spec/requests/overridden_api_spec.rb`).
- CI runs Mastodon's own browser and streaming tests with the gem installed, as part of the `host-core` job. Mastodon leaves them out by default, so nothing had tested its web app in a browser with the gem's composer. The job is blocked when they don't run or a file has no result, and keeps screenshots of failures.
- The `Mastodon release monitor` workflow opens an issue for each new upgrade target, "Upgrade to Mastodon X.Y.Z", and one for a newer release line that isn't tracked yet (`script/upstream/write_release_issues.rb`). It updates only the generated section of issues it opened itself, keeps notes, and leaves closed issues alone. It writes nothing from an incomplete feed or when it can't read every existing issue. Only its `issues` job may write, and only issues. The repository variable `MASTODON_RELEASE_ISSUES` set to `off` stops it.
- A go/no-go record for staging and production (`script/staging/deployment_decision.rb`, steps 6 to 8 of `docs/internal/mastodon-upgrade/staging-checks.md`). `start` writes a record to fill in, only from a smoke report that passed on staging. `check` says what still blocks staging acceptance, the production decision, or confirming the deployment: a check by hand that is missing or failed, no restore rehearsal or recent backup, no rollback owner, rollback steps or restart steps, or a decision that is missing or older than what it depends on. Production needs its own decision. After the deployment it compares production with the engine checked on staging, and samples that `script/staging/deployment_health.rb` took before and after: `/health`, migrations, search, Sidekiq's processes, failure rate and queue delays. If something is wrong it names the rollback owner. People fill in every check and decision; nothing is deployed, restored or approved by the scripts.
- Smoke checks for a staging deployment (`script/staging/run_smoke_checks.rb`, guide in `docs/internal/mastodon-upgrade/staging-checks.md`). They first compare the host with the approved deployment: the Mastodon version, the host's commit, the engine's version and release tag, and pending migrations. If anything differs, every check is blocked and no account is used. Then they check web and app sign-in, posting, editing, drafts, double submission, local-only posts, feeds, search, admin access and recent fixes with synthetic accounts, which `script/staging/smoke_accounts.rb` creates and removes. The report lists what remains to be checked by hand and holds no passwords or tokens. The new `Staging smoke rehearsal` workflow runs them against a production-mode Mastodon with this checkout installed.
- A manual `Prepare host pin` workflow turns a released gem into one reviewable change for `patchwork-mastodon`. It verifies the release again (signed tag, release workflow, GitHub Release and CI evidence), generates the host twice from the official Mastodon tag with the release pinned, checks the host policy in release mode, and runs the gem's specs in that host. It then uploads a patch against the snapshot branch, a pull request description and the commands to apply it. Changes on the branch that don't come from the gem are kept and reported. It has read-only access: a maintainer signs the commit and opens the pull request, and nothing is merged or deployed (`script/release/prepare_host_pin.rb`).
- `GET /api/v1/timelines/video_local_timeline`: local public statuses that link to a configured video host (for example `https://buehne-ptube.channel.org`), matched by status text or link preview URL. Statuses are kept in the `feed:video_local_timeline` Redis feed, like the mixed channel timeline, and each page is shuffled on every request. Controlled by `VIDEO_LOCAL_TIMELINE_ENABLED`, `VIDEO_LOCAL_TIMELINE_URL_PREFIXES` and `VIDEO_LOCAL_TIMELINE_MAX_ITEMS`; returns 404 while disabled. `rake newsmast_mastodon:video_local_timeline:backfill` rebuilds the feed from existing statuses.

- CI shows that an upgrade's changes are covered by tests that ran. The new `regressions` job runs the tests of a Mastodon release's changes with this checkout installed, on the previous Mastodon and on the target. The test of a fix must fail on the previous version, for the stated reason, and pass on the target: for 4.7.7 that is the LD-signature fix (GHSA-5j82-r5fw-73xp) and three other upstream fixes. Every row of the impact matrix must then resolve to a test that passed; another passing suite, a skipped example or a verdict without tests doesn't count. `config/upgrade_coverage.yml` maps auth, registration, posting, feeds, federation and moderation to tests, and `docs/internal/mastodon-upgrade/reports/impact-<version>.yml` lists one release's advisories and fixes. The new `host-core` job runs all of Mastodon's own specs with the gem installed. A failure that the gem causes on purpose needs a reviewed, expiring entry under `host_core` in `config/upgrade_policy.yml`.
- `bin/check-upgrade-impact` adds rows for changed areas of behaviour and for the release's other fixes, takes results of Mastodon's own specs (`--evidence upstream=PATH`), and rejects decisions for rows that don't exist.
- The `Upgrade verification` workflow now also checks the production frontend and search. The `frontend` job installs this checkout into Mastodon, extracts the translations, checks the types, builds the production frontend, runs Mastodon's JavaScript tests and the gem's compose tests, and checks the host diff. It fails on a broken import, on any translation added, changed or lost beyond the reviewed list, on a new warning, and on a gem file that is installed but not in the bundle. The `search` jobs start a disposable Elasticsearch or OpenSearch server, seed synthetic accounts, posts and hashtags, run `tootctl search deploy`, and compare what each index holds and each search returns with what keyword filtering should leave. They repeat this for posts written while search is running. A step that can't run, such as a search server that doesn't start, is reported as blocked, never as passed (`script/ci/check_verification.rb`). Reviewed translations and warnings are listed under `frontend` in `config/upgrade_policy.yml`. Redacted logs, versions and results are uploaded.
- An `Upgrade verification` workflow (`.github/workflows/upgrade-verification.yml`) that upgrades a database with data in it, next to CI's fresh installation. It installs a released engine in its own Mastodon version, seeds synthetic accounts, roles, posts and Newsmast records, then runs this checkout's pre-deployment and post-deployment migrations in that order, as a database role that is not a superuser. It starts from the previous release and from the newest maintenance-line release, because consecutive Mastodon patch releases often change no schema. `script/ci/check_database_upgrade.rb` fails on lost or changed rows, pending, lost or duplicate migrations, wrong owners, orphaned rows, invalid indexes, unpopulated materialized views, and any difference in shape from a fresh installation. An intended change needs a reviewed, expiring entry under `database_upgrade` in `config/upgrade_policy.yml`. Redacted snapshots and logs are uploaded, also on failure. `script/ci/use_local_gem_in_host.rb` takes `--release vX.Y.Z.N` to pin a released tag.
- An optional agent skill, `.agents/skills/mastodon-upgrade/SKILL.md` (for Codex and other agents that read `.agents/skills`). It has three modes. Planning is read-only (release monitor, `bin/upgrade plan`, impact matrix). Local implementation works on a short-lived branch, with minimal patches and focused tests. Verification uses `bin/upgrade prepare`/`analyze`/`verify`/`report`. It treats fetched text as untrusted, makes no remote writes, never refreshes baselines or edits policy to pass a check, and never counts its own output or a local report as CI evidence. The AI upgrade guide now documents the same CLI-only procedure for maintainers without an assistant.
- `bin/check-upgrade-impact` drafts the Phase B.5 impact and security coverage matrix from a Mastodon checkout with both tags. It writes one row per relevant upstream change, each with its source link, affected gem file or hook, evidence, verdict (`compatible`, `needs-fix`, `unknown`), required test and owner. Rows cover changed upstream methods that the gem prepends (replaced bodies, renamed methods, changed signatures under `super`), callbacks of hooked classes, changed overrides and their changed imports, boot configuration, auth policies, Chewy indexes, migrations and every advisory in the range. A reviewed decisions file lists the advisories and hand-made verdicts. A security row is resolved only by passing host-suite evidence for its tests or a reviewed not-applicable decision. The command is read-only and never refreshes baselines.
- A report-only `Mastodon release monitor` workflow, and `bin/check-upstream-releases` for the same check locally. It runs every six hours and on demand, and reports upstream Mastodon releases newer than the gemspec's target on the lines in `config/upstream_releases.yml`: the upgrade target, every intermediate release, maintenance-line backports and ignored prereleases. It flags missing release notes, an untracked newer line and a tag that moved since the last complete run. A failed or truncated read fails the job, so an incomplete feed is never reported as an all-clear. It opens no issues and notifies nobody. `--issue-preview` writes the issue a later, approved job would open: one per target under a stable key, keeping human notes.
- `bin/upgrade report` writes versioned evidence. Each check has its scope, redacted command, times, exit code, counts, seed, log and input fingerprint. Its status is one of pending, passed, failed, blocked, stale or not_applicable, and a check is not applicable only with a reason in `config/upgrade_policy.yml` (`upgrade_steps.not_applicable`). The report has four gates in order: gem release readiness, host readiness, staging acceptance and production approval. The last two need a human decision, recorded separately with `bin/upgrade decide`. A later gate never makes up for a missing earlier one. Identical inputs render identical reports. Re-rendering keeps the reviewer notes, and nothing is written to the historical `reports/`. The report also lists the migrations upstream added, how the host suite's required regressions ran (a failed one blocks), and the allowed pending exceptions with their owners and review dates. `verify` starts a search node for each run (OpenSearch or Elasticsearch, on loopback, with the run's own data directory and cluster name), checks its identity before host steps write, and runs the host with search enabled against it.
- `bin/upgrade` runs a Mastodon upgrade cycle as a resumable local run. It has six commands: `plan`, `prepare` (with `--dry-run`), `analyze`, `verify`, `status` and `report`. Its state lives in `tmp/upgrade/<target>/<run-id>/state.json`, written atomically after every step under a per-run lock, and it refuses to guess between several runs. Each result records what it depended on: commits, a working-tree digest, lockfile and policy hashes, runtime versions, and service host and port, never credentials. A changed input marks the result stale, and a result from a dirty tree is never publishable. A step runs only once the steps it needs have passed on current inputs. Both pristine drift checks must pass before the host is installed into, and the host diff policy before migrations. The commands refuse inherited database and Redis endpoints, and reset a run's work trees only when the run owns them and they hold nothing but generated changes. `plan` blocks on missing PostgreSQL and Redis tools and on an unknown previous release, and flags work on a release line. Work trees record the commits they were made from and are not reused once moved. Before migrations or host specs, the run confirms that the PostgreSQL and Redis it's connected to keep their data in its own work directory. Exit status is 0 for success, 1 for a failed check, 2 for invalid invocation and 3 when blocked.
- The `Verify release tag` workflow has a new `ci-evidence` job, and the GitHub Release now waits for it. It resolves the signed tag to its commit and requires the newest push run of `ci.yml` on `mastodon-X.Y.Z` for exactly that commit to have passed: every required job, plus valid `spec-evidence-*` summaries for the version and its Mastodon line. A green earlier commit, a superseded or cancelled rerun, a pull request or manual run, a fork, and another workflow with the same name all block the release. The job waits up to 45 minutes for a CI run in progress. Maintainers run the same check before signing: `ruby script/release/check_ci_evidence.rb --sha <commit> --version X.Y.Z.N` (`docs/internal/mastodon-upgrade/release.md`).
- `bin/check-host-diff` checks the host modification policy. A candidate Mastodon host may differ from its upstream tag only by the generated artifacts of installing this gem. It compares the work tree with the upstream commit: committed, staged, unstaged and untracked files, deletions, mode changes and symlinks. It prints each violation with its path and reason, and never modifies the candidate. Files the installer copies must match the gem exactly, and model files may change only in their schema annotation. In release mode (`--release vX.Y.Z.N --reference CLEAN_HOST`) it also requires the exact Git pin, a lockfile resolved to the release tag from the approved repository, and generated files identical to a second clean generation. CI's `host-integration` job runs it in development mode. What the installer copies is now defined in `NewsmastMastodon::InstallManifest`, which `newsmast_mastodon:install` and the checker both read.
- CI checks that spec runs are real evidence (`script/ci/check_spec_results.rb`). The `test` and `host-integration` jobs keep the console output and an RSpec JSON report, and the suite records which environment booted (`NEWSMAST_SPEC_IDENTITY_PATH` in `spec/rails_helper.rb`). A run fails on a nonzero RSpec exit, a report whose counts don't add up, an empty or all-pending suite, a host run that didn't boot Mastodon in strict mode or reports another Mastodon version, and any pending example that the new `config/upgrade_policy.yml` doesn't allow. Host exceptions are listed per example with a reason, owner and expiry date. Standalone pending reasons don't apply to the host suite. Required regressions (the 4.7.7 LD-signature spec) must pass and can't be excused. Redacted evidence is uploaded as `spec-evidence-*` artifacts, also when a run fails.
- `ci-ok` now requires every job to succeed. It allows only these skips: `release-flow` outside pull requests and `changelog-policy` on manual dispatch (`script/ci/required_jobs.rb`). A skipped `host-integration` job, or any other unexpected skip, now fails it.
- Phase E of the upgrade runbook runs the gem suites the same way as CI: strict host boot, the host bundle setup, and the results check.
- `script/upgrade/local_host_check.sh --from X --to Y` runs the local upgrade gates in one go: upstream intake (`script/upgrade/intake.rb`), both drift checks, the compatibility and standalone specs, then this checkout installed into a Mastodon `vY` host with a throwaway PostgreSQL and Redis, the gem's migrations run twice, a boot check and the strict host-mode specs. It writes `summary.md` and `summary.json`, fails when no example ran or all were pending, and with `--prepare-dev` also prepares a development host, an admin account and access token, and `start-dev.sh` for feature checks.
- An AI-assisted upgrade procedure (`docs/internal/mastodon-upgrade/ai-upgrade-procedure.md`) that works through the runbook with four human approval points, using the script above for evidence and `reports/report-template.md` for `reports/report-<TO>.md`. It starts with `/upgrade-mastodon` in Claude Code (`.claude/skills/upgrade-mastodon/`) or GitHub Copilot (`.github/prompts/upgrade-mastodon.prompt.md`), or with a kickoff prompt in any other agent. The developer guide (`ai-upgrade-guide.md`) covers setup, choosing a tool, the stops, checking the assistant's work and troubleshooting.
- `script/check.sh` runs the fast part of CI locally in about a minute: RuboCop, `rake api:verify` and the standalone spec suite. A Claude Code stop hook (`.claude/hooks/on-stop.sh`, set in `.claude/settings.json`) runs it before Claude may finish a turn that changed code, compared with the branch the work was cut from (`main` or a `mastodon-X.Y.Z` line). In a git worktree it checks that worktree, not the main checkout. A `verify` skill (`.claude/skills/verify/SKILL.md`) lists what the check covers and what only CI covers. The settings stop Claude from editing the hook, the settings or the check script.
- The `Verify release tag` workflow merges each newest release into `main` (new `sync-main` job), so `main` carries the latest released code. A patch on an older line doesn't go to `main`. The job uses GitHub's merge API with the new `MAIN_SYNC_TOKEN` secret, because `GITHUB_TOKEN` can't update workflow files. The `release-flow` check no longer applies the version rules to pull requests into `main`, which take an already-released version.
- Release flow for developers in `docs/release-flow.md`: branch and version rules, everyday changes, forward-porting, patch releases and what to do when a rule was broken. `CONTRIBUTING.md` now points to it instead of branching from `main` and publishing to RubyGems.
- A `release-flow` CI job (part of `ci-ok`) checks every pull request: it targets `main` or a `mastodon-X.Y.Z` branch, the source branch doesn't use the `mastodon-` prefix, `VERSION` belongs to the target line and only moves by one patch level (or starts a new line at `.0`) in a release pull request with a dated CHANGELOG entry and an empty Unreleased, and released CHANGELOG entries aren't edited (unless a maintainer adds the new `release-history-edit` label).
- `Verify release tag` now also requires the tag to be an annotated tag with a signature GitHub verifies, and its patch level to follow the previous release on the line with no gaps.
- Repository rulesets in `.github/rulesets/` (protected release branches with required `ci-ok` and signed commits, no `mastodon-X.Y.Z.N` or `mastodon-v*` branches, immutable release tags) and `script/ci/apply_rulesets.sh` to apply them.
- The `Verify release tag` workflow (`release.yml`) creates the GitHub Release for a tag once its checks pass, so releases appear on the repository's Releases page. The notes are the Gemfile pin for the tag followed by the version's CHANGELOG entry (`script/release/release_notes.rb`). Only the highest release tag is marked Latest, and re-running the workflow updates an existing release's notes. The new `github-release` job is the only one with `contents: write`.

### Changed

- CI runs the federation checks next to the smoke and live API checks of the staging rehearsal, not after them (`script/federation/rehearse.sh`, `script/ci/in_background.sh`). The rehearsal had become the last job to finish, by about a minute and a half. The same checks run, in the same job. The measurements are in `docs/ci/performance.md`.
- A pull request with an invalid changelog entry, a broken release flow, a focused spec or an unreadable test manifest no longer starts CI's long jobs (`host-integration`, `upgrade-verification`, `staging-smoke`). They wait for `verification-scope`, which now checks these first. Pushes to a release branch are still verified in full.
- CI finishes sooner, with the same checks. The staging smoke checks post everything that they search for before the first check, so they wait once for Mastodon's search index, which is filled once a minute, and not three times. The `browser` part of `host-core-part` is now two parallel jobs, `browser` for Mastodon's browser tests and `gem-browser` for the gem's own, and the `host-core-part` jobs no longer wait for the `versions` job.
- CI's `host-core` job is split, because it was one of the slowest. Three `host-core-part` jobs run in parallel: two with half of Mastodon's own specs each, and one with the browser tests. `host-core` then merges their results and is blocked when a part, a process or a browser test file is missing, so the evidence a release needs stays the same. Screenshots of failed browser tests are now in the `verification-host-core-part-browser` artifact.
- CI reuses the frontend that Mastodon's specs need, instead of installing its packages and building it in each `host-core-part` and `regressions` job. The cache key covers every file of the Mastodon checkout with the gem's files installed, except a few that the build can't read, so any change to the frontend builds it again. A reused build needs no database, which these jobs don't have yet at that point. The `frontend` and `staging-smoke` jobs still build the production frontend every time.
- `main` takes changes only by pull request with `ci-ok` green, for admins too (new ruleset `.github/rulesets/main.json`, in effect once an admin runs `script/ci/apply_rulesets.sh`). The release workflow's `sync-main` job therefore opens a pull request with the released commit and merges it when GitHub allows (`script/release/sync_main.rb`), instead of writing to `main`. `MAIN_SYNC_TOKEN` now also needs Pull requests write.
- More checks are required before a change can be merged into a release branch or released. `ci-ok` and the release check now need the staging smoke rehearsal, which CI runs for every change that isn't only documentation or repository settings. A new ruleset, `.github/rulesets/release-branches-security.json`, requires `CodeQL` (new alerts, not only that the analysis ran), `dependency-review` and `lint-workflows`. It takes effect when an admin runs `script/ci/apply_rulesets.sh`. `bundler-audit` stays advisory.
- The upgrade verification is required. `CI` calls it, `ci-ok` needs it, and `Verify release tag` requires each of its jobs and their evidence for the tagged commit, waiting up to 90 minutes instead of 45. Pull requests that only touch documentation or repository settings skip it (`script/ci/verification_scope.rb`), and so does `main`. Its artifacts are now named `verification-*`.

### Fixed

- The post visibility that the dashboard sets for a group channel now works. The channel's account posts and boosts with it unless the app chooses another one, and apps get it as `source.privacy`. Before, the setting had no effect and the account's own setting counted. **Check your group channels before you update:** the dashboard's default is "Followers-only", so a channel where nobody chose a visibility starts to post to its followers only. With "Direct", boosts go to the followers, because Mastodon has no direct boosts.
- The account of an active channel can sign in with its password in an app again, on `channel.org` and `staging.patchwork.online`. The sign-in called a method that doesn't exist, so `POST /oauth/token` answered 500 (`spec/requests/channel_login_spec.rb`).
- The federation checks in CI no longer fail when GitHub's runner already uses port 443 on `127.0.0.2`. They look for an address where the port is free (`script/federation/free_address.rb`), and the log names the program that uses it.
- A very long hashtag, for example in a post from another server, no longer stops new posts, accounts and hashtags from being found. Elasticsearch and OpenSearch refuse such a record, and Mastodon 4.7.7 then never indexed what waited with it; `tootctl search deploy` left the post out without an error. Hashtags now have the limit of Mastodon 4.7.9, 512 characters: a post with a longer one is kept without that hashtag, and older ones are left out of the indexes. Run `rake newsmast_mastodon:install` when updating, then `tootctl search deploy` once if posts are missing from the search.
- Signing out in the browser with Cognito now works. Mastodon sent the browser to `/auth/cognito/logout`, but the route was at `/api/v1/patchwork/auth/cognito/logout`, so members got an error page and stayed signed in to Cognito.
- Filtered posts stay out of the feeds on a server that has only one of the settings `Content filters` and `Spam filters`. Before, nothing was filtered there unless both existed.
- A draft is no longer lost when publishing or editing it is rejected, for example because the text is too long. The draft was deleted before the new post was checked. Now it is replaced in the same transaction, keeps its text and attachments when the request fails, and is published once when two requests arrive together.
- `POST /api/v1/drafted_statuses/:id/publish` answers 422 with the unexpected accounts when `allowed_mentions` leaves out a mentioned account, instead of 500.
- `GET /api/v1/timelines/@:username/feed` no longer fails with 500 when the feed has posts. Its links to the next and previous page used a route that doesn't exist.
- `GET /api/v1/timelines/video_local_timeline` leaves out posts caught by the content and spam filters, following the same filter settings as the other timelines.
- CI jobs no longer wait up to 30 minutes for Ubuntu packages when the runner's mirror is slow. The setup action installs the `libvips42` runtime library instead of `libvips-dev`, which pulled in over 200 packages (97 MB), as Mastodon's own CI does, leaves out recommended packages, and keeps the downloaded packages in a cache. A download that takes over two minutes is stopped and continues from Ubuntu's own mirror (`.github/actions/setup/install_packages.sh`). The packages for the browser tests are installed the same way (`script/ci/install_browser.sh`).
- Content and spam filters also check a post when it is edited, on this server or on another one. Before, they checked only new posts, so a filtered keyword or hashtag that was added by an edit stayed visible. An edit doesn't boost the post to the channels again.
- The `host-core` CI job no longer fails now and then in Mastodon's own tests. Its four test processes shared one folder for uploaded files, and Mastodon's test of `tootctl media remove-orphans` deletes every file that isn't in its own process's database. That test now runs by itself, after the others.
- CAMA `POST /api/v1/camfed/members/:sub/suspend` and `DELETE /api/v1/camfed/members/:sub` authenticate like `POST /api/v1/patchwork/accounts/:id/suspend`: with `client_id` and `client_secret` of an application owned by a moderator, who becomes the acting moderator, instead of the unprivileged federation actor. Suspension uses Mastodon's admin account action (strike and audit log). Deletion also requires the Delete user data permission.
- A reply to a local only post, and a local only post that is deleted and redrafted, stay on this server. The web app sent both to other servers unless the author changed the choice by hand. The form to edit such a post now says "Local Only", not "Federated".
- Content filters find a word next to punctuation, such as "casino!" or "(casino)". Before, only a space, `#`, `,` or `.` could follow it.
- `script/upgrade/local_host_check.sh --prepare-dev` creates an admin account that can be used at once. On a new database it waited for approval, so the admin pages and its access token were refused.
- Posts in a thread (`GET /api/v1/statuses/:id/context`) have their `patchwork_post_reactions` again. Mastodon 4.6 moved this endpoint to another controller, so the gem's addition no longer ran. A new spec fails when the gem adds to a method that Mastodon no longer has.
- The label of local-only posts on admin pages has a translation.
- `bin/check-method-drift` and `bin/check-upgrade-impact` (dev tooling, not packaged) no longer miss class methods, scopes, and methods defined in `included do` or `self.prepended`. They also find Mastodon's methods in a class's concerns (`Account::Search`). The check now tracks 35 more methods, 10 of which replace Mastodon's, such as `Tag.find_or_create_by_names`, which Mastodon changed in a 4.7.9 security fix.
- The ruleset for release branches accepts a passing `ci-ok` only from GitHub Actions. Before, anyone with write access could post that status without CI having run. It takes effect when an admin runs `script/ci/apply_rulesets.sh`. New tests check that the required job exists and runs on every pull request, that a release waits for its evidence, and that only approved workflow jobs have write access. `docs/internal/mastodon-upgrade/failure-cases.md` lists every case that must be blocked, with its test.
- `bin/upgrade verify` works on a machine that uses rbenv and a current Elasticsearch or OpenSearch. Replaying the 4.7.6 to 4.7.7 upgrade showed four problems. Host steps ran with the Ruby that started `bin/upgrade` instead of the host's. The `search` step never returned, because the search node kept the pipe it was read through open. The gem's specs failed in a host started with search on; they now use the database search, like Mastodon's own specs. And a missing host Ruby or a search engine without a working Java was only found minutes into `verify`: `plan` and `analyze` now report them.
- Hashtag search with Elasticsearch or OpenSearch finds partial matches again. The gem filtered on an `is_banned` field that the hashtag index doesn't have, so only a hashtag typed in full was found. Mastodon's own search is used now; banned hashtags are unlisted, which keeps them out of the index.
- `tootctl search deploy` no longer puts banned accounts into the account index. Mastodon's importer ignores the scope of the gem's index, so each deployment brought them back into search. Accounts that earlier deployments added stay in the index until it is rebuilt: run `bin/tootctl search deploy --reset-chewy` once. Search is incomplete while that runs.
- Account search through the database leaves out accounts that asked to be deleted, as Mastodon 4.7 does, and `local_only` account search leaves out banned accounts.
- The federation choice in the composer shows "Federated" and "Local Only" instead of their descriptions. Both texts of each choice shared one message ID, so extracting the translations kept only the description. The message IDs are now `compose.federation.*`: run `bin/rails newsmast_mastodon:install` and `yarn i18n:extract` in the host, then build the frontend.
- A hashtag that is marked both unlisted and not usable can no longer be posted. The gem hid unlisted hashtags from Mastodon's check. Hashtags that are only unlisted, such as those banned by keyword filters, can still be posted.
- An edit to a remote post no longer fails as a whole when one of its hashtags isn't valid, such as `#2024`. The gem returned an unsaved hashtag where Mastodon raises an error that its callers skip.
- Email subscription mails have their own footer again, with the privacy policy link. The gem's mail layout always showed the default footer.
- Quoted posts include `local_only` in the API, as they already did in streaming.
- Without a "Long posts" setting, the post length limit is Mastodon's own `MAX_CHARS` instead of a fixed 500. Both are 500 in 4.7.7.
- `bin/check-host-diff --release` no longer rejects correct host pins. Bundler locks an annotated tag's own object ID as `revision:` in `Gemfile.lock`, but the check accepted only the commit the tag points to. It now accepts either for the approved tag, and still rejects any other revision.

### Security

- The password reset of the apps (`/api/v1/custom_passwords`) let anyone who knew an email address take over the account: its 4-digit code could be guessed without a limit, and expired only when the caller asked for that. Now a user has ten tries in 24 hours, also when new codes are sent, and one IP address has 50 wrong ones for the resets of all users together; then the answer is 429. Tries for a reset are counted apart from those for a sign-up or an email change. The code of a reset always expires after 30 minutes, that of a sign-up or an email change after 24 hours. A password can be set only once, with the ID of the reset whose code was accepted, and no longer with an access token. Without a code, or with a revoked token, `verify_otp` gives no access token. The requests of the apps don't change.
- Anyone who knew an email address could break the two-factor sign-in of that account by asking for a password reset in an app: the mailed code replaced the authenticator secret. The codes are now kept in Redis, apart from `otp_secret`. Codes mailed before the update no longer work; people have to ask for a new one. Someone who already lost two-factor sign-in this way needs an admin to turn it off once. With two-factor sign-in on, or with a reset still open, `change_password` no longer refuses the request.
- A password reset in an app signs out every other session and app, as Mastodon's own reset does. It also cancels an email change that wasn't confirmed yet, and stops push notifications to every device until its app is opened again. Before, whoever had access kept it. The app that did the reset stays signed in, with a new access token.
- A password reset in an app no longer goes around two-factor sign-in. The mailed code signed the app in, without the second factor. Users with an authenticator app or a security key now get Mastodon's own reset link by mail instead of a code. The link only sets the password, and they sign in with both factors afterwards. The API answers as before, so it doesn't tell who has two-factor sign-in.
- Wrong codes for the resets of one user are now limited to 20 in 30 days too, not only to 10 in 24 hours. With only the daily limit, someone who kept trying would have guessed a 4-digit code within a year with a chance of about 30%. When the tries are used up, the user gets Mastodon's reset link, so nobody can be locked out this way. `OTP_CODE_LENGTH` makes the codes longer, once all apps accept that.
- Changing the email address in an app now proves that the new address belongs to the user: the code goes to the new address, where it went to the old one, and counts for that address only. The old address gets Mastodon's notice about the change. The account stays confirmed meanwhile. Before, Mastodon deleted an account a week after an email change that wasn't finished. A finished change no longer turns off "discoverable", sends the welcome mail again, or approves an account that waits for a moderator, and the address of a community admin changes only when the code was accepted. The code for a change that is open during the update has to be asked for again.
- Access tokens that were revoked or have expired no longer work for `change_password`, `change_email`, the relays API and `getLocalOnlySetting`. Tokens with only the `read` scope can no longer change settings, the language, push registrations, relays or the newsletter, or delete the account. That needs `write` or `write:accounts`; for push registrations `push` is enough too, and for relays only `write` counts.
- `bristol_cable_sign_in` created a confirmed and approved account for anyone who called it, on every server. It now exists only on `thebristolcable.social`, asks the Bristol Cable whether the email address and password belong to a member, and applies Mastodon's rules for usernames. It no longer leaves an account without a user behind when something isn't valid.
- Resetting a password in an app no longer approves an account that waits for a moderator. It also no longer turns off "discoverable" or sends the welcome mail to somebody who had already confirmed the address.
- `subscribe_leicester` let any signed-in user subscribe or unsubscribe any email address in the Ghost newsletter. It now works only for the user's own address, which apps may leave out, and answers 403 for others. Addresses with a plus sign are found.
- Deleting, pinning or unpinning a "Local Only" post sent its address to the servers of all followers. Now only servers with an account that reacted to the post get the notice about a deletion, so that a copy from an earlier version is removed. Deleting a "Local Only" post that quotes a local post doesn't send its address either.
- Entering the code of a sign-up in an app approved the account, even when the server requires an approval or a rule for the email domain, the IP address or the username does. Now the code only confirms the address, and Mastodon decides as for a sign-up on the website: the account waits, the moderators get a mail, and the welcome mail comes after the approval. Until then the apps get 403 "Your login is currently pending approval". Servers with open registrations work as before. **Before updating**, check Administration > Server settings > Registrations: with "Approval required for sign up", somebody has to approve the sign-ups of the apps from now on, also those with a waitlist invitation code.
- `add_custom_boost_bot_status` and `remove_custom_boost_bot_status` accepted the credentials of any app, and anyone can register one without signing in. So anyone could add posts to the "For you" timeline and remove them. The app now has to belong to an active user whose role has the "Manage Taxonomies" permission; others get 403, and the server logs which app it refused. **Before updating**, check who owns the app behind each `{USERNAME}_CLIENT_ID`, on the server that `{USERNAME}_INSTANCE_URL` points to. An app without an owner has to be replaced by one that such a user creates under Preferences > Development.
- `DELETE /api/v1/patchwork/account_deletion/:id` deleted whichever account it was given, for any signed-in user, also with a read-only token. It now deletes only the account of the person who asks, answers 404 for any other ID, and needs the `write` or `write:accounts` scope.
- The gem's own tests use SimpleCov 1.3.3, which fixes GHSA-v34c-wjr3-v6v9: a crafted result file could make its report read files outside the project. SimpleCov is a development dependency, so servers with this gem aren't affected.
- "Local Only" posts can now be read only by people signed in on the same server. They were kept from being delivered to other servers, but anyone could still read them: through the post's address (page, ActivityPub object, embed and API), the outbox, pinned posts, replies, RSS feeds, and the public, hashtag, profile and trends API. Visitors who aren't signed in and other servers now get "not found", and lists leave the posts out. The server also no longer sends them out through poll results, quote requests to other servers, email subscriptions, shared annual reports, or the `BOOST_POST_ENABLED` and `REBLOG_ENABLED` integrations. This applies to existing local-only posts too. Copies that other servers or caches already fetched aren't removed.
- CAMA Cognito ID tokens with a `nbf` (Not Before) claim that isn't a number, such as `"never"` or `""`, are rejected. jwt 2.x reads text as `0`, so its Not Before check passed (GHSA-gp6v-qjfx-hrxc). The fix, jwt `>= 3.3.1`, can't be used yet because Mastodon 4.7.7's `webpush` requires jwt `~> 2.0`, so `bundler-audit` ignores the advisory until the host allows jwt 3.x.

### Upgrade notes

Before updating a server:

- With "Approval required for sign up" (Administration > Server settings > Registrations), sign-ups from the apps now wait for a moderator. Make sure that somebody approves them.
- Check that the owner of the app behind each `{USERNAME}_CLIENT_ID` has the "Manage Taxonomies" permission, on the server that `{USERNAME}_INSTANCE_URL` points to. Otherwise the posts of that boost bot stop arriving.
- Set the post visibility of each group channel in the dashboard. The default is "Followers-only", and it now takes effect.

When updating:

- Re-run `bin/rails newsmast_mastodon:install` and `yarn i18n:extract`, run `bin/rails db:migrate`, and rebuild the frontend assets. There is one new table, `patchwork_account_owners`.
- Restart the web and Sidekiq processes together. Codes that were mailed before the update stop working, so people have to ask for a new one.
- Run `bin/tootctl search deploy --reset-chewy` once if the server uses search, to take out banned accounts and add posts that are missing.

## [4.7.7.0] - 2026-12-12

Ported the hardening from TheNewsmastFoundation/newsmast-mastodon (4.6.5.1 and later).

### Changed

- Target Mastodon 4.7.7. Its critical LD-signature fix and other upstream fixes
  require the 4.7.7 host; updating this gem alone does not apply them.
- The upstream files tracked by the override drift manifest are unchanged
  from 4.7.6.
- The gem is no longer published to RubyGems. A release is now a signed `vX.Y.Z.N` tag on the `mastodon-X.Y.Z` branch, and hosts pin it with `git:` and `tag:` in their Gemfile. The tag-triggered workflow (`release.yml`, now `Verify release tag`) no longer builds and publishes the gem; it checks that the tag matches `NewsmastMastodon::VERSION`, that the tagged commit is on `mastodon-X.Y.Z`, that `CHANGELOG.md` has a dated entry for the version, and that the specs, RuboCop and the gem build pass. The release runbook, upgrade guide, runbook and governance policy are updated to match.
- `host-integration` runs on every pull request and push against upstream Mastodon at the target version, and the override drift check has its own `override-drift` job.
- `changelog-policy` and `dependency-review` also run on pushes to `main`.
- Host-mode specs load the engine correctly, and the previously skipped serializer/validator specs run against real records.
- Release workflow no longer waits for RubyGems propagation.
- Bumped `ruby/setup-ruby` to v1.342.0 so CI can install Ruby 4.0.10, which Mastodon 4.7.6 requires.
- Fixed RuboCop layout offenses (array bracket spacing, trailing whitespace and newlines) that failed `lint`.
- `spec/spec_helper.rb` works with SimpleCov 1.x (bundled by Mastodon 4.7.6), which removed `SimpleCov.running`, so host-mode specs load again.
- Replaced the Markdown issue templates with YAML issue forms and added `.github/labels.yml`.
- CI (`ci.yml`) and the `Security` workflow also run on pushes to the `mastodon-*` release branches, not only `main`, so every commit merged into a release line is checked after it lands.

### Added

- Host integration coverage for rejecting signed ambiguous JSON-LD while
  accepting a valid unambiguous signature.
- Method-level upgrade drift check (dev tooling, not packaged). `bin/check-method-drift <upstream checkout>` finds every instance method (including `attr_*` accessors) that a module prepended in `config/initializers/prepend_concerns.rb` defines without calling `super`. Each such method replaces the upstream one, so an upstream fix inside it never runs. The check compares the exact source of the upstream method, taken only from the host class's own body, with the baseline in `config/method_baselines.yml` and fails on any change. It also fails when upstream removes a replaced method or starts defining a method the gem recorded as gem-only. The `override-drift` CI job runs it against the target upstream tag, and `spec/compatibility/method_baselines_spec.rb` fails when an override is added without a baseline. Baselines are recorded against Mastodon v4.7.7: 117 replacing methods, 54 of which shadow an upstream method (the runbook previously listed 4).
- Account suspension API: `POST /api/v1/patchwork/accounts/:id/suspend` and `/unsuspend`, authenticated with the `client_id` and `client_secret` of an app whose owner is an active user; the action runs as that user, with Mastodon's admin permission checks and action log. `DELETE /api/v1/accounts/remove_badge` removes the `Status: Pending` profile field, which signup adds when `ACCOUNT_SIGNUP_PENDING_STATUS_FIELD_ENABLED=true`.
- Opt-in iOS app icon badge: with `IOS_NOTIFICATION_BADGE_ENABLED=true`, push notifications carry the unread notification count as the badge. It is off when unset, and incoming cross-instance badges are dropped then too.
- Swahili (`sw`) UI locale. The engine registers locales that upstream Mastodon doesn't ship after I18n is initialised (and again after eager loading in production), falling back to English for untranslated strings.
- `bin/rails newsmast_mastodon:relay_feed:backfill` fills the `feed:relay:<domain>` Redis feeds from statuses already in the database for each `CUSTOM_RELAY_DOMAINS` entry (or `DOMAINS=`). It takes only public statuses, as relays forward only those, so unlisted, followers-only and direct posts never reach a relay timeline. It is a dry run unless `DRY_RUN=false`. Ported from `mastodon-4.6.5.3`, where it was listed as "Relay feed generation" but never reached the later release lines.

### Security

- Re-pinned `actions/attest-build-provenance` (release workflow) and `github/codeql-action` to verified release commits. zizmor now runs its online audits, so unverifiable pins fail `lint-workflows`.
- Bumped the development dependency `puma` to `~> 7.2, >= 7.2.3` to resolve `bundler-audit` advisories.

### Fixed

- Mastodon's `UpdateAccountSummariesToVersion3` (`20260728145403`) and `ConvertMaterializedViewsToTables` (`20260804081821`) migrations no longer fail in a loop with `PG::InsufficientPrivilege: must be owner of index index_account_summaries_on_account_id`. This happened on databases where the `account_summaries` / `global_follow_recommendations` materialized views belong to a different PostgreSQL role than the one running the migrations, for example after a `pg_restore --no-owner` run as `postgres` whose ownership fix-up only covered tables. A new gem migration (`20260728145402_ensure_materialized_view_ownership`) runs just before them and also checks the `instances` materialized view. If the migration role is a superuser or a member of the owner role, it makes itself the owner of the views; indexes and grants carry over. Otherwise it stops with the exact `ALTER MATERIALIZED VIEW ... OWNER TO ...` statements a database superuser has to run once. It changes nothing when the owners already match or both stock migrations have run.
- Mastodon's `AddUniqueIndexOnAccountsUri` post-deployment migration no longer fails in a loop on databases with duplicate `accounts.uri` values and extra tables that reference `accounts` (e.g. `mammoth_notification_tokens`). The failure alternated between a foreign key violation and "relation already exists". A new gem post-deployment migration (`20260720104057_prepare_accounts_uri_deduplication`) runs just before it. It drops a leftover INVALID `index_accounts_on_uri`, moves rows in blocking (`NO ACTION`/`RESTRICT`) foreign keys that the stock migration doesn't handle to the account it keeps, and makes the `mammoth_notification_tokens` foreign key `ON DELETE CASCADE` when that table exists. It changes nothing on instances without duplicates or those tables.
- The same stock migration also failed when deleting a duplicate account cascaded to a local `users` row that is referenced without `ON DELETE CASCADE` (e.g. `mammoth_communities_users.user_id`, from Mammoth sign-ins on remote accounts). A second gem post-deployment migration (`20260720104056_move_duplicate_account_users`) moves such a user to the account the stock migration keeps, so the login, tokens and memberships survive. If the kept account already has a user, it moves the blocking rows to that user instead. It also drops a leftover INVALID `index_accounts_on_uri`, which matters for databases where `20260720104057` already ran. It does nothing when no table references `users` without cascading, which is the case in stock Mastodon.
- Creating a database from the host's `db/schema.rb` (`db:setup`, `db:prepare`, `db:schema:load`, `db:reset`, `mastodon:setup`) now runs the gem's migrations. Existing databases affected by this can run `bin/rails newsmast_mastodon:repair_migrations`.
- `bin/rails newsmast_mastodon:install` no longer fails on a fresh host: the installation guard now recognises the task when `bin/rails` hands it to Rake.
- `LongPost::DraftedStatusSerializer` now removes `application_id` from `params` (the jsonb column returns string keys, so it was always included).
- `NewsmastMastodon::ServerSetting.get_long_post` prefers the Dashboard's `server_settings.key = "long_posts"` row when that column exists.
- Alt-text eligibility in `NewsmastMastodon::Concerns::MediaAttachmentConcern` is nil-safe when the parent status has been deleted. Renamed `#local_or_reblogged_status?` to `#locally_authored?`.
- `NewsmastMastodon::ReblogChannelsWorker` builds post URLs from the server's web domain (`WEB_DOMAIN`, falling back to `LOCAL_DOMAIN`) instead of the hardcoded `channel.org`.
- Fixed test data leaking between examples on Postgres, and added `server_settings.key` to the Postgres CI bootstrap and the dummy schema.
- `20260728145402_ensure_materialized_view_ownership` no longer stops with `StrongMigrations::UnsafeMigration` when it takes ownership of the materialized views; the `ALTER MATERIALIZED VIEW ... OWNER TO` statements are now wrapped in `safety_assured`. Before, it only worked when the owners already matched.
- Fixed the 11 `host-integration` failures on the 4.7.7 line. Apart from the ownership migration above, the causes were in the specs. The spec suite's start-up truncation removed Mastodon's seed data, so `Fabricate(:moderator_user)` got no role and the account suspension requests returned 403. Host mode now loads `db/seeds` again after the truncation. The materialized-view ownership and accounts URI deduplication migration specs now present the stock Mastodon migrations as pending; a host database built from `schema.rb` records them as run, which makes these migrations skip themselves as designed. The `SchemaLoadMigrations.migration_paths` spec now expects `db/post_migrate` next to `db/migrate`.
- Fixed order-dependent account suspension spec failures (403 in some random orders). The spec's moderator was only approved when an earlier example had set `Setting.registrations_mode = "open"`: Mastodon caches settings in `Rails.cache`, which the database rollback doesn't reset. Host mode now clears `Rails.cache` after each example, like Mastodon's own specs, and the suspension spec approves the app owners itself.
- When `bin/rails newsmast_mastodon:install` runs outside a Mastodon host, its setup steps no longer tell you to add `gem 'newsmast_mastodon', '4.5.11'`. They now show the Gemfile line for the running gem version, pinned to its release tag (`git:` with `tag: "vX.Y.Z.N"`), since the gem is not published to RubyGems.
- Users created through the app sign-up API (`AppSignUpServiceExtension`) now get `current_sign_in_at` and `last_sign_in_at` set, because issuing the access token is a sign-in. Without them `FeedManager` treated the new user as inactive and didn't merge followed accounts' posts into their home feed. Ported from `mastodon-4.7.6`.

### Upgrade notes

- Re-run `bin/rails newsmast_mastodon:install`, migrate as appropriate for the
  database, and rebuild frontend assets. Validate on an isolated host first.

## [4.7.6.0] - 2026-12-12

First gem release for Mastodon 4.7.6.

### Added

- Compatibility coverage for Mastodon 4.7.6 runtime, auth, migration, Chewy,
  frontend, and view behavior.

### Changed

- Bumped compatibility contract to Mastodon 4.7.6.
- Updated the gem CI host-integration default to
  `patchwork-mastodon-4.7.6`.
- Re-based vendored frontend and view overrides onto Mastodon 4.7.6 upstream
  files while preserving Newsmast fork behavior.

### Upgrade notes

- Re-run `bin/rails newsmast_mastodon:install` after upgrading.
- Run `bin/rails db:migrate` and rebuild frontend assets.
- The gem now ships post-deployment migrations in `db/post_migrate`. Like Mastodon's own, they are skipped while `SKIP_POST_DEPLOYMENT_MIGRATIONS` is set.
- Ruby 4.0.10 and Node 24.19 are the target Mastodon 4.7.6 runtimes.

## [4.6.10.0] - 2026-12-12

First gem release for Mastodon 4.6.10. Supersedes the `4.6.5.2`/`4.6.5.3`
version strings that were set on the development branch but never tagged or
published; their changes are listed here.

### Upgrade notes

- No new gem migrations. Mastodon 4.6.6–4.6.10 ship no core migrations.
- Re-run `bin/rails newsmast_mastodon:install` after upgrading (no vendored
  file changed upstream, but the install step is required on a fresh
  4.6.10 snapshot).
- Host Ruby is now 4.0.9 (within the supported `>= 3.3.0, < 4.1.0` range).

### Added

- Cross-instance push notification system and unread notification count in push payloads.
- Auto-follow of default accounts, configurable via environment and dashboard (`newsmast_mastodon:auto_follow` task).
- CiviCRM role assignment API/worker (`CSID_ROLE_ASSIGNMENT_ENABLED`), including the Fellows role.
- Email branding task for header/footer logos (`newsmast_mastodon:email_branding`).
- Task to remove CSID badge fields from accounts.
- Direct-message attachment translations for multiple languages.
- `spec/compatibility/override_manifest_spec.rb`: fails CI when a file installed by `newsmast_mastodon:install` is missing from `config/override_baselines.yml`.

### Changed

- Bumped compatibility contract to Mastodon 4.6.10 (`VERSION = "4.6.10.0"`, `mastodon_version_requirement = "4.6.10"`).
- `NewsmastMastodon::Concerns::DraftStatusService` no longer copies `PostStatusService#call`; draft support is now a set of `super`-calling hooks (`preprocess_attributes!`, `process_status!`, `postprocess_status!`, `bump_potential_friendship!`, `idempotency_duplicate`). Upstream's idempotency lock and duplicate handling now apply to drafts and normal posts.
- Gem CI host-integration default ref is now `patchwork-mastodon-4.6.10`, on Ruby 4.0.9.
- Chewy index overrides (`accounts_index.rb`, `statuses_index.rb`, `public_statuses_index.rb`) are now tracked by the override drift manifest.

### Fixed

- Double-submitting a post with the same `Idempotency-Key` no longer bypasses upstream's redis lock (the gem's `#call` copy predated it), so concurrent requests can no longer create duplicate posts. Picks up upstream fix #40439.
- Repeating a draft request with the same `Idempotency-Key` now returns the existing draft instead of raising `ActiveRecord::RecordNotFound`.
- Drafts silently dropped by Antispam no longer raise `NoMethodError` (`patchwork_drafted_status` typo).
- `bin/rails newsmast_mastodon:install` now runs on a fresh host. The installation guard didn't recognise the task under `bin/rails` because Rails has already consumed `ARGV` by then, so it blocked the very task it asks you to run. It now also checks `Rake.application.top_level_tasks`.
- Admin dashboard/reports: anonymous visitors are redirected to sign-in again instead of getting a 403 from upstream's new admin permission check (GHSA-62j4-hvj7-px3f). Authentication now runs via `prepend_before_action`.
- Long-post character limit handling and auto-update of the max characters in the web UI.
- Signup reason handling in account creation; reblogs scope method name in account statuses filter.
- Favourite/mention handling in `CustomNotificationService`; token management in `FirebaseNotificationService`.

### Security (upstream, verified compatible)

- GHSA-288h-6j8h-6x5j (ActivityPub identifier verification), GHSA-vx32-x96w-qq65 (2FA password bypass for LDAP/PAM/SSO), GHSA-vgm8-frgh-rh2v (JSON-LD DoS), GHSA-62j4-hvj7-px3f (disabled staff admin API access): no gem override shadows the fixed code. See `docs/internal/mastodon-upgrade/reports/report-4.6.10.md`.
- `POST /api/v1/accounts` is now blocked when `SSO_ACCOUNT_SIGN_UP` is set (upstream #40681); the gem's `AccountsCreation#create` override sits behind upstream's `check_enabled_registrations` and inherits this.

## [4.6.5.1] - 2026-08-21

### Changed

- Renamed `NewsmastMastodon::Concerns::MediaAttachmentConcern#local_or_reblogged_status?` to `#locally_authored?` to match its actual behaviour.

### Fixed

- Simplified the alt-text eligibility check in `NewsmastMastodon::Concerns::MediaAttachmentConcern`: removed the redundant `status.reply?` and `status.reblog? && status.account.domain.nil?` branches (both unreachable or already covered by `status.local?`) and made the status lookup nil-safe so alt-text generation no longer raises when the parent status has been deleted.

## [4.6.5.0] - 2026-08-10

### Added

- Added upgrade report and runbook tracking for Mastodon 4.6.5.
- Added `app/javascript/mastodon/features/compose/containers/compose_form_container.js` to the frontend override drift manifest.

### Changed

- Bumped compatibility contract to Mastodon 4.6.5 (`VERSION = "4.6.5.0"`, `mastodon_version_requirement = "4.6.5"`).

## [4.6.3.0] - 2026-07-24

### Added

- Documented and prepared the upgrade path for Mastodon 4.6.3 in the internal upgrade runbooks and reports.
- Added runtime dependencies `jwt`, `faraday`, and `parslet` to `newsmast_mastodon.gemspec`, pinned to the compatible version lines used by Mastodon 4.6.3.
- Added `docs/internal/peer-dependencies.md` documenting gems supplied by the host Mastodon application and the engine's own runtime dependencies.
- Added `SUPPORT.md` with support routing and response expectations.
- Added `MAINTAINERS.md` to document ownership and review responsibilities.
- Added `GOVERNANCE.md` with decision, merge, and release policy.
- Added `config/data/README.md` with starter-pack data provenance guidance.
- Added per-directory provenance records under `config/data/*/PROVENANCE.md`.
- Added `NOTICE` with license and dependency attribution guidance.
- Added `newsmast_mastodon:backfill_csid_badge_fields` rake task to populate blank account profile fields from CSID CiviCRM membership groups, with `DRY_RUN`, `BATCH_SIZE`, and `EMAIL` targeting support.

### Changed

- Aligned `newsmast_mastodon.gemspec` with host Mastodon 4.6.3: Rails `~> 8.1.0`, Ruby `>= 3.3.0, < 4.1.0`, Sidekiq `~> 8.1.0` for development, and host-compatible runtime dependency lines.
- Updated `CODE_OF_CONDUCT.md` enforcement contact details.
- Expanded `CONTRIBUTING.md` with versioning, breaking-change, and release guidance.
- Aligned `CONTRIBUTING.md` release checklist with checksum and provenance attestation workflow steps.
- Added community/governance/support links to `README.md`.
- Linked non-security conduct reporting path from `SECURITY.md`.
- Hardened release workflow with checksum generation and build provenance attestation.
- Cross-linked governance, maintainer, and support documents for easier navigation.
- Refactored CI workflows to use a shared runtime setup action, added per-job timeouts, and introduced `ci-ok` as a stable aggregate required check.
- Added `no-changelog` PR label bypass support to `changelog-policy` for approved non-behavioral changes.
- Dropped end-of-life Ruby 3.1 from CI and aligned the pipeline with the declared support floor; CI now runs on Ruby 3.2, 3.3, and 3.4. Documented CI Ruby version coverage in `README.md`, `CONTRIBUTING.md`, and `docs/ci/jobs.md`.
- Expanded security automation with `bundler-audit` and workflow linting (`actionlint` + `zizmor`) and tightened dependency-review severity gating.
- Hardened release gating with a protected `rubygems` environment and verification that release tags are ancestors of `main`.
- Updated branch/tag ruleset definitions to require the new checks, enforce linear history, protect `v*` tags, and skip Copilot review on draft PRs.
- Grouped Dependabot major updates for Bundler and GitHub Actions to reduce update noise.
- Updated CSID signup flow to persist up to four `CSID Badge` account fields from CiviCRM `user_groups` (excluding `Newsletter sign-up`) during account creation.
- Expanded `NewsmastMastodon::CivicrmMembershipCheckService` to return extracted `user_groups`, support `force_remote:` checks, and handle multiple CiviCRM response shapes more robustly.
- Adjusted mention notification copy selection in `CustomNotificationService` to account for notification request presence together with direct/public visibility.

### Fixed

- Fixed `spec/dummy/db/schema.rb` declaring `ActiveRecord::Schema[8.1]`, which broke Postgres-backed specs under Rails 8.0 by causing `maintain_test_schema!` to abort and leave bootstrap tables unreachable.

## [4.5.11] - 2026-06-15

### Fixed

- Resolved single-gem sync regressions in the consolidated engine.
- Fixed API V1 behavior across account, channel, timeline, settings, webhook,
    notification token, drafted status, and local-only post endpoints.
- Aligned search indexing and support layers (Chewy indexes, authentication/user
    preparation concerns, helper behavior, and spec/dummy routing harnesses).
