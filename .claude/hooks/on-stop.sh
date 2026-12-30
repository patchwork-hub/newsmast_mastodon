#!/usr/bin/env bash
# Stop hook: Claude may end its turn only once script/check.sh passes.
#   exit 0 lets Claude stop.
#   exit 2 sends the end of the check's output back to Claude to fix.
# Any other exit code counts as a broken hook and lets Claude stop anyway,
# so failures here are turned into 0 or 2 on purpose.
#
# To keep turns that change nothing fast, the check is skipped when nothing
# outside docs differs from the branch the work was cut from (origin/main or a
# release line), or when this exact tree already passed. After 3 tries to fix a
# failure, Claude may stop with a warning, so a check it can't fix doesn't trap
# it in a loop. The tree has to pass script/check.sh and CI before it is merged
# anyway.
set -uo pipefail

cd "${CLAUDE_PROJECT_DIR:-$(dirname "$0")/../..}" 2>/dev/null || exit 0
git rev-parse --git-dir >/dev/null 2>&1 || exit 0

# CLAUDE_PROJECT_DIR is the main checkout even when the session works in a git
# worktree, so check the folder that the hook input names, if it is a worktree
# of this repository. One from before script/check.sh existed has no check.
common_dir() { (cd "$1" 2>/dev/null && cd "$(git rev-parse --git-common-dir 2>/dev/null)" && pwd -P); }
session_dir="$(ruby -rjson -e 'puts JSON.parse($stdin.read)["cwd"]' 2>/dev/null)"
if [ -n "$session_dir" ] && [ "$(common_dir "$session_dir")" = "$(common_dir .)" ]; then
  cd "$(git -C "$session_dir" rev-parse --show-toplevel)" || exit 0
fi
[ -x script/check.sh ] || exit 0

state_dir="$(git rev-parse --git-path claude-check)"
mkdir -p "$state_dir" 2>/dev/null || exit 0
max_tries=3

# The branch this work was cut from: whichever of origin/main and the release
# lines (origin/mastodon-X.Y.Z) HEAD has the fewest commits on top of.
base="$(git rev-parse HEAD)"
fewest=""
while read -r ref; do
  ahead="$(git rev-list --count "$ref..HEAD" 2>/dev/null)" || continue
  if [ -z "$fewest" ] || [ "$ahead" -lt "$fewest" ]; then
    merge_base="$(git merge-base HEAD "$ref" 2>/dev/null)" || continue
    fewest="$ahead"
    base="$merge_base"
  fi
done < <(
  git for-each-ref --format='%(refname)' refs/remotes/origin |
    grep -E '^refs/remotes/origin/(main|mastodon-[0-9]+\.[0-9]+\.[0-9]+)$'
)

# Files that differ from that branch, committed or not. Docs, stray Finder
# files and session worktrees don't need the check.
changed="$(
  { git diff --name-only "$base"; git ls-files --others --exclude-standard; } |
    grep -vE '(^docs/|\.md$|\.DS_Store$|^\.claude/worktrees/)' || true
)"
[ -n "$changed" ] || exit 0

# Fingerprint of the tree: HEAD, uncommitted changes and untracked files.
fingerprint="$(
  {
    git rev-parse HEAD
    git diff HEAD --binary
    git ls-files --others --exclude-standard -z | xargs -0 shasum 2>/dev/null
  } | shasum | cut -d' ' -f1
)"
[ "$(cat "$state_dir/passed" 2>/dev/null)" = "$fingerprint" ] && exit 0

log="$state_dir/last.log"
if script/check.sh >"$log" 2>&1; then
  echo "$fingerprint" >"$state_dir/passed"
  rm -f "$state_dir/tries"
  exit 0
fi

tries=$(( $(cat "$state_dir/tries" 2>/dev/null || echo 0) + 1 ))
if [ "$tries" -gt "$max_tries" ]; then
  rm -f "$state_dir/tries"
  printf '{"systemMessage": "script/check.sh still fails after %d tries to fix it. Claude was allowed to stop; the full log is in %s. Fix it before merging."}\n' \
    "$max_tries" "$log"
  exit 0
fi
echo "$tries" >"$state_dir/tries"

{
  echo "script/check.sh failed (try $tries of $max_tries). Fix the failures below before you finish; the full log is in $log."
  tail -n 80 "$log"
} >&2
exit 2
