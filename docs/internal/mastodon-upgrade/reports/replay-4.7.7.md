# Replay of the Mastodon 4.7.6 to 4.7.7 upgrade

A rehearsal of the finished automation (plan item E3, step 1) on 2026-12-16,
compared with the [report of the real upgrade](report-4.7.7.md), which stays as
it was. Nothing was released or deployed.

**Result: `bin/upgrade` takes the upgrade from plan to a passing report in about
8 minutes, after four fixes to the tooling. It found no new problem in the gem.**

## Inputs

| Input | Value |
| --- | --- |
| Upstream | `v4.7.6` to `v4.7.7`, target commit `9ba2d5bba7c5bc09846951e4d0423a74fb7eecb2` |
| Gem | `a4becf3` (`mastodon-4.7.7`) with the four fixes below, from a clean commit |
| Previous gem release | `v4.7.6.0` |
| Host | a fresh upstream `v4.7.7` checkout with this gem installed |
| Data | synthetic only, in a PostgreSQL, Redis and Elasticsearch 7.17.4 that the run started itself |
| Machine | macOS on Apple silicon, Ruby 4.0.10 for the host |

Not reproduced: the gem as it was at the start of the real upgrade. It had no
`bin/upgrade`, and its report names no gem commit. So this shows that the tools
handle the range, not that they would have found each problem of that time. The
report names no database contents either.

## Comparison

| | Real upgrade | Replay |
| --- | --- | --- |
| Target commit | `9ba2d5bba7c5` | the same |
| Upstream files changed | 18 | 18 |
| New upstream migrations | none | none |
| Ruby and Node changes | none | none |
| Installed files that changed upstream | none, 9 of 9 hashes match | none, drift check passed |
| Gem specs, standalone | 543 examples, 0 failures, 138 pending | 1039 examples, 0 failures, 153 pending |
| Gem specs in the host | 542 examples, **11 failures**, 2 pending | 1039 examples, 0 failures, 2 pending |
| LD-signature fix (GHSA-5j82-r5fw-73xp) | passes on 4.7.7, fails on 4.7.6 | passes on 4.7.7; 4.7.6 is checked by CI |
| Verdict | development, gates open | passed; staging and production need decisions |

The 11 failures were fixed during the real upgrade. The two pending examples
are the ones `config/upgrade_policy.yml` lists: one runs only outside a host,
the other needs SQLite.

No disagreement was found. Two open gates of the real upgrade have automated
checks since: the translation warnings (`frontend`) and the search deployment
(`search`).

### What the local run doesn't cover

It resolves 2 of the 9 rows of the impact table: the security advisory and the
boot configuration. The other 7 need Mastodon's own specs. CI runs those, and
also the upgrade of a database with data in it, the production frontend, both
search engines and the staging rehearsal. All 29 checks passed on
[#67](https://github.com/patchwork-hub/newsmast_mastodon/pull/67), the last
change before this replay.

## What went wrong

The first four attempts didn't pass. CI couldn't show these problems: it uses
neither rbenv nor `bin/upgrade`.

| Problem | Effect | Fix |
| --- | --- | --- |
| rbenv puts the Ruby that starts `bin/upgrade` first on `PATH` | Host steps ran with Ruby 3.4.7 instead of 4.0.10 and stopped | That directory is removed for host steps |
| The search node kept the pipe open through which its start was read | The `search` step never returned | Its output goes to a file |
| The gem's specs relied on search being off | 94 failures in a host started with search on | The suite sets an indexing strategy, as Mastodon's does |
| Homebrew's Elasticsearch had no Java, and the Ruby problem showed late | Found only after the gem's specs, minutes into `verify` | `plan` and `analyze` report both |

`ES_JAVA_HOME` had to be set by hand on this machine.

## Time

| Phase | Seconds |
| --- | ---: |
| `plan` | 2 |
| `prepare` | 45 |
| `analyze` | 10 |
| `verify` | 408 |
| `report` and `status` | 4 |
| **Total** | **469** |

The two spec runs take 375 of the 408 seconds. All of the checks on #67 together
took 45 minutes of CI time. The real upgrade's time wasn't recorded, so there is
nothing to compare with. Measure hands-on time on the next real upgrade.

## Next

Step 2 of E3 needs the next Mastodon release: run this beside the current runbook
and compare.
