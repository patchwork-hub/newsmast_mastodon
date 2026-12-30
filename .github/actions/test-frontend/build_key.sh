#!/usr/bin/env bash
# Prints a key for the frontend that Vite would build in a Mastodon checkout:
#
#   build_key.sh HOST
#
# Mastodon uses a build that is there without checking its age, so a key that
# misses a change would test old assets without a word. The key therefore covers
# every file of the checkout, as it is on disk, with this gem's files installed.
# Only files that Vite can't read are left out, because they differ between jobs
# or change without a change to the frontend. When in doubt, don't add to them.
set -euo pipefail

host="${1:?Usage: build_key.sh HOST}"
here="$(cd "$(dirname "$0")" && pwd)"

unrelated=(
  ':(exclude,top).newsmast_mastodon_installed' # has the time of the installation
  ':(exclude,top)Gemfile'
  ':(exclude,top)Gemfile.lock' # resolved again in each job
  ':(exclude,top)db'           # db:prepare rewrites db/schema.rb
  ':(exclude,top)spec'
)

# A second index, so that the checkout's own stays as it is.
index="$(mktemp -d)"
trap 'rm -rf "$index"' EXIT
export GIT_INDEX_FILE="$index/index"
git -C "$host" read-tree HEAD
git -C "$host" add --all
files="$(git -C "$host" ls-files --stage -- ':(top)' "${unrelated[@]}")"

{
  node --version
  echo "RAILS_ENV=${RAILS_ENV:-} NODE_ENV=${NODE_ENV:-}"
  # How the build is made.
  cat "$here/action.yml" "$here/build_key.sh"
  echo "$files"
} | git hash-object --stdin
