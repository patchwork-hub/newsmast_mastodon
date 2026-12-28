#!/usr/bin/env bash
# The federation checks as CI runs them: starts the two servers, runs the
# checks, proves that they fail without a connection, and stops the servers.
#
#   script/federation/rehearse.sh --host MASTODON --dir DIR --out OUT --logs LOGS [--address IP]
#
# See servers.sh for the environment, DIR and --address. The report goes to
# OUT, and what helps to explain a failure to LOGS.

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
host="" dir="" out="" logs="" address=()
while [ $# -gt 0 ]; do
  [ $# -ge 2 ] || { echo "error: $1 needs a value" >&2; exit 2; }
  case "$1" in
    --host) host="$2" ;;
    --dir) dir="$2" ;;
    --out) out="$2" ;;
    --logs) logs="$2" ;;
    --address) address=(--address "$2") ;;
    *) echo "error: unknown option $1" >&2; exit 2 ;;
  esac
  shift 2
done
if [ -z "$host" ] || [ -z "$dir" ] || [ -z "$out" ] || [ -z "$logs" ]; then sed -n '2,8p' "${BASH_SOURCE[0]}" >&2; exit 2; fi
mkdir -p "$logs"

finish() {
  "$here/servers.sh" stop --dir "$dir" || true
  if [ -d "$dir/logs" ]; then cp -Rp "$dir/logs" "$logs/federation" || true; fi
}
trap finish EXIT

"$here/servers.sh" start --host "$host" --dir "$dir" ${address[@]+"${address[@]}"}
ruby "$here/run_federation_checks.rb" --servers "$dir/servers.json" --out "$out"

# A broken connection also delivers nothing, so then no check may pass.
"$here/servers.sh" cut --dir "$dir"
code=0
ruby "$here/run_federation_checks.rb" --servers "$dir/servers.json" --out "$dir/cut-report" --wait 15 > "$logs/cut.log" || code=$?
if [ "$code" != 1 ] || ! jq -e '.checks | length > 0 and all(.status == "failed")' "$dir/cut-report/federation.json" > /dev/null; then
  echo "::error::A check passed although nothing reached the other server (exit status ${code})"
  exit 1
fi
echo "Without a connection, every check fails."
