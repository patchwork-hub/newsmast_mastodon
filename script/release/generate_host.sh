#!/usr/bin/env bash
# Generates a Mastodon host for a released gem, in a clean checkout of the
# upstream tag: the release's Git pin, the files the gem installs, the schema,
# the model annotations and the extracted translations.
#
#   script/release/generate_host.sh HOST_DIR vX.Y.Z.N
#
# Needs PostgreSQL and Redis (DB_* and REDIS_URL, with an empty database named
# by DB_NAME), and the host's Ruby and Node. Runs in development mode, because
# Mastodon loads annotaterb only there.
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
host="$1"
tag="$2"

# Runs a command. When it fails, its last lines go into an error annotation,
# which can be read without access to the log.
log="$(mktemp "${TMPDIR:-/tmp}/generate-host.XXXXXX")"
trap 'rm -f "$log"' EXIT
step() {
  local code=0 text
  "$@" 2>&1 | tee "$log" || code=$?
  [ "$code" = 0 ] && return 0
  text="$(tail -n 25 "$log" | cut -c 1-300 | tail -c 3000)"
  text="${text//'%'/%25}"
  echo "::error::$* failed with exit status ${code}:%0A${text//$'\n'/%0A}"
  exit "$code"
}

step ruby "$root/script/ci/use_local_gem_in_host.rb" "$host" --release "$tag"
cd "$host"
export RAILS_ENV=development NODE_ENV=development BUNDLE_GEMFILE="$PWD/Gemfile"

step bundle install --jobs 4
step bin/rails newsmast_mastodon:install
step bin/rails db:prepare
step bin/rails db:schema:dump
step bundle exec annotaterb models
step yarn install --immutable
# Without --throws, which v4.7.7.0 doesn't pass. The upgrade verification's
# `frontend` job uses it, and later releases need that job.
step yarn i18n:extract
