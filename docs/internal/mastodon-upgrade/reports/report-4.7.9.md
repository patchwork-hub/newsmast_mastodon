# Mastodon 4.7.7 to 4.7.9 upgrade report

**Status: ready for review. Nothing has been released or deployed.**

Prepared with: Claude Code, operated by Aung Kyaw Phyo.

## Intake

```text
FROM_VERSION:    4.7.7
TO_VERSION:      4.7.9
TARGET_TAG:      v4.7.9
TARGET_COMMIT:   a6c2c1a54cfc9cab19f38ae54e8a98142d1d3665
GEM_BASE_BRANCH: mastodon-4.7.7
GEM_DEV_BRANCH:  mastodon-4.7.9
GEM_VERSION:     4.7.9.0 (unreleased)
```

### Previous cycle

- The previous release is `v4.7.7.0`.
- Everything merged into `mastodon-4.7.7` since then is first released with 4.7.9.0.

### Upstream changes

- Release notes read: [4.7.8](https://github.com/mastodon/mastodon/releases/tag/v4.7.8)
  and [4.7.9](https://github.com/mastodon/mastodon/releases/tag/v4.7.9)
- Changed files: 33; migrations: none; Ruby and Node: unchanged
- Dependency changes, `Gemfile.lock` only: `addressable`, `cbor`, `cose`, `crass`,
  `debug`, `excon`, `rack`, `rack-protection`, `sanitize`, `webauthn`,
  `websocket-driver`, `websocket-extensions`

| Security entry | Gem code on that path | How it was checked | Result |
| --- | --- | --- | --- |
| [GHSA-38fc-4fgh-83hr](https://github.com/mastodon/mastodon/security/advisories/GHSA-38fc-4fgh-83hr): open redirect (4.7.8) | None | `spec/integration/upstream_security_spec.rb` on both versions | Fails on 4.7.7, passes on 4.7.9 |
| [#42329](https://github.com/mastodon/mastodon/pull/42329), [#42332](https://github.com/mastodon/mastodon/pull/42332): long hashtags stop search indexing (4.7.9, no advisory) | Both status search indexes and `Tag.find_or_create_by_names` | `spec/models/concerns/tag_concern_spec.rb` on both versions, `spec/integration/search_index_spec.rb` on 4.7.9 | Ported. Fails on 4.7.7, passes on 4.7.9 |
| Updated dependencies (both) | The gem pins none of them | The gem's specs with Mastodon's bundle | Pass |

The fixes need the 4.7.9 host. Updating the gem alone does not apply them.

## Impact analysis (RUNBOOK Phase B.5)

[impact-4.7.9.yml](./impact-4.7.9.yml) has the reviewed decisions and their tests.

| Upstream file | Gem hook | Verdict |
| --- | --- | --- |
| `app/chewy/statuses_index.rb`, `app/chewy/public_statuses_index.rb` | Installed copies | Needed a fix, ported |
| `app/models/tag.rb` | `TagConcern` replaces `find_or_create_by_names` | Needed a fix, ported |
| `app/chewy/tags_index.rb` | None | Compatible |
| `app/lib/activitypub/activity/create.rb` | The relay hook wraps `create_status`, which did not change | Compatible |
| Other federation and posting files | None on the changed methods | Compatible |
| `config/initializers/3_omniauth.rb`, `json_ld_vcdi2.rb` | None | Compatible |

`bin/check-method-drift` reported only `Tag.find_or_create_by_names`, and
`bin/check-override-drift` only the two indexes. Those three baselines were
recorded again after the port. Aung Kyaw Phyo approved the three changes on
2026-12-16.

## Local host test (`bin/upgrade`)

On macOS with Ruby 4.0.10, synthetic data, and a PostgreSQL, Redis and
Elasticsearch 7.17.4 that the run started itself. All steps passed in about 14
minutes, with verdict `passed`.

| Check | Result |
| --- | --- |
| Gem specs, standalone | 1107 examples, 0 failures, 159 pending |
| Install, host diff, migrations, boot | Passed |
| Gem specs in the 4.7.9 host | 1107 examples, 0 failures, 2 pending (accepted in `config/upgrade_policy.yml`) |
| Tests that must fail on 4.7.7 | 4 of 4 failed for the expected reason |
| Focused gem specs on 4.7.9 | 78 examples, 0 failures |
| Mastodon's own focused specs on 4.7.9 | 501 examples, 9 failures |

The 9 failures need the built frontend, which the local host didn't have
(`public/packs/.vite/manifest.json` is missing). CI's `regressions` job builds
it, and must pass. One index test was tightened after the full run; the focused
run used the final version.

Not covered locally: the upgrade of a database with data in it, the production
frontend, the search deployment and the staging rehearsal. CI covers them.

## Before deploying

- Mastodon's release notes don't ask for rebuilding the search indexes. Posts
  with an overlong hashtag that are missing from the search index probably stay
  missing until they are indexed again.

## Outstanding gates

- [x] Human review of the impact table (STOP 2)
- [ ] PR reviewed, CI green including `host-integration` (STOP 4)
- [ ] `v4.7.9.0` signed tag pushed and `Verify release tag` passed
- [ ] Host pinned to `tag: "v4.7.9.0"`, staging smoke test, go/no-go recorded
- [ ] Production deployed
