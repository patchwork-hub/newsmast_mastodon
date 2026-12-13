# Mastodon FROM to TO upgrade report

<!--
Copy to report-TO.md and replace FROM and TO. Used by the AI upgrade procedure
(../ai-upgrade-procedure.md); fill it in by hand the same way without one.
-->

**Status: in progress. Nothing has been released or deployed.**
<!-- Final states: "ready for review", "blocked: <reason>", "released as vTO.0". -->

Prepared with: <AI tool and model, or "by hand">, operated by <developer>.

## Intake

```text
FROM_VERSION:    FROM
TO_VERSION:      TO
TARGET_TAG:      vTO
TARGET_COMMIT:   <sha from summary.md>
GEM_BASE_BRANCH: mastodon-FROM
GEM_DEV_BRANCH:  mastodon-TO
GEM_VERSION:     TO.0 (unreleased)
```

### Previous cycle

- `vFROM.N` tag on the gem origin: <found / not found>
- Outstanding gates in report-FROM.md: <none / list: each is a blocker>

### Upstream changes

- Release notes read: <links, one per version in the range>
- Changed files: <n>; migrations: <n>; Ruby <a → b>; Node <a → b>
- Dependency changes: <Gemfile.lock / yarn.lock highlights>

| Security entry (GHSA) | Upstream fix | Gem code on that path | How it was checked | Result |
| --- | --- | --- | --- | --- |
| | | | | |

## Impact analysis (RUNBOOK Phase B.5)

| Upstream file | Gem hook | Changed methods overlap gem? | Verdict | Evidence |
| --- | --- | --- | --- | --- |
| | | | Compatible / Needs fix / Unknown | |

`bin/check-method-drift`: <result>. `bin/check-override-drift`: <result>.

## Gem changes

- <change>, spec: <file:line>

## Local host test (`script/upgrade/local_host_check.sh`)

Command: `script/upgrade/local_host_check.sh --from FROM --to TO --prepare-dev`

<paste the step table from summary.md>

### Pending host-mode examples

| Example | Reason | Justified / task |
| --- | --- | --- |

### Failures and their class

| Step / example | Class (environment, upstream, gem, drift) | Resolution |
| --- | --- | --- |

### Upstream security specs with the gem loaded

`<command>`: <examples, failures, pending>

## Feature confirmation

API (`rake api:full_check` against localhost): <requests, failures>

| Smoke item (RUNBOOK Phase E.8) | Result | Evidence |
| --- | --- | --- |
| Web login | | |
| Login with 2FA | | |
| LDAP / PAM / SSO | | |
| OAuth password grant | | |
| `POST /api/v1/accounts` (with and without `SSO_ACCOUNT_SIGN_UP`) | | |
| Password change / reset | | |
| Post create / edit / draft create and publish | | |
| Same `Idempotency-Key` submitted twice | | |
| Local-only post | | |
| Home, public, tag, list, account timelines | | |
| Banned-keyword filtering and search (`without_banned`) | | |
| Admin dashboard; disabled moderator denied | | |
| Deep links (`apple-app-site-association`, `assetlinks.json`) | | |
| <one row per security entry> | | |

## Developer verification

Checked by <developer>, not by the assistant (see the AI upgrade guide):

- [ ] Re-ran `script/upgrade/local_host_check.sh --from FROM --to TO` myself; the summary matches the table above.
- [ ] Read every Needs fix / Unknown row and its evidence.
- [ ] Read the diff of the gem branch.
- [ ] Spot-checked the feature table on the local host.

## Outstanding gates

- [ ] Human review of the impact table (STOP 2)
- [ ] PR reviewed, CI green including `host-integration` (STOP 4)
- [ ] `vTO.0` signed tag pushed and `Verify release tag` passed
- [ ] Host pinned to `tag: "vTO.0"`, staging smoke test, go/no-go recorded
- [ ] Production deployed
