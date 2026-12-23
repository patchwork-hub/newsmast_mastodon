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
| [`script/upgrade/local_host_check.sh`](../../../script/upgrade/local_host_check.sh) | Runs the local gates in one command and writes `summary.md`. Works the same with or without AI. |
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

Then check the machine without any AI involved. This runs everything up to
the host specs and takes a few minutes the first time:

```bash
script/upgrade/local_host_check.sh --from 4.7.7 --to 4.7.10
```

If that passes, any later failure is about the upgrade, not your machine.
See [Troubleshooting](#7-troubleshooting) if it doesn't.

## 2. Choose your tool

The assistant needs to read and edit the repository and run commands in a
terminal. Web access helps with release notes; a browser tool helps with the
UI checks. Use only assistants your organization has approved, and never give
one production credentials or data.

| Tool | Can it run the whole procedure? | How to start |
| --- | --- | --- |
| Claude Code (CLI, desktop, IDE) | Yes | `/upgrade-mastodon 4.7.7 4.7.10` |
| GitHub Copilot, agent mode (VS Code, JetBrains) | Yes | `/upgrade-mastodon` in Copilot Chat, then enter the versions |
| OpenAI Codex CLI | Yes | Ask it to plan or verify the upgrade; it loads the `mastodon-upgrade` skill. Or paste the [kickoff prompt](#kickoff-prompt-for-any-agent) |
| Cursor, Windsurf, Gemini CLI, Aider or another agent with a terminal | Yes | Paste the [kickoff prompt](#kickoff-prompt-for-any-agent) |
| A chat-only assistant (ChatGPT, Gemini or Claude on the web) | No: it can't see the repo or run commands | Use it for Stage 1 analysis only: you run the commands and paste the outputs |

Model choice: a mid-tier coding model handles the normal case. Use a
stronger one for Stage 1 and 2 when a security entry or a Needs fix row
touches a gem override, authentication or federation.

### Kickoff prompt for any agent

```text
Upgrade newsmast_mastodon from Mastodon 4.7.7 to 4.7.10.

Read docs/internal/mastodon-upgrade/ai-upgrade-procedure.md and follow it
stage by stage. It is the whole task: don't search the repo beyond the files
and logs a stage names. Run its commands in the terminal and wait for each to
finish; script/upgrade/local_host_check.sh takes several minutes. If a
command fails because of the environment, stop and give me the exact command
to run myself. At each STOP, end your reply with the procedure's question and
wait for my answer. Never paste dev-credentials.env.
```

### Chat-only assistants

Run the commands yourself and paste their output; never paste
`dev-credentials.env`, `.env` files or production data.

1. Run `script/upgrade/local_host_check.sh --from 4.7.7 --to 4.7.10`.
2. Paste the procedure's Stage 1 section, `~/.cache/newsmast-upgrade/4.7.10/intake.md`,
   `summary.md`, the release notes, and the diff of each hooked file
   (`git -C ~/.cache/newsmast-upgrade/4.7.10/pristine diff v4.7.7 v4.7.10 -- <file>`)
   together with the gem module that hooks it.
3. Ask for the impact table. Make the code changes and run the rest yourself,
   as for an upgrade by hand.

### Sandboxed agents

Some agents run commands in a sandbox that can't start PostgreSQL (shared
memory is blocked), write to `~/.rbenv`, or sign commits. Run the script in
your own terminal and tell the assistant the workdir
(`~/.cache/newsmast-upgrade/<TO>`); it can read `summary.md` and the logs
from there.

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
- **Stage 4** needs the local server. Start it in your own terminal and leave
  it running:

  ```bash
  ~/.cache/newsmast-upgrade/4.7.10/start-dev.sh
  ```

  The admin login for `http://localhost:3000` is in
  `~/.cache/newsmast-upgrade/4.7.10/dev-credentials.env`. If your assistant has
  no browser tool, it gives you the checklist and you click through it.
- **STOP 3.** Do the checks in section 4 before you say yes.

## 4. Check the assistant's work

Don't approve the pull request from the assistant's summary alone. Before
STOP 3:

1. **Re-run the gates yourself** on the branch the assistant made:

   ```bash
   script/upgrade/local_host_check.sh --from 4.7.7 --to 4.7.10 --fresh
   ```

   The verdict and counts must match the report. `--fresh` rebuilds the host
   and databases, so nothing from the assistant's runs carries over.
2. **Read the report's evidence**, not its verdicts: every Needs fix and
   Unknown row, every pending host-mode example and its reason, every
   "not testable locally" item.
3. **Read the diff** (`git diff mastodon-<FROM>...HEAD`). Every change needs a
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
command says what it needs and what to run next:

```bash
bin/check-upstream-releases                                  # target and intermediate releases (read-only)
bin/upgrade plan --from 4.7.7 --to 4.7.10 [--host PATH]       # prerequisites and blockers; starts a run
bin/check-upgrade-impact /path/to/mastodon --from 4.7.7 --to 4.7.10 \
  --decisions docs/internal/mastodon-upgrade/reports/impact-4.7.10.yml  # impact and security coverage matrix
bin/upgrade prepare --to 4.7.10 --dry-run                     # what prepare would do
bin/upgrade prepare --to 4.7.10
bin/upgrade analyze --to 4.7.10
bin/upgrade verify --to 4.7.10
bin/upgrade status --to 4.7.10                                # stale or failed checks, and the next command
bin/upgrade report --to 4.7.10                                # report.json and report.md for the run
```

None of these push, tag, open pull requests, file issues or deploy. Exit
status 3 means blocked, for example a missing PostgreSQL. Fix the
prerequisite and rerun; the run resumes. A local report, edited or not,
never stands in for CI: required checks pass only in CI and the release
gate.

## 6. Clean up

```bash
script/upgrade/local_host_check.sh --to 4.7.10 --stop-services
```

The workdir `~/.cache/newsmast-upgrade/<TO>` is kept so the next run is
faster. Delete it when the version is released.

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
