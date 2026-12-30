# Upgrading with an AI assistant: developer guide

> **Audience: internal maintainers.** How to run a Mastodon upgrade of
> `newsmast_mastodon` with the AI coding assistant you use (Claude Code,
> GitHub Copilot, Cursor, Codex, Gemini CLI or another), and how to check
> its work. The [RUNBOOK](./RUNBOOK.md) stays the source of truth; you stay
> responsible for review, release and deployment.
>
> This covers steps 2 to 4 of the [upgrade and release guide](./GUIDE.md), which has
> the whole flow.

## How the pieces fit

| Piece | What it is |
| --- | --- |
| [`script/upgrade/local_host_check.sh`](../../../script/upgrade/local_host_check.sh) | Underlying runner and manual diagnostic option. Its default cache is separate from CLI runs. |
| [`ai-upgrade-procedure.md`](./ai-upgrade-procedure.md) | The procedure every assistant follows: stages, evidence, and four stops. Tool-neutral. |
| [`reports/report-template.md`](./reports/report-template.md) | The report the assistant fills in, `reports/report-<TO>.md`. |
| `.claude/skills/upgrade-mastodon/` and `.github/prompts/upgrade-mastodon.prompt.md` | Thin entry points for Claude Code and Copilot that load the procedure. |
| [`.agents/skills/mastodon-upgrade/`](../../../.agents/skills/mastodon-upgrade/SKILL.md) | Optional skill for Codex and other agents that read `.agents/skills`: read-only planning, local implementation and verification with the CLI below. |
| `bin/check-upstream-releases`, `bin/upgrade`, `bin/check-upgrade-impact` | The CLI: what upstream released, a resumable local run with its evidence report, and the impact and security coverage matrix. Works the same with or without AI. |

The assistant does the reading, diffing, fixing and test runs. You decide at
four stops:

| Stop | After | You decide |
| --- | --- | --- |
| STOP 1 | Intake | The versions are right, the security entries are complete, any blocker from the previous cycle is handled. |
| STOP 2 | Impact analysis | The plan for every Needs fix and Unknown row. |
| STOP 3 | Local host test and feature checks | Whether to push and open the pull request. |
| STOP 4 | Pull request | Review, CI, then the release by a maintainer. The assistant never tags or deploys. |

## 1. Prepare your machine (once per Mastodon version)

The script needs the target host's own runtimes. For 4.7.10 that is Ruby
4.0.10 and Node 24; check `.ruby-version` and `.nvmrc` at the tag.

```bash
brew install postgresql@17 redis icu4c rbenv ruby-build nvm
```

```bash
brew upgrade ruby-build && rbenv install 4.0.10
```

```bash
nvm install 24
```

`rbenv install` says "definition not found" when ruby-build is older than the
Ruby release: upgrade ruby-build first. Commits in this repository must be
signed, and pull requests are opened with `gh`, so check `git config
commit.gpgsign` and `gh auth status` too.

Start with `bin/upgrade plan --from 4.7.7 --to 4.7.10` using your own versions.
For a tenant append `--host PATH`. Record the run ID and resolve blockers.
During the [three-release trial](reports/trial/README.md) developers run the
commands and review the assistant's analysis. Keep rehearsals separate.

## 2. Choose your tool

The assistant needs to read and edit the repository and run commands in a
terminal. Web access helps with release notes; a browser tool helps with the
UI checks. Use only assistants your organization has approved, and never give
one production credentials or data.

