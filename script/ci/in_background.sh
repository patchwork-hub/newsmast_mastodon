#!/usr/bin/env bash
# Runs a command next to the following steps of a CI job:
#
#   script/ci/in_background.sh start DIR COMMAND [ARGUMENT ...]
#   script/ci/in_background.sh wait  DIR SECONDS
#
# `wait` prints what the command wrote and exits with its status. It fails when
# the command is still running after SECONDS, was never started, or was killed.
# DIR must not exist yet. The runner stops what is left when the job ends.

set -euo pipefail

usage() { sed -n '2,9p' "${BASH_SOURCE[0]}" >&2; exit 2; }
[ $# -ge 3 ] || usage
action="$1" dir="$2"
shift 2

case "$action" in
  start)
    if [ -e "$dir" ]; then echo "error: $dir was started before" >&2; exit 2; fi
    mkdir -p "$dir"
    # The status is moved into place, so that `wait` never reads half of it.
    # shellcheck disable=SC2016
    nohup bash -c 'dir="$1"; shift; code=0; "$@" || code=$?; echo "$code" > "$dir/status.new"; mv "$dir/status.new" "$dir/status"' \
      in_background "$dir" "$@" > "$dir/output" 2>&1 < /dev/null &
    echo $! > "$dir/pid"
    ;;
  wait)
    if [ ! -f "$dir/pid" ]; then echo "::error::$dir was never started"; exit 1; fi
    deadline=$((SECONDS + $1)) problem=""
    while [ ! -f "$dir/status" ]; do
      if ! kill -0 "$(cat "$dir/pid")" 2>/dev/null; then
        # It may have finished between the two looks.
        [ -f "$dir/status" ] || problem="ended without an exit status"
        break
      fi
      if [ "$SECONDS" -ge "$deadline" ]; then problem="is still running after $1 seconds"; break; fi
      sleep 1
    done
    cat "$dir/output"
    if [ -n "$problem" ]; then echo "::error::The command in the background $problem"; exit 1; fi
    exit "$(cat "$dir/status")"
    ;;
  *) usage ;;
esac
