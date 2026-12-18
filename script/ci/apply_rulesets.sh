#!/usr/bin/env bash
# Creates or updates the repository rulesets in .github/rulesets/ (needs repo admin).
#   script/ci/apply_rulesets.sh [owner/repo]
set -euo pipefail
REPO="${1:-patchwork-hub/newsmast_mastodon}"
DIR="$(cd "$(dirname "$0")/../../.github/rulesets" && pwd)"

for file in "$DIR"/*.json; do
  name="$(ruby -rjson -e 'print JSON.parse(File.read(ARGV[0]))["name"]' "$file")"
  id="$(gh api "repos/${REPO}/rulesets" --paginate --jq ".[] | select(.name == \"${name}\") | .id")"
  if [ -n "$id" ]; then
    gh api --method PUT "repos/${REPO}/rulesets/${id}" --input "$file" >/dev/null
    echo "updated: ${name}"
  else
    gh api --method POST "repos/${REPO}/rulesets" --input "$file" >/dev/null
    echo "created: ${name}"
  fi
done
