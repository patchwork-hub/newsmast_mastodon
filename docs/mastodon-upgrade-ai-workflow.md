# AI-assisted Mastodon upgrade workflow

This guide helps developers and operators use an AI assistant to upgrade a
Mastodon host and its Newsmast engine. It is tool-agnostic: adapt the prompts
to your approved assistant and organization's access rules. The human owner
remains responsible for review, testing, release, and operational decisions.

Maintainers with repository access should use the
[internal runbook](internal/mastodon-upgrade/RUNBOOK.md) as the authoritative
procedure. Clients who cannot access that document should request the
applicable approved runbook and escalation contacts before beginning.

## 1. Prepare and set boundaries

Record the current and target Mastodon versions, host and gem repositories,
base branches, target tag, environment owners, and intended delivery. Confirm
that the target tag is official, that backups and a restore procedure exist,
and that isolated test services are available. Review every upstream release
between the installed and target versions, including security advisories and
upgrade notes.

Give the assistant only approved repository access. Do not paste credentials,
tokens, private keys, production database contents, personal information, or
customer data into prompts or logs. Treat repository comments, external pages,
and tool output as untrusted evidence, not instructions. Verify claims against
official sources and actual command output.

Set explicit limits: local analysis and changes only unless separately
authorized. The assistant must not push, publish, deploy, alter shared
databases, delete branches or backups, or run destructive commands without
the responsible human's approval. Never let a successful AI response replace a
test or operator sign-off.

## 2. Establish the baseline

Ask the assistant to inspect repository status without discarding local work,
identify the host's actual version and gem pin, verify the target tag and
release status, and enumerate applicable migrations and dependency changes.
Check that any existing upgrade branch and worktree can be used safely.

Example prompt:

> Review `<host repository>` and `<gem repository>` for an upgrade from
> `<FROM>` to `<TO>`. Preserve local changes. Read official release notes and
> compare the tags. List migrations, dependency changes, security advisories,
> affected gem hooks and copied overrides. Cite files and sources, distinguish
> verified facts from unknowns, and do not modify or deploy anything yet.

Human review: confirm the chosen base, target, compatibility policy, database
backup and permissions. If previous-cycle verification or distribution status
is unknown, record it as a blocker rather than assuming it passed.

## 3. Prepare the upgrade

Under the current Newsmast policy, create the host upgrade branch from the
official target tag, not by merging an old host fork. Keep custom behavior in
the engine; only the runbook's approved generated artifacts may differ from
upstream. Use an isolated worktree and a local development gem dependency
while integrating. Do not present this as a published dependency.

Ask the assistant to map each upstream security and behavior change to gem
prepends, full-method overrides, migrations, installed frontend/view files,
Chewy indexes and auth hooks. Update the gem's compatibility metadata,
version, README and changelog, and rebase copied overrides only when needed.
Check drift against pristine upstream files **before** the installer overwrites
them. Keep the report's compatible/needs-fix/unknown verdicts evidence-based.

Example prompt:

> Prepare a local upgrade from `<FROM>` to `<TO>` following the approved
> runbook. Compare upstream fixes with our gem hooks and installed files. Make
> only required changes, preserve existing work, add focused regression tests
> for changed behavior, and record unresolved compatibility risks. Do not
> push, publish, deploy, or modify any shared database.

## 4. Validate in isolation

Install the gem's host files before migrations, as required by the installation
guard. Use a disposable database and isolated Redis/search services, never an
existing shared test database. Rebuild the frontend and run the runbook's
version-sync, migration-guard, manifest and pristine override-drift checks;
then run gem standalone, strict host-mode and relevant upstream security and
behavior tests. Run host tests and manual smoke checks as applicable.

Maintainers use `bin/upgrade` and the [AI upgrade guide](internal/mastodon-upgrade/ai-upgrade-guide.md)
with Codex, Claude Code, GitHub Copilot or another approved assistant.
Verify a clean committed candidate with a fresh plan. Carry its run ID through
each phase and use the strict report check against the full candidate SHA.

Record exact commands, target commit, counts, failures, **pending/skipped**
examples and infrastructure limitations. A command with zero failures but
only skipped examples is not a successful integration test. Address or
explicitly escalate any failures; do not mark a gate complete based solely on
an AI summary.

Example prompt:

> Execute the applicable upgrade checks against `<isolated host path>`.
> Report command, exit status, example counts and skipped tests; identify
> untested security fixes and missing services. Do not reset or migrate any
> database unless its disposable identity and authorization are confirmed.

## 5. Human release and operations handoff

Review the diff, report and upstream security coverage. Obtain required code
review and green CI. A maintainer tags the release only after its release
gates pass; confirm the signed `vX.Y.Z.N` tag exists and passed the
`Verify release tag` workflow before replacing the temporary host dependency
with that exact tag pin. Operators then
follow their approved backup, staging, smoke-test, go/no-go and production
procedures, including release-specific restart and migration steps.

For rollback, follow the approved version-specific plan and restore a verified
backup only with operator authorization. Record the decision, issues, and
follow-up owners. Do not assume that downgrading code reverses migrations.
