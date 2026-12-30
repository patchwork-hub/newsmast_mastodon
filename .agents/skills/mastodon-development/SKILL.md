---
name: mastodon-development
description: Implement everyday features, bug fixes and API changes in the newsmast_mastodon Rails engine. Use mastodon-upgrade for upstream version changes.
---

# Develop a gem change

1. Follow [AGENTS.md](../../../AGENTS.md). Confirm issue, release line and
   consuming host's locked version and revision. Trace the request, initializer,
   prepend or installed override into the matching upstream implementation.
2. Reproduce with a focused failing spec. Choose the smallest compatible change.
   For replaced methods preserve upstream behaviour. For migrations test repeated
   installation. For authentication cover app and web flows separately.
3. Update API documentation for API changes, and CHANGELOG.md for user or tooling
   changes. Keep generated output and unrelated edits separate.
4. Follow [verification](../mastodon-verification/SKILL.md). Explain which
   behaviours require a host rerun and any migration, reinstall or restart.
