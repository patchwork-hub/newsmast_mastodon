---
mode: agent
model: Claude Sonnet 5
description: Upgrade the gem to a new Mastodon version and prove it works, with four approval stops.
---
Upgrade newsmast_mastodon from Mastodon ${input:from:Current Mastodon version, e.g. 4.7.7}
to ${input:to:Target Mastodon version, e.g. 4.7.8}.

Read docs/internal/mastodon-upgrade/ai-upgrade-procedure.md and follow it
stage by stage. It is the whole task: do not search the repo beyond the files
and logs a stage names.

Rules on top of the procedure:
- Run the procedure's commands in the terminal and wait for each to finish.
  `script/upgrade/local_host_check.sh` takes several minutes; do not start a
  second command meanwhile.
- If a command fails because of the environment (missing Ruby or Node, no
  PostgreSQL, a blocked network), stop and report it with the exact command.
  Do not work around it.
- At each STOP, end your reply with the one question the procedure names and
  wait for my answer.
- Summarise long command output. Never paste dev-credentials.env.
