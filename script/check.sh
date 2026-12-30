#!/usr/bin/env bash
# The fast local part of CI: RuboCop, the API docs check and the standalone
# (SQLite) spec suite. It takes about a minute. The Postgres subset,
# host-integration and drift jobs need a Mastodon checkout, so they run in CI
# only. Every step runs even if an earlier one fails, so one run shows every
# failure. Exits non-zero if any step failed.
#
# Claude's stop hook (.claude/hooks/on-stop.sh) runs this before Claude may
# finish a turn, so keep it fast and runnable from a fresh clone.
set -uo pipefail

cd "$(dirname "$0")/.."

# Read source files as UTF-8 even where no locale is set (some sandboxes and
# minimal containers default to US-ASCII, and the specs then fail to load).
export RUBYOPT="${RUBYOPT:+$RUBYOPT }-Eutf-8"
export RAILS_ENV=test
export RUBOCOP_CACHE_ROOT="${RUBOCOP_CACHE_ROOT:-tmp/rubocop}"

if ! bundle check >/dev/null 2>&1; then
  echo "==> bundle install"
  bundle install --jobs 4 || exit 1
fi

failed=()

run() {
  local name="$1"
  shift
  echo "==> $name: $*"
  if "$@"; then
    echo "--- $name passed"
  else
    echo "--- $name FAILED"
    failed+=("$name")
  fi
}

run rubocop bundle exec rubocop
run api-docs bundle exec rake api:verify
run specs bundle exec rspec

if [ ${#failed[@]} -gt 0 ]; then
  echo "check.sh: failed: ${failed[*]}" >&2
  exit 1
fi
echo "check.sh: all checks passed"
