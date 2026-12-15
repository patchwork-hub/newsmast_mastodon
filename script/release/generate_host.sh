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

ruby "$root/script/ci/use_local_gem_in_host.rb" "$host" --release "$tag"
cd "$host"
export RAILS_ENV=development NODE_ENV=development BUNDLE_GEMFILE="$PWD/Gemfile"

bundle install --jobs 4
bin/rails newsmast_mastodon:install
bin/rails db:prepare
bin/rails db:schema:dump
bundle exec annotaterb models
yarn install --immutable
# --throws also fails when two texts share one message ID.
yarn i18n:extract --throws
