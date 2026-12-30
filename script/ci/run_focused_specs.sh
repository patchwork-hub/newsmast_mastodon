#!/usr/bin/env bash
# Runs the specs that cover an upgrade inside a prepared Mastodon host, for the
# `regressions` job of .github/workflows/upgrade-verification.yml.
#
#   run_focused_specs.sh DIR HOST TO_VERSION [--previous]
#
# HOST is a Mastodon checkout with this gem installed and its test database
# prepared. Mastodon's own specs run in the host, this gem's specs run against
# it. With --previous only the tests that must fail on the previous Mastodon
# run. Writes DIR/{upstream,engine}/{results.json,identity.json,exit-code,console.log}.
#
# Failing examples don't fail this script: script/ci/check_coverage.rb decides
# what the results mean, and treats missing ones as blocked.
set -euo pipefail

if [ "$#" -lt 3 ]; then
  echo "Usage: run_focused_specs.sh DIR HOST TO_VERSION [--previous]" >&2
  exit 2
fi
mkdir -p "$1"
dir="$(cd "$1" && pwd)"
host="$(cd "$2" && pwd)"
to="$3"
shift 3
gem="$(cd "$(dirname "$0")/../.." && pwd)"

run_suite() { # SUITE DIRECTORY [RSPEC ARGS...]
  local suite="$1" directory="$2" code=0 list files=()
  shift 2
  list="$(ruby "$gem/script/ci/check_coverage.rb" tests --suite "$suite" --to "$to" ${previous[@]+"${previous[@]}"})"
  while IFS= read -r file; do
    if [ -n "$file" ]; then files+=("$file"); fi
  done <<< "$list"
  if [ "${#files[@]}" -eq 0 ]; then return 0; fi

  mkdir -p "$dir/$suite"
  echo "--- $suite: ${#files[@]} spec files"
  (
    cd "$directory"
    export BUNDLE_GEMFILE="$host/Gemfile" NEWSMAST_SPEC_IDENTITY_PATH="$dir/$suite/identity.json"
    if [ "$suite" = engine ]; then export MASTODON_ROOT="$host" NEWSMAST_STRICT_HOST_BOOT=1; fi
    bundle exec rspec "$@" --format progress --format json --out "$dir/$suite/results.json" "${files[@]}"
  ) 2>&1 | tee "$dir/$suite/console.log" || code="${PIPESTATUS[0]}"
  echo "$code" > "$dir/$suite/exit-code"
  echo "--- $suite: RSpec exit status $code"
}

previous=("$@")
# This order: the gem's suite empties the database when it starts.
run_suite upstream "$host" --require "$gem/script/upgrade/suite_identity.rb"
run_suite engine "$gem"
