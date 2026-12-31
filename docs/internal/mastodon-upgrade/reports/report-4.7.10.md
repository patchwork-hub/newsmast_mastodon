# Mastodon 4.7.7 to 4.7.10 upgrade report

[**NM-2132**](https://binary-lab.backlog.com/view/NM-2132) · Local rehearsal · 2026-12-31

**Both local gates passed for signed candidate `82becd8`.** Aung Kyaw Phyo
approved intake, implementation, the hashtag port and three baseline changes.
This report records that completed rehearsal. Subsequent commits require
their own signed verification run. See NM-2132 for the latest run and release
checks. No tenant baseline, GitHub CI result or deployment approval is implied.

## Intake

```text
FROM_VERSION:    4.7.7
TO_VERSION:      4.7.10
TARGET_TAG:      v4.7.10
TARGET_COMMIT:   780d9f0af4b72c84fd0d17a62609887d1582cc4f
GEM_BASE_BRANCH: mastodon-4.7.7 (cbb845b087c274d3e5fa8aae07d55874ba57e9c5)
GEM_WORK_BRANCH: feat/mastodon-4.7.10
GEM_DEV_BRANCH:  mastodon-4.7.10 (not yet on origin)
GEM_VERSION:     4.7.10.0 (unreleased)
```

### Previous cycle

The [previous cycle](report-4.7.7.md#outstanding-gates) has evidence for
distribution through v4.7.7.1, the two host skips and the frontend rebuild.
The candidate includes the API signup fix from PR #134 and release metadata
from PR #135. The 20 inspected host branches tracked 4.7.7.2 at `cbb845b`.
No matching signed release was found. The database plan selected v4.7.7.1
and v4.6.10.0 with no confirmed deployed baseline. Operations still needs
to confirm actual deployment pins, manual acceptance and approval records.

### Upstream changes

The 44 changed files include Gemfile.lock and no migrations. All three releases
specify dependency installation with Bundler and immutable Yarn installs for
non-Docker systems and restarting all processes. Docker users restart all
processes. No live services were changed.

- [4.7.8](https://github.com/mastodon/mastodon/releases/tag/v4.7.8) fixes a deck redirect and updates dependencies. Check disabled-user quote permissions, VCDI context loading and proof forwarding.
- [4.7.9](https://github.com/mastodon/mastodon/releases/tag/v4.7.9) protects search ingestion from long tags and updates dependencies. Check key revocation and expiration.
- [4.7.10](https://github.com/mastodon/mastodon/releases/tag/v4.7.10) fixes proof handling, LDAP/PAM authentication and canonical email blocks, permits updates to old tags and restores the disabled directory 404. The three linked advisories returned 404 at intake. Confirm details before closing the security review.

## Impact analysis (RUNBOOK Phase B.5)

The [test mappings](impact-4.7.10.yml) and paired results resolved all 21 rows.
The 161 method and nine override checks matched. Only the approved tag method
and two status index baselines changed. Commit `b7c58de5160e` changed only
`SECURITY.md`. Mixed code and policy changes still require review.

- The tag port skips invalid names while retaining banned-tag lookup and the
  uniqueness retry. Mastodon supplies validation, the indexable scope and
  TagsIndex. Both status indexes retain the banned-tag filter.
- Both paired runs used gem `82becd8e5d09634827b4df5cc8807a42b102d930`.
  On 4.7.7 (`9ba2d5b`), 11 examples failed for the recorded reasons and two
  controls passed. All 13 passed on 4.7.10. The 203 engine and 650 upstream
  examples passed with no skips, including eight proof cases and six synthetic
  SAML callbacks. These are local results, including a replay of CI settings.
- The initial partial clone lacked old Git objects. Recovering 40 blobs by
  object ID corrected three false additions. The follow-up checker uses the
  tagged tree to identify files and stops if a tracked blob cannot be read.

## Local host test

Run `20261231T050850Z-6d35fe` matched the signed candidate and passed
`report --require-publishable`. The gem and host readiness gates were ready.
Suite counts overlap. The standalone suite used Ruby 3.4.7 and the host
used Ruby 4.0.10.

| Check | Result |
| --- | --- |
| Standalone | 2,030 examples, zero failures, 443 host requirements and 17 database requirements pending |
| Strict installed host | 2,028 passes, zero failures, two skips for SQLite and the non-host migration path |
| Compatibility and API documentation | 140 passes and 61 routes in sync |
| Frontend | Immutable install, strict translation extraction, production build and 26 browser tests passed |
| Search | Elasticsearch 7.17.4 rebuild and queued indexing passed. Ten concurrent pairs yielded ten unique indexed IDs |

## Feature confirmation and developer verification

All 19 local API checks and 77 signup and password examples passed. The
registering application received access after OTP confirmation. Different
applications, web signup and individual moderation rules retained approval
checks. The local federation harness passed 11 checks in each direction,
two public boosts and relay delivery, visibility and unsubscribe controls.
Provider, mail and mobile routing checks used synthetic data. The local
services were stopped after verification.

## Outstanding gates

- [x] Complete STOP 1 and STOP 2, review the port and refresh only the approved baselines.
- [x] Verify the signed 82becd8 rehearsal, including the paired comparisons.
- [ ] Recheck the three advisory texts when accessible and reconcile prior-cycle acceptance and host pins.
- [ ] Verify the signed follow-up SHA, dated changelog, release notes and release-flow checks against the intended base.
- [ ] Obtain STOP 3 authorization before any push or PR. Require maintainer review and green CI at STOP 4.
- [ ] Verify CI and Security on the merged release-line commit, the signed tag, release workflow and reviewed host pins.
- [ ] Verify live providers, mail, dashboard integration and physical devices. Record staging acceptance and production approval separately.
