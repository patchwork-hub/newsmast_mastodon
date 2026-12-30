---
name: upgrade-mastodon
description: Upgrade newsmast_mastodon to a new Mastodon version and prove it works, following docs/internal/mastodon-upgrade/RUNBOOK.md with four human approval points. Use when asked to upgrade, bump or test the gem for a Mastodon release (e.g. "upgrade to 4.7.8", "/upgrade-mastodon 4.7.7 4.7.8").
argument-hint: "<FROM_VERSION> <TO_VERSION>"
---

# Upgrade newsmast_mastodon to a new Mastodon version

Arguments: `FROM_VERSION TO_VERSION` (for example `4.7.7 4.7.8`).

Read
[`docs/internal/mastodon-upgrade/ai-upgrade-procedure.md`](../../../docs/internal/mastodon-upgrade/ai-upgrade-procedure.md)
and follow it stage by stage. It is shared with the other AI tools the team
uses, so change the procedure there, not here.

Notes for Claude Code:

- Follow the shared `bin/upgrade` run ID and approval rules. Plan mode never edits tracked files.
- Keep the user's task list current: one item per stage.
- Commands that need the user's own environment (`gpg` signing, `gh`, a
  PostgreSQL the sandbox can't start, `script/explore/start.sh`) run in the user's
  Terminal panel, not in the sandbox. Show the exact command first.
- For Stage 4, use the built-in browser for the UI smoke checks.
- At each STOP, end the turn with the one question the procedure names.
