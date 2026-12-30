---
name: mastodon-release-readiness
description: Audit existing local and CI evidence for a newsmast_mastodon upgrade or release. Read-only, without approving gates or publishing.
---

# Check release readiness

Follow [release flow](../../../docs/release-flow.md) and the
[release runbook](../../../docs/internal/mastodon-upgrade/release.md).
Do not run decide, sign, push, merge, dispatch workflows or deploy.

1. Identify release line, expected candidate SHA, upstream tags and exact run ID.
   Read `bin/upgrade status --to TO --run ID` and the existing report.json.
   A missing or mismatched run, stale result, dirty candidate or missing
   strict report evidence requires fresh verification by the developer.
2. Check candidate_check.passed and its SHA, verdict passed, publishable true, gem and host gates ready, suite
   counts and pending reasons, impact decisions and browser findings. Separate
   a generic rehearsal from a verified tenant baseline. Never infer approval.
3. Verify ci-ok and required jobs for the exact commit on GitHub. Separate
   PR evidence from release-line CI. After tagging verify the signed tag,
   release workflow and host lock before reporting rollout readiness.
4. Return each gate, evidence link, blocker and owner. Staging and production
   remain human decisions. Report unavailable evidence explicitly.
