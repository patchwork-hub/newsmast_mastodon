# Gem Release Runbook

This is the living team runbook for releasing `newsmast_mastodon`.

The gem is **not published to RubyGems**. A release is a signed `vX.Y.Z.N` tag
on the `mastodon-X.Y.Z` branch, and hosts pin that tag as a git source:

```ruby
gem "newsmast_mastodon",
    git: "https://github.com/patchwork-hub/newsmast_mastodon.git",
    tag: "vX.Y.Z.N"
```

Pushing a tag that matches `v*` runs the `Verify release tag` workflow. It
checks the tag and, once the checks pass, creates the GitHub Release for it on
the [Releases page](https://github.com/patchwork-hub/newsmast_mastodon/releases).
Nothing is published to RubyGems.

The branch, version and tag rules that CI and the repository rulesets enforce
are in [`docs/release-flow.md`](../../release-flow.md).

## 1. Prerequisites

1. You have push access to the repository.
2. Your local `mastodon-X.Y.Z` branch is up to date with the remote.
3. Working tree is clean before starting the release.
4. Commit and tag signing are configured for your Git identity.

Check:

```bash
git checkout mastodon-X.Y.Z
git pull --ff-only origin mastodon-X.Y.Z
git status
```

## 2. Versioning Policy (Compatibility-First)

Use compatibility-first versioning: `X.Y.Z.N`.

1. `X.Y.Z` tracks the target Mastodon version.
2. `N` is the gem patch level for that exact Mastodon line.
3. New Mastodon target -> reset to `.0` (for example `4.5.11.2` -> `4.5.12.0`).

Examples:

1. `4.5.11.0` -> `4.5.11.1` for gem-only fixes.
2. `4.5.11.1` -> `4.5.12.0` for next Mastodon compatibility line.

## 3. Files You Must Update

1. `lib/newsmast_mastodon/version.rb`
2. `CHANGELOG.md`

The gemspec reads the gem version from `NewsmastMastodon::VERSION`. For a new
Mastodon target, also update its `mastodon_version_requirement` metadata and
the README compatibility mapping, then run `spec/compatibility/version_sync_spec.rb`.
Confirm the release tag exists on the remote before instructing a host to pin
it.

## 4. Preflight Checks

Run all checks before creating a release tag.

```bash
bundle install
bundle exec rspec
bundle exec rubocop
bundle exec rake build
```

Optional API checks (if release touches API behavior):

```bash
bundle exec rake api:verify
bundle exec rake api:postman
bundle exec rake api:smoke
```

## 5. Release Procedure

Replace `X.Y.Z.N` with the target gem version. Release changes go through a PR
into `mastodon-X.Y.Z` like any other change.

1. Update the version constant if needed.

```bash
# edit file and set VERSION = "X.Y.Z.N"
$EDITOR lib/newsmast_mastodon/version.rb
```

2. Date the changelog entry.

Update `CHANGELOG.md` by:
- Moving release-ready entries from `Unreleased` into `## [X.Y.Z.N] - YYYY-MM-DD`.
- Creating a new empty `Unreleased` section at the top for future changes.

The release workflow fails if this dated heading is missing.

3. Re-run preflight checks.

```bash
bundle exec rspec
bundle exec rubocop
bundle exec rake build
```

4. Commit the release changes, open a PR into `mastodon-X.Y.Z` and merge it on
green CI.

```bash
git add lib/newsmast_mastodon/version.rb CHANGELOG.md
git commit -S -m "chore(release): vX.Y.Z.N"
```

5. Before signing, check that CI and the Security workflow passed on the exact
   commit you will tag. The merge's push to `mastodon-X.Y.Z` runs both. A green
   run on an earlier commit, the pull request run or a manual run doesn't
   count. Add `--wait 5400` to wait for runs in progress. The next section says
   what the check needs.

```bash
git checkout mastodon-X.Y.Z
git pull --ff-only --tags origin mastodon-X.Y.Z
ruby script/release/check_ci_evidence.rb --repo patchwork-hub/newsmast_mastodon \
  --sha "$(git rev-parse HEAD)" --version X.Y.Z.N
```

6. Tag that commit and push the tag.

```bash
git tag -s vX.Y.Z.N -m "Release vX.Y.Z.N"
git push origin vX.Y.Z.N
```

If signing is not yet configured in your environment, set it up before release.

7. Check the `Verify release tag` run.

```bash
gh run list --workflow "Verify release tag" --limit 5
gh run watch
```

It fails when the tag doesn't match `lib/newsmast_mastodon/version.rb`, the
tagged commit isn't on `mastodon-X.Y.Z`, `CHANGELOG.md` has no dated
`## [X.Y.Z.N]` heading, or the specs, RuboCop or the gem build fail. Its
`ci-evidence` job also runs the check from step 5 on the tag's commit
(`script/release/check_ci_evidence.rb`). That job waits up to 90 minutes for a
CI run that hasn't finished, then fails with the command to re-run it:
`gh run rerun <run id> --failed`. No GitHub Release is created for a tag that
fails.

**What the check needs.** The jobs of a run can't show that one is missing, so
the check first works out the plan from the released commit:

- `config/release_matrix.yml` lists the Ruby versions, search engines, host parts
  and browser jobs, and the jobs of the Security workflow. A spec fails when a
  workflow has another matrix, so testing less takes a reviewed change of both.
- `script/upgrade/starting_points.rb` picks the databases, from the release tags
  there were when CI started. That is why the check needs all tags.

Every planned job must have succeeded for that commit. Every job that uploads
evidence must have left one artifact with its results and a `provenance.json`
(`script/ci/evidence_provenance.rb`): repository, workflow, event, branch, commit,
run, attempt, job, Ruby version, and the tested gem and Mastodon commits. A missing field, or
one that doesn't match, blocks the release.

| It says | Do this |
| --- | --- |
| A job is not in the run | Find out why it didn't run. Don't remove it from the plan to release |
| An artifact is missing or expired | Re-run all jobs of the run. GitHub allows that for 30 days and keeps artifacts for 90. After that, the commit needs a new push to the branch, and an existing tag a new patch release |
| A database job is not in the run or not in the plan | The release tags changed around the time CI started, or your local tags are out of date. Compare them with `git ls-remote --tags origin`, delete local tags that GitHub doesn't have, and check again. If it still fails, re-run all jobs |
| `config/release_matrix.yml` is not in the commit | The commit is older than this check. On this line, release a newer one. An older line first needs the check, its policy and the workflows ported to it |
| Security job `dependency-review` was skipped | The commit came with the push that created the branch. It needs another push, such as the merge of the release pull request |
| The commit is not in this checkout | `git fetch --tags origin` |

After **Re-run failed jobs**, the jobs that had passed still count: the check finds
the attempt that ran each one, accepts only that attempt's evidence, and says how
many it kept.

The check doesn't publish or sign anything. That stays with the maintainer.

When it passes, its `github-release` job creates the GitHub Release `vX.Y.Z.N`.
The notes are the Gemfile pin for the tag followed by the version's CHANGELOG
entry (`script/release/release_notes.rb`). The release is marked Latest only when
`vX.Y.Z.N` is the highest release tag, so a patch on an older `mastodon-X.Y.Z`
line doesn't take Latest from a newer line. Re-running the workflow updates the
notes of an existing release instead of failing.

Then its `sync-main` job merges the release into `main`, when `vX.Y.Z.N` is the
highest release tag; a patch on an older line leaves `main` alone. It skips
the merge when `main` already contains the tag. `main` takes changes only by pull
request, so the job opens one from `release-sync/vX.Y.Z.N`, a branch at the
released commit, and merges it as soon as GitHub allows
(`script/release/sync_main.rb`). It has no exception from the rules. GitHub signs
the merge commit.

The job needs the `MAIN_SYNC_TOKEN` repository secret: a fine-grained personal
access token (or GitHub App token) for this repository only, with **Contents**,
**Pull requests** and **Workflows**, each **Read and write**. `GITHUB_TOKEN` can't be
used because it may not update files under `.github/workflows/`, which releases
often change. Without the secret the job fails with a message saying so; the
GitHub Release is already created by then. To add it:

```bash
gh secret set MAIN_SYNC_TOKEN --repo patchwork-hub/newsmast_mastodon
```

If the job fails, it leaves its pull request open and says why. After fixing the
cause, run the job again, or merge the pull request with **Create a merge commit**.

On a merge conflict, `main` has changes the release doesn't. Merge `main` into the
`release-sync/` branch, keep the release's version of each conflicting file, and
merge the pull request by hand.

## 6. Post-Release Verification

1. Confirm the tag exists on the remote and is signed.

```bash
git ls-remote --tags origin | grep "refs/tags/vX.Y.Z.N$"
git verify-tag vX.Y.Z.N
```

2. Confirm the `Verify release tag` run passed and the release is listed.

```bash
gh release view vX.Y.Z.N
```

## 7. Hand the release to the host

Once `Verify release tag` has passed, run the `Prepare host pin` workflow. GitHub
only offers a manual workflow that is on `main`, where the release put it.

```bash
gh workflow run prepare-host-pin.yml --repo patchwork-hub/newsmast_mastodon -f tag=vX.Y.Z.N
```

It verifies the release again, generates the host twice from the official
Mastodon tag with the release pinned, checks the host modification policy in
release mode, and runs the gem's specs in that host. Its `host-pin-vX.Y.Z.N`
artifact then holds:

| File | Content |
| --- | --- |
| `host.patch` | The whole change against `patchwork-mastodon-X.Y.Z`, or against the Mastodon tag when that branch doesn't exist yet |
| `pr.md` | The pull request description, with links to the release, its CI run and upstream |
| `APPLY.md` | The commands to check and apply the patch, sign the commit and open a draft pull request |
| `handoff.json` | The commits, the resulting tree and the patch's checksum |

Nothing is uploaded when the release workflow failed, the tag moved, the two
generations differ, a file breaks the policy, or a spec failed. Run it soon
after the release: it reads the CI evidence, which GitHub deletes after a while.

The workflow has no access to the host repository beyond reading it. The
patch keeps changes on the branch that don't come from the gem, and the run and
`pr.md` list them, because the policy doesn't allow them.

A pull request that changes the workflow or the generation script rehearses
this with the newest release, up to the specs, and writes no handoff.

### Record what is deployed

CI rehearses the database upgrade from the releases in
[`config/deployed_releases.yml`](../../../config/deployed_releases.yml). Until a
deployment is listed there, no CI result says anything about upgrading it, and the
newest release is no substitute: it may not be deployed.

After a deployment, its operator looks up what runs there and opens a pull request
with the new entry into the current `mastodon-X.Y.Z` branch. Never into `main`: the
upgrade verification, which compares the entry with the tags, doesn't run there.

1. On the host, run `script/staging/deployed_revision.rb` as described in
   [staging-checks.md](staging-checks.md). It only reads.
2. Take `gem_tag` from `gem_source.tag`, and `mastodon_version` without anything
   after a `+`. `gem_source.revision` must be what `git rev-parse vX.Y.Z.N` prints here.
3. Take `gem_commit` from `git rev-parse "vX.Y.Z.N^{commit}"`.
4. Put your GitHub name in `confirmed_by` and the date you looked in `confirmed_on`.

CI refuses an entry whose tag, commit or Mastodon version don't belong together. A
host that doesn't pin a `vX.Y.Z.N` tag, such as one on `v4.6.5`, can't be listed.

State of `patchwork-mastodon` on 2026-12-15:

- No branch is protected and there are no rulesets, so nothing there enforces
  review or signed commits. Add a rule for `patchwork-mastodon-*` before
  any automation may write to it.
- Pushing to `patchwork-mastodon-4.7.7` doesn't deploy. That branch only has
  Mastodon's own workflows; some of them run on pull requests.
- No automation identity is approved, so the pull request is opened by hand.

## 8. Rollback And Incident Playbooks

### A) Verification failed

1. Inspect the workflow logs.
2. If no host has pinned the tag yet, a repository admin deletes it, before the
   fix is merged. Otherwise CI for the fix rehearses the upgrade from the failed
   tag, and the release check then misses the one from the last good release. If
   the fix was merged first, re-run all jobs of its CI run after the deletion.
3. Fix the root cause on `mastodon-X.Y.Z` by pull request, then repeat section 5
   from step 5, the check before signing.

```bash
git tag -d vX.Y.Z.N
git push origin :refs/tags/vX.Y.Z.N
```

### B) A released tag must be withdrawn

Don't move or reuse a tag that a host may already have pinned: Bundler records
the tag's object ID in `Gemfile.lock`. Release a fixed `X.Y.Z.(N+1)` instead and
re-pin the host to it. Edit the withdrawn version's GitHub Release notes to say
why, and point to the fixed release.

## 9. Troubleshooting

1. Workflow did not trigger:
- Ensure tag matches `v*` (for example `v4.7.7.0`).
- Ensure tag exists on remote: `git ls-remote --tags origin`.

4. "lightweight tag" or "cannot verify the signature":
- Re-create it with `git tag -s` (annotated and signed) using a signing key
  added to your GitHub account.

5. "does not exist" / "A later patch level is already released":
- Patch levels go up by one on each line. Release the next number in sequence.

2. Version mismatch:
- Confirm `lib/newsmast_mastodon/version.rb` has the intended version.
- Confirm tag and version match exactly (`vX.Y.Z.N` vs `X.Y.Z.N`).

3. "is not on branch":
- Tag the commit on `mastodon-X.Y.Z`, where `X.Y.Z` is the first three parts
  of the version, after the release PR is merged.

## 10. Operator Checklist

Use this checklist for each release:

1. Branch updated and clean working tree.
2. Version bump in `lib/newsmast_mastodon/version.rb`.
3. Dated changelog entry in `CHANGELOG.md`.
4. Tests/lint/build pass.
5. Release commit merged to `mastodon-X.Y.Z`.
6. `script/release/check_ci_evidence.rb` reports the merged commit ready.
7. Signed tag `vX.Y.Z.N` created on that branch and pushed.
8. `Verify release tag` workflow passed and the GitHub Release exists.
9. `Prepare host pin` passed, and its patch is reviewed in a host pull request.
10. After the deployment, `config/deployed_releases.yml` says what is deployed.
