# Upgrade reports

One file per upgrade cycle, named `report-<TO_VERSION>.md`, created from
[`report-template.md`](./report-template.md) (its intake block matches the
**Release intake** block in [`../RUNBOOK.md`](../RUNBOOK.md)) and filled in
as you work, with or without an AI assistant.

These are the historical record of each Mastodon → `newsmast_mastodon` upgrade:
what was merged, which migrations ran, test results, and the go/no-go decision.
Historical commands reflect the policy at the time and are not current
instructions; use the current runbook for a new cycle.

| Cycle              | Report                                       |
| ------------------ | -------------------------------------------- |
| v4.5.11 → v4.6.3   | [report-4.6.3.md](./report-4.6.3.md) |
| v4.6.3 → v4.6.5    | [report-4.6.5.md](./report-4.6.5.md) |
| v4.6.5 → v4.6.10   | [report-4.6.10.md](./report-4.6.10.md) |
| v4.6.10 → v4.7.6   | [report-4.7.6.md](./report-4.7.6.md) |
| v4.7.6 → v4.7.7    | [report-4.7.7.md](./report-4.7.7.md) |
| v4.7.7 → v4.7.10   | [report-4.7.10.md](./report-4.7.10.md) (local rehearsal) |

`exploration-<version>.yml` holds what [exploring the app in a browser](../ai-exploration.md)
found before that release. The one for 4.7.9 is from a trial upgrade that was not released.

[replay-4.7.7.md](./replay-4.7.7.md) is a later rehearsal of v4.7.6 → v4.7.7 with
`bin/upgrade`, not an upgrade.

[trial/](./trial/README.md) has one record per release of how `bin/upgrade` did, and the
scorecard that the team reviews after three of them.
