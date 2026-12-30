#!/usr/bin/env bash
# Starts an upgraded Mastodon with this gem on http://localhost:3000, with test
# accounts and content, for exploring it in a browser before a release.
#
#   script/explore/start.sh --to 4.7.10 --workdir <run>/work --out tmp/explore/4.7.10
#
# <run> is the directory of a bin/upgrade run that has prepared the host. OUT
# gets server.log and a form for the results, exploration.yml. Runs until
# stopped. The guide is docs/internal/mastodon-upgrade/ai-exploration.md.
#
# Only for this machine: everything is local, and the passwords are made up and
# kept in <workdir>/dev-credentials.env.

set -euo pipefail

gem_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
to="" workdir="" out=""
while [ $# -gt 0 ]; do
  [ $# -ge 2 ] || { echo "error: $1 needs a value" >&2; exit 2; }
  case "$1" in
    --to) to="${2#v}" ;;
    --workdir) workdir="$2" ;;
    --out) out="$2" ;;
    *) echo "error: unknown option $1" >&2; exit 2 ;;
  esac
  shift 2
done
[ -n "$to" ] && [ -n "$workdir" ] && [ -n "$out" ] || { echo "usage: $0 --to VERSION --workdir DIR --out DIR" >&2; exit 2; }
[ -d "$workdir/host" ] || { echo "error: no host in $workdir. Run bin/upgrade prepare and verify first." >&2; exit 2; }
mkdir -p "$out"
workdir="$(cd "$workdir" && pwd)"
out="$(cd "$out" && pwd)"

echo "Preparing the host (a few minutes the first time)"
"$gem_root/script/upgrade/local_host_check.sh" --to "$to" --workdir "$workdir" --prepare-dev \
  --only services,host-install,dev-db,dev-js,dev-admin

echo "Adding test accounts and content"
(
  # shellcheck disable=SC1091
  . "$workdir/env.sh"
  set -a
  # shellcheck disable=SC1091
  . "$workdir/dev-credentials.env"
  set +a
  cd "$workdir/host"
  BUNDLE_GEMFILE="$workdir/host/Gemfile" RAILS_ENV=development bin/rails runner "$gem_root/script/explore/seed.rb"
) > "$out/seed.log" 2>&1 || { tail -n 20 "$out/seed.log" >&2; exit 1; }
tail -n 1 "$out/seed.log"

ruby "$gem_root/script/explore/exploration.rb" form --to "$to" --out "$out"
echo "Their password is UPGRADE_ADMIN_PASSWORD in $workdir/dev-credentials.env"
echo "Starting http://localhost:3000 (log: $out/server.log). Stop it with Ctrl-C."
# Keeps mails on http://localhost:3000/letter_opener. Otherwise Mastodon opens
# each one in the default browser of this machine.
export REMOTE_DEV=true
# Adds to the log, so that a restart loses nothing of it.
exec "$workdir/start-dev.sh" >> "$out/server.log" 2>&1
