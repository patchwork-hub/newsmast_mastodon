# Release flow

How changes reach a release of `newsmast_mastodon`. Every rule here is checked
by CI, by the release workflow or by a repository ruleset; the
[enforcement table](#what-is-enforced-and-where) says which. The step-by-step
operator runbook for cutting a release is
[`docs/internal/mastodon-upgrade/release.md`](internal/mastodon-upgrade/release.md).

## Branches and versions

| Branch | What it is | Who pushes |
| --- | --- | --- |
| `mastodon-X.Y.Z` | The release line for Mastodon `X.Y.Z`. One per Mastodon version, long-lived. | Nobody directly: changes land by pull request. |
| `feat/…`, `fix/…`, `docs/…`, `chore/…` | Short-lived work branches, cut from a release line. | You. |
| `main` | Repository default branch. Carries the newest release: the release workflow merges each newest release tag into it. | The release workflow. No feature work lands here. |

The gem version is `X.Y.Z.N`: `X.Y.Z` is the Mastodon version, `N` the gem patch
level on that line (`4.7.7.0`, `4.7.7.1`, …). **A patch level is a tag, never a
branch.** There is no `mastodon-4.7.7.1` branch; `v4.7.7.1` is a tag on
`mastodon-4.7.7`. The `mastodon-` prefix is reserved for release lines, so name
work branches `feat/…`, `fix/…`, `docs/…` or `chore/…`.

A release is a signed tag `vX.Y.Z.N` on `mastodon-X.Y.Z`. Hosts pin it:

```ruby
gem "newsmast_mastodon", git: "https://github.com/patchwork-hub/newsmast_mastodon.git", tag: "vX.Y.Z.N"
```

Nothing is published to RubyGems.

## 1. Everyday change

1. Branch from the release line you are changing:

   ```bash
   git switch mastodon-4.7.7 && git pull --ff-only
   git switch -c fix/short-description
   ```

2. Commit with signed commits (`git commit -S`, or `commit.gpgsign = true`).
3. Add a line under `## [Unreleased]` in `CHANGELOG.md` for any change to code or
   behaviour. Never edit the entry of a released version.
4. Leave `lib/newsmast_mastodon/version.rb` alone. Only a release pull request
   changes the version.
5. Open the pull request **into `mastodon-X.Y.Z`**, get CI green and a
   maintainer review, resolve the review threads, and squash-merge.

## 2. A change that several lines need

Land it on the **oldest** supported line that needs it, then port it forward to
every newer line, one pull request per line, before any of them is released:

```bash
git switch -c fix/thing-4.7.7 origin/mastodon-4.7.7
git cherry-pick -x <commit from mastodon-4.7.6>
```

Never merge one release line into another: that carries the other line's
version and CHANGELOG with it, and CI rejects the version change. Mention the
ported commit in the pull request so reviewers can check every newer line has
it.

## 3. Releasing a patch level (`X.Y.Z.N` → `X.Y.Z.(N+1)`)

Maintainers only.

1. On a `chore/release-X.Y.Z.(N+1)` branch from `mastodon-X.Y.Z`, in one commit:
   - `lib/newsmast_mastodon/version.rb`: `VERSION = "X.Y.Z.(N+1)"`.
   - `CHANGELOG.md`: turn `## [Unreleased]` into
     `## [X.Y.Z.(N+1)] - YYYY-MM-DD` and leave a new, empty `## [Unreleased]`
     above it.
   - `README.md`: the version line, for example
     ``` `4.7.7.1` is a gem-only patch release, still for Mastodon `4.7.7` ```.
2. Open it as `chore(release): vX.Y.Z.(N+1)` into `mastodon-X.Y.Z` and merge it
   when CI passes.
3. Tag the merge commit with a **signed, annotated** tag and push it:

   ```bash
   git switch mastodon-X.Y.Z && git pull --ff-only
   git tag -s vX.Y.Z.(N+1) -m "Release vX.Y.Z.(N+1)"
   git push origin vX.Y.Z.(N+1)
   ```

4. The `Verify release tag` workflow checks the tag and creates the GitHub
   Release. Confirm it on the
   [Releases page](https://github.com/patchwork-hub/newsmast_mastodon/releases),
   then re-pin the hosts.
5. If the tag is the newest release, the workflow also merges it into `main` by pull request.
   A patch on an older line (say `v4.6.10.1` while `v4.7.7.0` exists) is not
   merged into `main`.

## 4. Supporting a new Mastodon version

A maintainer cuts `mastodon-X.Y.Z` (the new version) from the head of the line of
the version that the hosts run now. An upgrade can skip Mastodon versions, and the
skipped ones need no line. The upgrade is made on a `feat/…` branch and merged into the new line
by pull request, following the upgrade guide
([`docs/internal/mastodon-upgrade/GUIDE.md`](internal/mastodon-upgrade/GUIDE.md)).
The first release on the new line is `X.Y.Z.0`. The old line stays open for
patch releases while hosts still run that Mastodon version.

## Never

- Push directly to `main` or a `mastodon-X.Y.Z` branch, force-push it or delete it.
- Create a branch for a patch level (`mastodon-4.7.7.1`) or with a `v`
  (`mastodon-v4.7.7`), or a work branch starting with `mastodon-`.
- Change `VERSION` outside a release pull request, skip a patch level, or reuse
  a released one.
- Edit the CHANGELOG entry of a released version.
- Push a lightweight or unsigned tag, or move, re-point or delete a released
  tag. Hosts lock the tag's object ID in `Gemfile.lock`; a moved tag gives the
  same version different code. Fix forward with the next patch level.
- Merge one release line into another.
- Open feature pull requests against `main`. It only receives releases.

## What is enforced, and where

| Rule | Enforced by | What happens |
| --- | --- | --- |
| Pull requests target `main` or a `mastodon-X.Y.Z` branch, never `mastodon-X.Y.Z.N` or `mastodon-vX.Y.Z` | CI `release-flow` | Fails and names the right base branch |
| Work branches don't use the `mastodon-` prefix | CI `release-flow` | Fails; rename the branch |
| `VERSION` on `mastodon-X.Y.Z` is `X.Y.Z.N` | CI `release-flow` | Fails |
| A version change raises `N` by exactly one, or starts a new line at `.0`, and isn't already tagged | CI `release-flow` | Fails and names the expected version |
| A release pull request has a dated CHANGELOG entry and an empty Unreleased | CI `release-flow` | Fails |
| Released CHANGELOG entries are not edited | CI `release-flow` | Fails, unless a maintainer adds the `release-history-edit` label for a deliberate correction |
| Code changes come with a CHANGELOG entry | CI `changelog-policy` | Fails, unless a maintainer adds the `no-changelog` label |
| `VERSION`, gemspec Mastodon requirement, README and latest CHANGELOG entry agree | spec `version_sync_spec.rb` | CI `test` fails |
| Release branches: no direct pushes, no force-push, no deletion, signed commits, `ci-ok` green (reported by GitHub Actions, not posted by hand), review threads resolved | Ruleset `Release branches: protection` | GitHub refuses the push or the merge |
| Pull requests into a release branch have no new CodeQL alerts, no risky new dependency and clean workflows (`CodeQL`, `dependency-review`, `lint-workflows`) | Ruleset `Release branches: security checks` | GitHub refuses the merge |
| `main` carries the newest release | `Verify release tag` workflow, `sync-main` job | The job fails and says why (a missing permission of `MAIN_SYNC_TOKEN`, or a merge conflict), and leaves its pull request open |
| `main` changes only by pull request, with `ci-ok` green and a merge commit; no direct push, force-push or deletion, for admins too | Ruleset `Main: releases only, by pull request` | GitHub refuses the push or the merge |
| No `mastodon-*.*.*.*` or `mastodon-v*` branches | Ruleset `Release branches: no patch-level or v-prefixed branches` | GitHub refuses to create the branch |
| Release tags can't be moved or deleted (repository admins can, for a same-day mistake before anyone pins it) | Ruleset `Release tags: immutable` | GitHub refuses the push |
| The tag matches `VERSION`, is on `mastodon-X.Y.Z`, is annotated and signed with a key GitHub verifies, follows the previous patch level, and the specs, RuboCop and gem build pass | `Verify release tag` workflow | No GitHub Release is created; the run fails |
| The tag's commit passed CI and the Security workflow on `mastodon-X.Y.Z`: the newest push run of each for that exact commit, every job planned by `config/release_matrix.yml` and the release tags, and valid evidence of each from that run | `Verify release tag` workflow, `ci-evidence` job (`script/release/check_ci_evidence.rb`) | No GitHub Release is created; the run fails. It waits up to 90 minutes for runs still in progress |

After a maintainer adds or removes a label, re-run the `release-flow` or
`changelog-policy` job on the pull request: labels don't start a new CI run.

Repository admins apply or update the rulesets in
[`.github/rulesets/`](../.github/rulesets/) with:

```bash
script/ci/apply_rulesets.sh
```

## When a rule was broken

| What happened | Fix |
| --- | --- |
| Pull request opened against the wrong base (`mastodon-4.7.7.1`) | Edit the pull request and change its base to `mastodon-4.7.7`. Delete the stray branch once nothing targets it. |
| Work branch named `mastodon-…` | Push the commits to a `fix/…` branch and open a new pull request; close the old one. |
| `VERSION` changed in a feature pull request | Revert that line in the pull request. The release pull request changes it. |
| Released CHANGELOG entry edited | Move the note under `## [Unreleased]`. |
| A fix landed on an older line but not the newer ones | Port it forward (section 2) before the next release of each newer line. |
| Tag pushed that fails `Verify release tag` | No GitHub Release exists and no host should pin it. An admin deletes the tag (`git push origin :refs/tags/vX.Y.Z.N`); fix the cause by pull request, then tag the fixed merge commit. |
| A released tag turned out to be broken | Don't move it. Release `X.Y.Z.(N+1)` with the fix, note the problem in the broken version's GitHub Release, and re-pin the hosts. |
