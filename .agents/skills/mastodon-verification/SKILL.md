---
name: mastodon-verification
description: Verify a newsmast_mastodon change with focused Ruby tests, standalone checks, strict host results and local API or browser checks.
---

# Verify a candidate

Follow [AGENTS.md](../../../AGENTS.md). Record the candidate SHA, worktree,
Ruby and Bundler versions and the host pin. Use isolated test services.

1. Run `bundle exec rspec PATH:LINE` for the regression and broader affected
   specs. Run `script/check.sh` for lint, API consistency and standalone tests.
   Never overlap suites that share the SQLite file.
2. For upgrades follow [the procedure](../../../docs/internal/mastodon-upgrade/ai-upgrade-procedure.md)
   stages 3 and 4, including strict host tests and local feature checks. For
   ordinary host-dependent changes verify with the matching host or identify
   the specific CI job still needed. Pending-only results are unverified.
3. Report commands, SHA, counts, pending reasons, failures and redacted evidence
   paths by suite. Keep manual observations separate. Turn new browser findings
   into repeatable regression tests before claiming a fix.
