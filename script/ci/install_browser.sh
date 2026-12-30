#!/usr/bin/env bash
# Installs Chromium and the system packages it needs, for the browser tests.
# Run it in the Mastodon checkout, after `yarn install`.
#
# `playwright install --with-deps` runs its own apt-get, which has no time
# limit and took over 8 minutes on a slow mirror. So this asks Playwright which
# packages are missing and installs them with the setup action's script.
# PACKAGE_CACHE is passed on to it.
set -euo pipefail

setup="$(cd "$(dirname "$0")/../../.github/actions/setup" && pwd)"

# Fails when packages are missing, so the report decides instead.
report="$(yarn run playwright install-deps --dry-run chromium)" || true
echo "$report"

if ! grep -q '^All system dependencies are installed\.' <<< "$report"; then
  expected="$(sed -nE 's/^Missing system dependencies \(([0-9]+)\):.*/\1/p' <<< "$report")"
  packages=()
  while IFS= read -r package; do
    packages+=("$package")
  done < <(sed -nE 's/^  ([a-z0-9][a-z0-9.+:-]*)$/\1/p' <<< "$report")

  # Another Playwright version may word its report differently.
  if [ -z "$expected" ] || [ "${#packages[@]}" -ne "$expected" ]; then
    echo "::error::Could not read the missing packages from Playwright's report"
    exit 1
  fi
  "$setup/install_packages.sh" "${packages[@]}"
fi

yarn run playwright install chromium
