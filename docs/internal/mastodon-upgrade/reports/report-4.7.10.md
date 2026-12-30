# Mastodon 4.7.7 to 4.7.10 upgrade report

[**NM-2158**](https://binary-lab.backlog.com/view/NM-2158) · Local rehearsal · 2026-12-30

**Candidate prepared for isolated verification.** Aung Kyaw Phyo
approved intake, implementation, the port and the three baseline changes. Codex (GPT-6) prepared this report.
No tenant baseline, release, deployment or candidate CI result is claimed.

## Intake

```text
FROM_VERSION:    4.7.7
TO_VERSION:      4.7.10
TARGET_TAG:      v4.7.10
TARGET_COMMIT:   780d9f0af4b72c84fd0d17a62609887d1582cc4f
GEM_BASE_BRANCH: mastodon-4.7.7 (095a3e1f0b1323109802b3ba3937d524579ff6cd)
GEM_WORK_BRANCH: feat/mastodon-4.7.10
GEM_DEV_BRANCH:  mastodon-4.7.10 (not yet on origin)
GEM_VERSION:     4.7.10.0 (unreleased)
```

### Previous cycle

The base includes v4.7.7.1 at a6b78305. Base CI and Security succeeded.
The [previous report](report-4.7.7.md#outstanding-gates) still has five open
items covering distribution and CI, two pending host examples and security
checks, translation and frontend build, search and smoke tests, and release
and rollout approvals. Reconcile those records before release.

### Upstream changes

The 44 changed files include Gemfile.lock and no migrations. All three releases
specify dependency installation with Bundler and immutable Yarn installs for
non-Docker systems and restarting all processes. Docker users restart all
processes. No live services were changed.

- [4.7.8](https://github.com/mastodon/mastodon/releases/tag/v4.7.8) fixes a deck redirect and updates dependencies. Check disabled-user quote permissions, VCDI context loading and proof forwarding.
- [4.7.9](https://github.com/mastodon/mastodon/releases/tag/v4.7.9) protects search ingestion from long tags and updates dependencies. Check key revocation and expiration.
- [4.7.10](https://github.com/mastodon/mastodon/releases/tag/v4.7.10) fixes proof handling, LDAP/PAM authentication and canonical email blocks, permits updates to old tags and restores the disabled directory 404. The three linked advisories returned 404 at intake. Confirm details before closing the security review.

## Impact analysis (RUNBOOK Phase B.5)

[Proposed test mappings](impact-4.7.10.yml) expand the initial 3 needs-fix
and 11 unknown rows to **3 needs-fix and 18 unknown** with no host evidence
(exit 1). The extra rows identify individual fixes and advisories. The subsequent port review approved Tag.find_or_create_by_names and both
status index overrides. Only those three baseline hashes changed. Host evidence
is still required for each approved decision. Commit b7c58de5160e only changes
SECURITY.md and still needs a maintainer disposition.

| Area | Port and remaining checks |
| --- | --- |
| Tag.find_or_create_by_names | Skip invalid names, preserve banned-tag lookup and uniqueness retry, yield only retained tags. Verify the new mixed batch and legacy edit specs on the host. |
| StatusesIndex and PublicStatusesIndex | Compared both installer transforms with upstream. Both already project tags through `status.tags.indexable`. Retain `without_banned` and verify both installed indexes, TagsIndex, queued ingestion and full rebuild. |
| Federation and posting | Relay creation and update broadcasts call super. Run proof, forwarding, key lifecycle, posting and quote request suites. |
| Authentication and boot | Check SAML and CAMFED, JSON-LD context loading, Redis configuration, LDAP/PAM, canonical email, redirects and directory responses in the installed host. |

## Gem changes

Updated version metadata and compatibility documentation. Removed the gem's
fallback tag validation, scope and TagsIndex adapter. Mastodon now owns all
three and normalizes display names. The gem still filters banned tags.

## Local host test

Intake run `20261230T062204Z-6360b9` prepared two checkouts at the target
commit with isolated PostgreSQL and Redis, now stopped. OpenJDK 21 resolved
the Elasticsearch preflight error. The bare version probe needed Rails,
but Version.to_a returned 4.7.10. Pre-port compatibility had 140 examples,
zero failures and zero pending. Both drift checks failed as described above.
This run predates the edits and cannot verify the candidate.

### Regression results

- Ruby 3.4.7 and Bundler 4.0.18. The standalone mixed-tag test reproduced
  RecordInvalid before the fix. It and version sync passed after the fix (5/5).
- `script/check.sh` passed RuboCop, API verification and standalone RSpec
  (2,014 examples, 0 failures, 447 pending). 430 require Mastodon, 15 require
  PostgreSQL, one needs advisory locks and one needs current_database.
- The five new host protection examples were added after that suite started.
  Separate RuboCop passed. The final focused run across compatibility,
  tag, search index and host protection specs had 157 examples, 0 failures,
  15 pending for the Mastodon host.
- Ruby 4.0.10 isolated probes loaded target sources. In-memory SQLite verified
  mixed input, yielded tags, banned lookup, legacy updates and exclusion from
  the indexable scope with Chewy callbacks disabled. Synthetic directory
  backends verified second-factor rejection. Redirect and internationalized
  email checks passed. These probes do not exercise a complete Rails host.
- Local logs and probes are in `tmp/upgrade/4.7.10/20261230T062204Z-6360b9/`.

## Feature confirmation and developer verification

Strict host, database upgrade, real search, browser, API, federation and
manual smoke tests have not run on a committed candidate. Use a fresh run
after signing. Compare its evidence with the mapped tests and review all
pending cases. The tenant schedule is tracked separately in NM-2132.

## Outstanding gates

- [x] Intake and implementation plan approved at STOP 1 and STOP 2.
- [x] Review the tag port and two retained index overrides, record human verdicts and refresh only the approved baselines.
- [ ] Resolve advisory and prior-cycle evidence gaps. Verify a clean signed candidate with a fresh plan and publishability check.
- [ ] Obtain STOP 3 authorization before any push or PR. Require maintainer review and green CI at STOP 4.
- [ ] Verify the signed release tag, host pin and staging smoke tests before separate production approval.