| Tool | Can it run the whole procedure? | How to start |
| --- | --- | --- |
| Claude Code (CLI, desktop, IDE) | Yes | `/upgrade-mastodon 4.7.7 4.7.10` |
| GitHub Copilot, agent mode (VS Code, JetBrains) | Yes | `/upgrade-mastodon` in Copilot Chat, then enter the versions |
| OpenAI Codex Desktop or CLI | Yes | Ask it to plan or verify the upgrade; it loads the `mastodon-upgrade` skill. Or paste the [kickoff prompt](#kickoff-prompt-for-any-agent) |
| Cursor, Windsurf, Gemini CLI, Aider or another agent with a terminal | Yes | Paste the [kickoff prompt](#kickoff-prompt-for-any-agent) |
| A chat-only assistant (ChatGPT, Gemini or Claude on the web) | No: it can't see the repo or run commands | Use it for Stage 1 analysis only: you run the commands and paste the outputs |

Model choice: a mid-tier coding model handles the normal case. Use a
stronger one for Stage 1 and 2 when a security entry or a Needs fix row
touches a gem override, authentication or federation.

### Kickoff prompt for any agent

```text
Plan only. Follow docs/internal/mastodon-upgrade/ai-upgrade-procedure.md.
Check <issue>, <tenant>, <host path>, actual FROM and target <TO>. Verify the
lock and all intervening releases. Keep tracked files and services unchanged.
Report blockers and evidence. Stop at STOP 1 and wait for intake approval.
```

**After intake approval** ask for the impact table with upstream files,
affected gem methods, regression tests and unresolved rows. Stop at STOP 2.
Authorize implementation separately. For an independent review give the
reviewer the release line, candidate SHA, upstream SHA, run ID and evidence
paths. Ask for missing coverage and unexplained changes without edits.

### Chat-only assistants

Run the CLI yourself. Share only redacted intake, relevant diffs, test
counts and report excerpts. Never paste environment files or customer data.
Treat proposed changes as unverified until tested.

### Sandboxed agents

If the environment cannot run a step, record the blocker. A developer can
run the same command and ID in the authorized environment and provide redacted
evidence from `tmp/upgrade/<TO>/<ID>/work/logs`.

## 3. Run it

Start the assistant with the versions. While it works:

- **STOP 1.** Compare its security list with the release notes yourself. A
  missing advisory here means an unchecked fix later.
- **STOP 2.** Read each Needs fix and Unknown row and its evidence. Push back
  on any verdict without a file or diff behind it. "Compatible" for a method
  the gem replaces needs the method-drift result or the two versions read
  side by side.
- **Stage 3** takes the longest. If it stops on an environment error, run the
  command it gives you in your terminal and paste the result.
- **Stage 4** follows [local exploration](ai-exploration.md) in the candidate
  workdir. Run the server in its own terminal. Use synthetic accounts and
  record manual results when a browser tool is unavailable.
- **STOP 3.** Do the checks in section 4 before you say yes.

## 4. Check the assistant's work

Don't approve the pull request from the assistant's summary alone. Before
STOP 3:

1. **Verify the clean candidate** using [GUIDE step 4](GUIDE.md#4-prove-that-it-works).
   Start a new plan for an independent rerun. Compare the SHA, counts, strict
   candidate check and pending reasons against the original evidence.
2. **Read the report's evidence**, not its verdicts: every Needs fix and
   Unknown row, every pending host-mode example and its reason, every
   "not testable locally" item.
3. **Read the diff** (`git diff origin/mastodon-<TO>...HEAD`). Every change needs a
   reason in the report. Look hardest at changed baselines
   (`config/method_baselines.yml`, `config/override_baselines.yml`): a
   re-recorded baseline without a ported fix hides drift.
4. **Spot-check two or three features** on the local host yourself,
   including one security entry.
5. Tick "Developer verification" in the report.

Red flags: "passed" without example counts; pending examples counted as
passes; a stop that was skipped; output the assistant says it saw but that
isn't in the logs; a database other than `newsmast_upgrade_*`; credentials in
chat, the report or a commit; anything pushed, tagged or deployed before you
said so.

## 5. Without an assistant

Everything above works by hand: follow the [RUNBOOK](./RUNBOOK.md) and fill
in the same report template. The CLI covers the mechanical parts. Each
command says what it needs and what to run next. Use the ID from the
clean candidate plan and the full expected commit SHA. Omit the bracketed
argument for a gem rehearsal. Use plain report for intermediate diagnostics.

```bash
bin/check-upstream-releases                                  # target and intermediate releases (read-only)
bin/upgrade plan --from 4.7.7 --to 4.7.10 [--host PATH]       # prerequisites and blockers; starts a run
bin/check-upgrade-impact /path/to/mastodon --from 4.7.7 --to 4.7.10 \
  --decisions docs/internal/mastodon-upgrade/reports/impact-4.7.10.yml  # impact and security coverage matrix
bin/upgrade prepare --to 4.7.10 --run ID --dry-run                     # what prepare would do
bin/upgrade prepare --to 4.7.10 --run ID
bin/upgrade analyze --to 4.7.10 --run ID
bin/upgrade verify --to 4.7.10 --run ID
bin/upgrade status --to 4.7.10 --run ID                                # stale or failed checks, and the next command
bin/upgrade report --to 4.7.10 --run ID --require-publishable SHA                                # report.json and report.md for the run
```

None of these push, tag, open pull requests, file issues or deploy. Exit
status 3 means blocked, for example a missing PostgreSQL. Fix the
prerequisite and rerun; the run resumes. A local report, edited or not,
never stands in for CI: required checks pass only in CI and the release
gate.

## 6. Clean up

```bash
script/upgrade/local_host_check.sh --to 4.7.10 --workdir tmp/upgrade/4.7.10/ID/work --stop-services
```

Verify stops its own services. After browser work stop the local server and
clean up only that run's services. The manual runner's default cache is separate.

## 7. Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| `rbenv install`: definition not found | ruby-build is older than the Ruby release | `brew upgrade ruby-build` |
| `host-bundle` fails on `charlock_holmes` | ICU not found | `brew install icu4c`; the script finds Homebrew's ICU itself |
| `services`: `could not create shared memory segment` | The agent's sandbox blocks PostgreSQL | Run the script in your own terminal |
| `dev-js`: "The lockfile would have been modified" | Another Yarn version from a `yarnPath` in a `~/.yarnrc.yml` | The script sets `YARN_IGNORE_PATH=1`; for a manual run, set it yourself |
| `dev-js`: "needs Node 24" | nvm is missing or doesn't have that Node | `nvm install 24` |
| `gem-specs` or `bundle exec rspec`: SQLite "disk I/O error" | Two spec runs at once share the SQLite test database | Run one at a time |
| `error: DATABASE_URL is set` | Your shell exports a database URL | `unset DATABASE_URL` (the script refuses to run with one, to protect other databases) |
| A step is stuck | It was waiting for input | Steps get no input; re-run that step with `--only <step>` and read `logs/<step>.log` |
