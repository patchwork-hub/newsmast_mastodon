#!/usr/bin/env bash
# Installs apt packages for a CI job without waiting on a slow mirror.
#
#   PACKAGE_CACHE=dir install_packages.sh PACKAGE...
#
# The runner's default mirror sometimes serves a few kB/s, which made jobs wait
# up to 30 minutes. So the download has a time limit, and a slow or failed one
# continues from Ubuntu's own mirror. Only the download is ever stopped:
# stopping dpkg halfway would break the runner.
#
# PACKAGE_CACHE (optional) is a directory that keeps the .deb files between
# runs. apt downloads only what is missing from it or has a newer version.
set -euo pipefail

MIRRORS="${APT_MIRRORS:-/etc/apt/apt-mirrors.txt}"
ARCHIVES="${APT_ARCHIVES:-/var/cache/apt/archives}"
CACHE="${PACKAGE_CACHE:-}"

# Seconds for each attempt. The last one is long, so that CI still passes when
# every mirror is slow.
LIMITS=(120 120 600)

shopt -s nullglob

if [ -n "$CACHE" ]; then
  mkdir -p "$CACHE"
  cached=("$CACHE"/*.deb)
  if [ ${#cached[@]} -gt 0 ]; then
    sudo cp "${cached[@]}" "$ARCHIVES/"
  fi
fi

# The single quotes are intended: "$@" belongs to the inner shell.
# shellcheck disable=SC2016
download() {
  local limit="$1"
  shift
  sudo timeout -k 10 "$limit" bash -c '
    apt-get update &&
      apt-get install -y --no-install-recommends --download-only "$@"
  ' download "$@"
}

downloaded=false
for attempt in "${!LIMITS[@]}"; do
  if download "${LIMITS[$attempt]}" "$@"; then
    downloaded=true
    break
  fi
  echo "::warning::Downloading packages failed or took over ${LIMITS[$attempt]}s (attempt $((attempt + 1)) of ${#LIMITS[@]})"
  # The runner image lists its mirrors in this file. Put Ubuntu's first.
  if [ -f "$MIRRORS" ]; then
    printf '%s\tpriority:%s\n' \
      https://archive.ubuntu.com/ubuntu/ 1 \
      https://security.ubuntu.com/ubuntu/ 2 \
      http://azure.archive.ubuntu.com/ubuntu/ 3 | sudo tee "$MIRRORS" >/dev/null
  fi
done

if [ "$downloaded" != true ]; then
  echo "::error::Could not download the packages: $*"
  exit 1
fi

if [ -n "$CACHE" ]; then
  archives=("$ARCHIVES"/*.deb)
  if [ ${#archives[@]} -gt 0 ]; then
    cp "${archives[@]}" "$CACHE/"
  fi
fi

sudo apt-get install -y --no-install-recommends --no-download "$@"
