# bin/upgrade trial

We try `bin/upgrade` by hand on three real upgrade releases, or four if needed, and
then decide how to go on. Each release has one record here, `<TO_VERSION>.yml`,
whatever the number of runs. The [scorecard](./scorecard.md) sums them up. A replay or
an upgrade that wasn't released doesn't count, so don't add one.

## For each release (operator)

1. Follow the [guide](../../GUIDE.md). Use `bin/upgrade` with `--from` and `--to`, and
   end each run with `bin/upgrade report`. Each run logs its commands, exit codes and
   times. Note the time that you spend on it yourself.
2. Once per trial at least, stop a command halfway, run it again, and see that it goes
   on where it was. Also change an input, such as the gem's code, and see that
   `bin/upgrade status` calls the older results stale.
3. Start the record, or add another run to it:

   ```bash
   ruby script/upgrade/trial_scorecard.rb add --run-dir tmp/upgrade/<TO_VERSION>/<RUN_ID>
   ```

4. Fill in the rest after the release and staging. See what is still missing:

   ```bash
   ruby script/upgrade/trial_scorecard.rb check --to <TO_VERSION>
   ```

5. Write the scorecard, and open a pull request with both files. Do it after the
   release, so that the tested commit stays as it was:

   ```bash
   ruby script/upgrade/trial_scorecard.rb scorecard
   ```

This repository is public. Write no passwords, tokens, email addresses, personal data
or addresses of servers. Links go to GitHub only. The script refuses what it recognizes,
but it can't recognize everything.

## Fields

An empty value is an open question. `[]` says that there was nothing.

| Field | What to write |
| --- | --- |
| `deployed` | What the host ran before. Look it up on the host ([release runbook, section 7](../../release.md#7-hand-the-release-to-the-host)); don't guess it from the newest release. |
| `target_commit` | The commit of Mastodon's tag. `add` fills it in when the run fetched it. |
| `runs` | Written by `add`. `minutes` is how long the commands ran, `repeated` which phases ran more than once. |
| `hands_on_minutes` | The time that you spent yourself, without waiting. |
| `as_documented` | Could you do it with the documented commands alone? `yes` or `no`. |
| `reproducible` | Did the same commit and inputs give the same results again? `yes` or `no`. |
| `interventions` | Each time you had to step in or work around something, and why. |
| `resume_check`, `stale_check` | Step 2: `passed`, `failed` or `not_performed`, and what you did. |
| `untested` | What neither the CLI nor anyone else tested. |
| `evidence` | CI of the pull request, CI and Security of the merged commit, and the host's checks: `passed`, `failed` or `not_run`, with a link. |
| `staging` | `kind` is `real`, `rehearsal` or `none`. A rehearsal in CI never counts as staging. `outstanding` lists the checks by hand that are still open. |
| `findings` | See below. |

## Findings

```yaml
findings:
  - kind: false_pass
    summary: What went wrong, in one sentence
    same_inputs: true
    root_cause: Why
    issue: https://github.com/patchwork-hub/newsmast_mastodon/issues/<number>
    owner: "@github-login"
    resolution: What fixed it, or empty while it is open
    reached_staging: false
    material_fix: false
```

| Kind | When |
| --- | --- |
| `cli_defect` | `bin/upgrade` itself did something wrong. |
| `false_pass` | It passed what the same check on the same inputs failed elsewhere. Every one must be investigated. |
| `false_blocker` | It blocked what the same check on the same inputs passed elsewhere. |
| `scope_difference` | The other check looked at something else, such as another commit, configuration or a test that runs only in CI. |

`material_fix: true` means that the fix changed how the CLI judges an upgrade, so that
another release should prove it.

When the last run and the evidence disagree, the record stays incomplete until a finding
explains why.

## The review

After three complete records the scorecard says that the review is due, answers what it
can from the records, and gives reasons for a fourth release, such as a false pass, no
result from the real staging, or upgrades that were too similar. The team decides, and
records it in `decision.yml` here:

```yaml
decision: What the team decided
by: "@github-login"
on: "2027-03-01"
note: Why
```

Until then, developers keep running `bin/upgrade` by hand.
