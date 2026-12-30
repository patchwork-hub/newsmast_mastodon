#!/usr/bin/env bash
# Runs the local upgrade checks for a Mastodon version bump in one go: upstream
# intake, drift checks, the gem's own specs, and the gem installed into a real
# Mastodon host at the target tag with its specs run in strict host mode.
# Optionally prepares that host for a local development server, so features
# can be checked by hand, by the Newman suite or in a browser.
#
# Usage:
#   script/upgrade/local_host_check.sh --from 4.7.7 --to 4.7.8 [options]
#   script/upgrade/local_host_check.sh --to 4.7.8 --stop-services
#
# Options:
#   --from VERSION       Mastodon version the host runs now (for the intake diff).
#   --to VERSION         Target Mastodon version. Required.
#   --workdir DIR        Where checkouts, logs and services live.
#                        Default: $NEWSMAST_UPGRADE_DIR/<TO>, or ~/.cache/newsmast-upgrade/<TO>.
#   --upstream-repo URL  Upstream Mastodon. Default: https://github.com/mastodon/mastodon.git
#   --host-repo URL      Host repository to test, if not upstream (e.g. a Patchwork snapshot).
#   --host-ref REF       Host branch, tag or SHA. Default: v<TO>.
#   --services MODE      local (default): start a throwaway PostgreSQL and Redis on
#                        Unix sockets inside the workdir. external: use DB_HOST,
#                        DB_PORT, DB_USER, DB_PASS and REDIS_URL from the environment.
#   --prepare-dev        Also prepare a development database, JS dependencies, an
#                        admin account and access token, and write start-dev.sh.
#   --keep-services      Leave PostgreSQL and Redis running when the script ends
#                        (implied by --prepare-dev).
#   --stop-services      Stop the services of a previous run and exit.
#   --fresh              Recreate the host checkout and databases.
#   --only STEPS         Run only these steps (comma-separated).
#   --skip STEPS         Skip these steps (comma-separated).
#   --list-steps         Print the steps and exit.
#   -h, --help           Show this help.
#
# Writes <workdir>/summary.md and <workdir>/summary.json, and one log per step
# under <workdir>/logs. Exits 0 when every step passed (warnings included), 1
# when a step failed, 2 on bad usage. It never pushes, publishes or touches a
# database it did not create (in local mode); in external mode it uses only
# databases named newsmast_upgrade_*.

set -uo pipefail

GEM_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

# Ruby and initdb need a UTF-8 locale; non-interactive shells often have none.
[ -n "${LANG:-}${LC_ALL:-}" ] || export LANG=en_US.UTF-8

STEPS="preflight fetch intake method-drift override-drift compat-specs gem-specs services host-bundle host-install host-db host-boot host-specs dev-db dev-js dev-admin"

FROM=""
TO=""
WORKDIR=""
UPSTREAM_REPO="https://github.com/mastodon/mastodon.git"
HOST_REPO=""
HOST_REF=""
SERVICES="local"
PREPARE_DEV=0
KEEP_SERVICES=0
STOP_ONLY=0
FRESH=0
ONLY=""
SKIP=""

usage() { sed -n '2,/^$/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }
die() { echo "error: $*" >&2; exit 2; }
# need_value OPTION "$@": the option must be followed by a value.
need_value() {
  [ $# -ge 3 ] && [ -n "$3" ] && [ "${3#--}" = "$3" ] || die "$1 needs a value (see --help)"
}

while [ $# -gt 0 ]; do
  case "$1" in
    --from|--to|--workdir|--upstream-repo|--host-repo|--host-ref|--services|--only|--skip)
      need_value "$1" "$@" ;;
  esac
  case "$1" in
    --from) FROM="$2"; shift 2 ;;
    --to) TO="$2"; shift 2 ;;
    --workdir) WORKDIR="$2"; shift 2 ;;
    --upstream-repo) UPSTREAM_REPO="$2"; shift 2 ;;
    --host-repo) HOST_REPO="$2"; shift 2 ;;
    --host-ref) HOST_REF="$2"; shift 2 ;;
    --services) SERVICES="$2"; shift 2 ;;
    --prepare-dev) PREPARE_DEV=1; KEEP_SERVICES=1; shift ;;
    --keep-services) KEEP_SERVICES=1; shift ;;
    --stop-services) STOP_ONLY=1; shift ;;
    --fresh) FRESH=1; shift ;;
    --only) ONLY=",$2,"; shift 2 ;;
    --skip) SKIP=",$2,"; shift 2 ;;
    --list-steps) echo "$STEPS" | tr ' ' '\n'; exit 0 ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown option: $1 (see --help)" ;;
  esac
done

TO="${TO#v}"
FROM="${FROM#v}"
[ -n "$TO" ] || die "--to is required (see --help)"
case "$SERVICES" in local|external) ;; *) die "--services must be local or external" ;; esac
for step in $(echo "${ONLY}${SKIP}" | tr ',' ' '); do
  case " $STEPS " in *" $step "*) ;; *) die "unknown step: $step (see --list-steps)" ;; esac
done

TO_TAG="v${TO}"
HOST_REF="${HOST_REF:-$TO_TAG}"
WORKDIR="${WORKDIR:-${NEWSMAST_UPGRADE_DIR:-$HOME/.cache/newsmast-upgrade}/$TO}"
mkdir -p "$WORKDIR" || die "cannot create $WORKDIR"
WORKDIR="$(cd "$WORKDIR" && pwd)"
PRISTINE="$WORKDIR/pristine"
HOST="$WORKDIR/host"
LOGS="$WORKDIR/logs"
RESULTS="$WORKDIR/results.tsv"
SAFE_TO="$(echo "$TO" | tr -c '0-9a-zA-Z\n' '_')"
DB_BASENAME="newsmast_upgrade_${SAFE_TO}"
# Unix socket paths are limited to about 100 bytes, so the sockets live in a
# short directory rather than in the workdir. It is named after the user and
# workdir, so separate workdirs never share (or stop) each other's services.
SOCKET_DIR="${TMPDIR:-/tmp}"
SOCKET_DIR="${SOCKET_DIR%/}/nmup-$(printf '%s:%s' "$(id -u)" "$WORKDIR" | shasum -a 256 | cut -c1-12)"

# Rails lets a database URL override the DB_* settings this script relies on,
# which could point migrations or --fresh at a database it did not create.
for var in $(env | sed -n 's/^\([A-Z_]*DATABASE_URL\)=.*/\1/p'); do
  die "$var is set; unset it so this script only uses its own ${DB_BASENAME}_* databases"
done
PGDATA_DIR="$WORKDIR/services/postgres"
BREW_ICU=""
if command -v brew > /dev/null 2>&1; then
  # opt/icu4c links to the installed version; `brew --prefix icu4c` can name a
  # newer one that isn't installed.
  BREW_ICU="$(brew --prefix)/opt/icu4c"
  [ -d "$BREW_ICU/lib/pkgconfig" ] || BREW_ICU="$(brew --prefix icu4c 2>/dev/null)"
  [ -d "$BREW_ICU/lib/pkgconfig" ] || BREW_ICU=""
fi

# --- Output and bookkeeping -------------------------------------------------

if [ -t 1 ]; then
  C_RED=$'\033[31m'; C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'; C_DIM=$'\033[2m'; C_OFF=$'\033[0m'
else
  C_RED=""; C_GREEN=""; C_YELLOW=""; C_DIM=""; C_OFF=""
fi

wanted() {
  local step="$1"
  if [ -n "$ONLY" ]; then case "$ONLY" in *",$step,"*) ;; *) return 1 ;; esac; fi
  case "$SKIP" in *",$step,"*) return 1 ;; esac
  case "$step" in dev-*) [ "$PREPARE_DEV" = 1 ] || return 1 ;; esac
  return 0
}

record() { # step status seconds detail
  printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" >> "$RESULTS"
  local colour="$C_GREEN"
  case "$2" in FAIL) colour="$C_RED" ;; WARN|SKIP) colour="$C_YELLOW" ;; esac
  printf '%s%-5s%s %-15s %s%s%s\n' "$colour" "$2" "$C_OFF" "$1" "$C_DIM" "$4" "$C_OFF"
}

progress() { [ -t 1 ] && printf '%s....  %-15s%s\r' "$C_DIM" "$1" "$C_OFF"; }

status_of() { awk -F'\t' -v s="$1" '$1 == s { r = $2 } END { print r }' "$RESULTS"; }

# Records SKIP and returns 1 unless every named step passed (or warned). A
# step left out with --only/--skip counts as done by an earlier run.
needs() {
  local step="$1"; shift
  local dep st
  for dep in "$@"; do
    wanted "$dep" || continue
    st="$(status_of "$dep")"
    case "$st" in PASS|WARN) ;; *) record "$step" SKIP 0 "needs $dep (${st:-not run})"; return 1 ;; esac
  done
  return 0
}

# run_step STEP DETAIL COMMAND...: runs COMMAND with its output in logs/STEP.log.
run_step() {
  local step="$1" detail="$2"; shift 2
  local log="$LOGS/$step.log" start=$SECONDS code
  progress "$step"
  "$@" > "$log" 2>&1 < /dev/null
  code=$?
  if [ $code -eq 0 ]; then
    record "$step" PASS $((SECONDS - start)) "$detail"
  else
    record "$step" FAIL $((SECONDS - start)) "exit $code, see logs/$step.log"
    tail -n 25 "$log" | sed 's/^/      /'
  fi
  return $code
}

# rspec_step STEP DIR [ENV=VALUE...] -- [RSPEC ARGS...]: also fails when no
# example ran or every example was pending, and warns about pending examples.
rspec_step() {
  local step="$1" dir="$2"; shift 2
  local envs=()
  while [ $# -gt 0 ] && [ "$1" != "--" ]; do envs+=("$1"); shift; done
  [ "${1:-}" = "--" ] && shift
  local log="$LOGS/$step.log" json="$LOGS/$step.json" start=$SECONDS code counts
  rm -f "$json"
  progress "$step"
  (cd "$dir" && env ${envs[@]+"${envs[@]}"} bundle exec rspec --format progress --format json --out "$json" "$@") > "$log" 2>&1 < /dev/null
  code=$?
  counts="$(ruby -rjson -e '
    s = JSON.parse(File.read(ARGV[0]))["summary"] rescue (print "none"; exit)
    print [s["example_count"], s["failure_count"], s["pending_count"], s["errors_outside_of_examples_count"]].join(" ")
  ' "$json" 2>/dev/null)"
  if [ "$counts" = "none" ] || [ -z "$counts" ]; then
    record "$step" FAIL $((SECONDS - start)) "rspec exit $code, no results; see logs/$step.log"
    tail -n 25 "$log" | sed 's/^/      /'
    return 1
  fi
  set -- $counts
  local detail="$1 examples, $2 failures, $3 pending, $4 load errors"
  if [ $code -ne 0 ] || [ "$2" -gt 0 ] || [ "$4" -gt 0 ]; then
    record "$step" FAIL $((SECONDS - start)) "$detail; see logs/$step.log"
    grep -E '^rspec \./' "$log" | head -n 20 | sed 's/^/      /'
    return 1
  elif [ "$1" -eq 0 ] || [ "$1" -eq "$3" ]; then
    record "$step" FAIL $((SECONDS - start)) "$detail: nothing was actually tested"
    return 1
  elif [ "$3" -gt 0 ]; then
    record "$step" WARN $((SECONDS - start)) "$detail"
  else
    record "$step" PASS $((SECONDS - start)) "$detail"
  fi
  return 0
}

# --- Environment ------------------------------------------------------------

host_ruby_version() { cat "$HOST/.ruby-version" 2>/dev/null || cat "$PRISTINE/.ruby-version" 2>/dev/null; }

# use_rbenv_ruby VERSION: rbenv puts the bin directory of the Ruby it starts
# ahead of its shims, and bin/upgrade is started that way. That Ruby would win
# over RBENV_VERSION, so those directories are taken off PATH first.
use_rbenv_ruby() {
  local root
  root="$(rbenv root)"
  PATH="$(printf '%s\n' "$PATH" | tr ':' '\n' | grep -v "^$root/versions/[^/]*/bin$" | paste -sd: -)"
  export PATH RBENV_VERSION="$1"
}

# Says what is wrong when the Ruby the host needs isn't the one it gets.
host_ruby_problem() {
  local want have
  want="$(host_ruby_version)"
  [ -n "$want" ] || return 0
  have="$(cd "$WORKDIR" && host_env && ruby -e 'print RUBY_VERSION' 2> /dev/null)"
  [ "$want" = "$have" ] || echo "The host needs Ruby $want but ${have:-none} is active. Install it (for example: rbenv install $want) and run again."
}

# Ruby, Bundler and service settings for commands that load the host app.
host_env() {
  local version
  version="$(host_ruby_version)"
  if [ -n "$version" ] && command -v rbenv > /dev/null 2>&1; then use_rbenv_ruby "$version"; fi
  export BUNDLE_GEMFILE="$HOST/Gemfile"
  export BUNDLE_FROZEN=false BUNDLE_DEPLOYMENT=false BUNDLE_WITHOUT=production
  # bin/upgrade passes the port of the run's own search node once it has
  # checked its identity; without one, search stays off.
  if [ -n "${NEWSMAST_UPGRADE_ES_PORT:-}" ]; then
    export ES_ENABLED=true ES_HOST=127.0.0.1 ES_PORT="$NEWSMAST_UPGRADE_ES_PORT"
  else
    export ES_ENABLED=false
  fi
  export DB_NAME="$DB_BASENAME"
  # Use the Yarn the host pins (packageManager), not a yarnPath from a
  # ~/.yarnrc.yml above the workdir.
  export YARN_IGNORE_PATH=1
  # Homebrew's ICU is keg-only, so charlock_holmes can't find it on its own.
  if [ -n "$BREW_ICU" ]; then
    export PKG_CONFIG_PATH="$BREW_ICU/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
    export BUNDLE_BUILD__CHARLOCK_HOLMES="${BUNDLE_BUILD__CHARLOCK_HOLMES:---with-icu-dir=$BREW_ICU --with-cxxflags=-std=c++17}"
  fi
  if [ "$SERVICES" = local ]; then
    export DB_HOST="$SOCKET_DIR" DB_PORT=5432 DB_USER=postgres DB_PASS=""
    export REDIS_URL="unix://$SOCKET_DIR/redis.sock"
  fi
}

in_host() { (cd "$HOST" && host_env && "$@"); }
in_host_test() { (cd "$HOST" && host_env && export RAILS_ENV=test && "$@"); }
in_host_dev() { (cd "$HOST" && host_env && export RAILS_ENV=development DB_NAME="${DB_BASENAME}_development" && "$@"); }

# write_private FILE: writes stdin to FILE, readable only by its owner from the
# moment it exists, and replaces FILE only once the content is complete.
write_private() {
  local tmp
  tmp="$(umask 077 && mktemp "$1.XXXXXX")" || return 1
  if cat > "$tmp" && mv -f "$tmp" "$1"; then return 0; fi
  rm -f "$tmp"
  return 1
}

# env.sh can hold DB_PASS and an authenticated REDIS_URL, so it is private.
write_env_file() {
  host_env
  {
    echo "# Generated by script/upgrade/local_host_check.sh. Source it before working in $HOST."
    echo "unset DATABASE_URL PRIMARY_DATABASE_URL REPLICA_DATABASE_URL  # would override DB_*"
    echo "export MASTODON_ROOT=$(printf '%q' "$HOST")"
    [ -n "${RBENV_VERSION:-}" ] && echo "export RBENV_VERSION=$(printf '%q' "$RBENV_VERSION")"
    echo "export ES_ENABLED=false YARN_IGNORE_PATH=1 COREPACK_ENABLE_DOWNLOAD_PROMPT=0"
    echo "export BUNDLE_WITHOUT=production  # as installed by the host-bundle step"
    echo "export DB_NAME=$(printf '%q' "${DB_BASENAME}_development")"
    echo "export DB_HOST=$(printf '%q' "${DB_HOST:-}") DB_PORT=$(printf '%q' "${DB_PORT:-}") DB_USER=$(printf '%q' "${DB_USER:-}") DB_PASS=$(printf '%q' "${DB_PASS:-}")"
    echo "export REDIS_URL=$(printf '%q' "${REDIS_URL:-}")"
  } | write_private "$WORKDIR/env.sh"
}

# --- Services ---------------------------------------------------------------

services_running() {
  [ -S "$SOCKET_DIR/.s.PGSQL.5432" ] && pg_ctl -D "$PGDATA_DIR" status > /dev/null 2>&1 &&
    redis-cli -s "$SOCKET_DIR/redis.sock" ping > /dev/null 2>&1
}

start_services() {
  mkdir -p "$SOCKET_DIR" "$WORKDIR/services" && chmod 700 "$SOCKET_DIR" || return 1
  if [ ! -f "$PGDATA_DIR/PG_VERSION" ]; then
    initdb -D "$PGDATA_DIR" -U postgres -A trust -E UTF8 --locale=C --no-instructions || return 1
  fi
  if ! pg_ctl -D "$PGDATA_DIR" status > /dev/null 2>&1; then
    pg_ctl -D "$PGDATA_DIR" -l "$WORKDIR/services/postgres.log" -w \
      -o "-k $SOCKET_DIR -c listen_addresses='' -p 5432" start || return 1
  fi
  if ! redis-cli -s "$SOCKET_DIR/redis.sock" ping > /dev/null 2>&1; then
    redis-server --port 0 --unixsocket "$SOCKET_DIR/redis.sock" --unixsocketperm 700 \
      --daemonize yes --pidfile "$SOCKET_DIR/redis.pid" --dir "$WORKDIR/services" \
      --logfile "$WORKDIR/services/redis.log" --save "" --appendonly no || return 1
    local i
    for i in 1 2 3 4 5 6 7 8 9 10; do
      redis-cli -s "$SOCKET_DIR/redis.sock" ping > /dev/null 2>&1 && break
      sleep 0.5
    done
  fi
  services_running
}

stop_services() {
  [ "$SERVICES" = local ] || return 0
  redis-cli -s "$SOCKET_DIR/redis.sock" shutdown nosave > /dev/null 2>&1 || true
  if [ -f "$PGDATA_DIR/PG_VERSION" ]; then pg_ctl -D "$PGDATA_DIR" -m fast -w stop > /dev/null 2>&1 || true; fi
}

check_external_services() {
  local missing=""
  for var in DB_HOST DB_USER REDIS_URL; do
    [ -n "${!var:-}" ] || missing="$missing $var"
  done
  [ -z "$missing" ] || { echo "Set$missing for --services external"; return 1; }
  echo "Using DB_HOST=$DB_HOST DB_PORT=${DB_PORT:-5432} DB_USER=$DB_USER, databases ${DB_BASENAME}_*"
  pg_isready -h "$DB_HOST" -p "${DB_PORT:-5432}" && redis-cli -u "$REDIS_URL" ping
}

if [ "$STOP_ONLY" = 1 ]; then
  stop_services
  echo "Stopped the services in $WORKDIR/services."
  exit 0
fi

# --- Steps ------------------------------------------------------------------

step_preflight() {
  local ok=0 tool
  for tool in git ruby bundle; do
    command -v "$tool" > /dev/null 2>&1 || { echo "missing: $tool"; ok=1; }
  done
  if [ "$SERVICES" = local ]; then
    for tool in initdb pg_ctl redis-server redis-cli; do
      command -v "$tool" > /dev/null 2>&1 || { echo "missing: $tool (install PostgreSQL and Redis, or use --services external)"; ok=1; }
    done
  fi
  local target
  target="$(ruby -e 'print Gem::Specification.load(ARGV[0]).metadata["mastodon_version_requirement"]' "$GEM_ROOT/newsmast_mastodon.gemspec")"
  echo "gemspec mastodon_version_requirement: $target"
  echo "gem VERSION: $(ruby -I"$GEM_ROOT/lib" -rnewsmast_mastodon/version -e 'print NewsmastMastodon::VERSION' 2>/dev/null)"
  echo "gem branch: $(git -C "$GEM_ROOT" rev-parse --abbrev-ref HEAD) at $(git -C "$GEM_ROOT" rev-parse --short HEAD)"
  [ -z "$(git -C "$GEM_ROOT" status --porcelain)" ] || echo "note: the gem checkout has uncommitted changes; they are what gets tested"
  if [ "$target" != "$TO" ]; then
    echo "note: the gemspec still targets $target, not $TO; compat-specs and the host boot check will flag it until Phase C is done"
  fi
  # Known once the host has been fetched: better here than after the gem's specs.
  local problem
  problem="$(host_ruby_problem)"
  if [ -n "$problem" ]; then echo "$problem"; ok=1; fi
  return $ok
}

step_fetch() {
  if [ ! -d "$PRISTINE/.git" ]; then
    git clone --filter=blob:none --no-checkout "$UPSTREAM_REPO" "$PRISTINE" || return 1
  else
    git -C "$PRISTINE" fetch --tags --force origin || return 1
  fi
  git -C "$PRISTINE" rev-parse --verify --quiet "${TO_TAG}^{commit}" > /dev/null ||
    { echo "$TO_TAG is not a tag of $UPSTREAM_REPO"; return 1; }
  # The pristine checkout stays at the upstream tag: the drift checks compare against it.
  git -C "$PRISTINE" checkout --detach --force -q "$TO_TAG" || return 1
  git -C "$PRISTINE" clean -fdxq

  local ref="$HOST_REF"
  if [ -n "$HOST_REPO" ]; then
    git -C "$PRISTINE" remote remove host > /dev/null 2>&1
    git -C "$PRISTINE" remote add host "$HOST_REPO" || return 1
    git -C "$PRISTINE" fetch host "+refs/heads/*:refs/remotes/host/*" --tags || return 1
    git -C "$PRISTINE" rev-parse --verify --quiet "host/$ref^{commit}" > /dev/null && ref="host/$ref"
  fi
  git -C "$PRISTINE" rev-parse --verify --quiet "${ref}^{commit}" > /dev/null || { echo "unknown host ref: $ref"; return 1; }

  if [ "$FRESH" = 1 ] && [ -d "$HOST" ]; then
    git -C "$PRISTINE" worktree remove --force "$HOST" || return 1
  fi
  if [ ! -e "$HOST/.git" ]; then
    git -C "$PRISTINE" worktree prune
    git -C "$PRISTINE" worktree add --detach "$HOST" "$ref" || return 1
  else
    # Discard the previous run's generated changes and start again from the ref.
    git -C "$HOST" checkout --detach --force -q "$ref" && git -C "$HOST" reset --hard -q &&
      git -C "$HOST" clean -fdq -e node_modules -e vendor/bundle || return 1
  fi
  echo "pristine: $(git -C "$PRISTINE" rev-parse HEAD) ($TO_TAG)"
  echo "host:     $(git -C "$HOST" rev-parse HEAD) ($ref)"
  grep -q "$TO" <(cd "$HOST" && ruby -e 'load "lib/mastodon/version.rb"; print Mastodon::Version.to_s' 2>/dev/null) ||
    echo "note: host lib/mastodon/version.rb does not report $TO"
}

step_intake() {
  ruby "$GEM_ROOT/script/upgrade/intake.rb" "$PRISTINE" "$FROM" "$TO" > "$WORKDIR/intake.md" && cat "$WORKDIR/intake.md"
}

step_services() {
  if [ "$SERVICES" = local ]; then
    if [ "$FRESH" = 1 ]; then stop_services; rm -rf "$PGDATA_DIR"; fi
    start_services
  else
    check_external_services
  fi
}

step_host_bundle() {
  local problem
  problem="$(host_ruby_problem)"
  if [ -n "$problem" ]; then echo "$problem"; return 1; fi
  ruby "$GEM_ROOT/script/ci/use_local_gem_in_host.rb" "$HOST" "$GEM_ROOT" || return 1
  in_host bundle install --jobs 4
}

step_host_db() {
  if [ "$FRESH" = 1 ]; then in_host_test bin/rails db:drop || true; fi
  in_host_test bin/rails db:prepare || return 1
  in_host_test bin/rails newsmast_mastodon:repair_migrations || return 1
  local status
  status="$(in_host_test bin/rails db:migrate:status)" || return 1
  if grep -E '^\s*down\s' <<< "$status"; then
    echo "Migrations are pending after newsmast_mastodon:repair_migrations"
    return 1
  fi
}

step_host_boot() {
  local out
  out="$(in_host_test bin/rails runner 'puts "mastodon=#{Mastodon::Version}"; puts "gem=#{NewsmastMastodon::VERSION}"; puts "gem_path=#{Gem.loaded_specs["newsmast_mastodon"]&.full_gem_path}"')" || { echo "$out"; return 1; }
  echo "$out"
  # Exact matches: 4.7.80 is not 4.7.8. Build metadata (4.7.8+name) is allowed.
  local version
  version="$(sed -n 's/^mastodon=//p' <<< "$out")"
  case "$version" in
    "$TO"|"$TO+"*) ;;
    *) echo "host boots as Mastodon '$version', not $TO"; return 1 ;;
  esac
  grep -qxF "gem_path=$GEM_ROOT" <<< "$out" || { echo "host did not load the gem from $GEM_ROOT"; return 1; }
}

step_dev_db() {
  if [ "$FRESH" = 1 ]; then in_host_dev bin/rails db:drop || true; fi
  in_host_dev bin/rails db:prepare && in_host_dev bin/rails newsmast_mastodon:repair_migrations
}

step_dev_js() {
  if [ -s "${NVM_DIR:-$HOME/.nvm}/nvm.sh" ]; then
    # shellcheck disable=SC1091
    # In this shell, not a subshell, so the selected Node stays on PATH.
    . "${NVM_DIR:-$HOME/.nvm}/nvm.sh" && nvm install "$(cat "$HOST/.nvmrc")" > /dev/null && nvm use "$(cat "$HOST/.nvmrc")"
  fi
  local want have
  want="$(cut -d. -f1 < "$HOST/.nvmrc")"
  have="$(node -p 'process.versions.node.split(".")[0]' 2>/dev/null)"
  [ "$want" = "$have" ] || { echo "The host needs Node $want (.nvmrc) but ${have:-none} is active."; return 1; }
  # Without this, Corepack asks before downloading the Yarn version the host pins.
  export COREPACK_ENABLE_DOWNLOAD_PROMPT=0 YARN_IGNORE_PATH=1
  (cd "$HOST" && corepack enable > /dev/null 2>&1; yarn install --immutable)
}

step_dev_admin() {
  local creds="$WORKDIR/dev-credentials.env" out
  # The output holds a password and a token: keep it in memory, never in the
  # step log, and write only a private file.
  out="$(in_host_dev bin/rails runner '
    username = "upgrade_admin"
    user = User.joins(:account).find_by(accounts: { username: username, domain: nil })
    password = SecureRandom.base58(24)
    unless user
      account = Account.new(username: username)
      user = User.new(email: "#{username}@localhost.test", account: account, agreement: true,
                      role: UserRole.find_by(name: "Owner"), bypass_registration_checks: true)
    end
    user.password = password
    user.confirmed_at ||= Time.now.utc
    user.save!
    # After saving: Mastodon decides about a new user itself, from the
    # registration mode, and an admin who waits for approval can do nothing.
    user.update!(approved: true)
    raise "The admin account cannot be used" unless user.functional?
    app = Doorkeeper::Application.find_or_create_by!(name: "newsmast upgrade check") do |a|
      a.redirect_uri = "urn:ietf:wg:oauth:2.0:oob"
      a.scopes = "read write follow push admin:read admin:write"
    end
    token = Doorkeeper::AccessToken.create!(application: app, resource_owner_id: user.id,
                                            scopes: app.scopes.to_s)
    puts "UPGRADE_ADMIN_EMAIL=#{user.email}"
    puts "UPGRADE_ADMIN_PASSWORD=#{password}"
    puts "ACCESS_TOKEN=#{token.token}"
  ')" || { grep -vE '^(UPGRADE_ADMIN_PASSWORD|ACCESS_TOKEN)=' <<< "$out"; return 1; }
  grep -E '^(UPGRADE_ADMIN_|ACCESS_TOKEN=)' <<< "$out" | write_private "$creds" || return 1
  echo "Local test credentials written to $creds"
}

write_start_dev() {
  cat > "$WORKDIR/start-dev.sh" <<EOF
#!/usr/bin/env bash
# Generated by script/upgrade/local_host_check.sh: starts the upgraded host on
# http://localhost:3000 with this gem loaded from $GEM_ROOT.
set -uo pipefail
# The saved settings first: --services external needs DB_HOST, DB_USER and
# REDIS_URL, and the services step rewrites env.sh from them.
. "$WORKDIR/env.sh"
# Start only on the services result: other steps may have failed, and the
# host should still start so they can be investigated.
"$GEM_ROOT/script/upgrade/local_host_check.sh" --to "$TO" --workdir "$WORKDIR" --services "$SERVICES" --keep-services --only services > /dev/null
if ! grep -qE \$'^services\tPASS\t' "$WORKDIR/results.tsv"; then
  echo "PostgreSQL or Redis did not start; see $WORKDIR/logs/services.log" >&2
  exit 1
fi
. "$WORKDIR/env.sh"
set -e
cd "$HOST"
if [ -s "\${NVM_DIR:-\$HOME/.nvm}/nvm.sh" ]; then . "\${NVM_DIR:-\$HOME/.nvm}/nvm.sh"; nvm use > /dev/null; fi
exec bin/dev
EOF
  chmod +x "$WORKDIR/start-dev.sh"
}

write_summary() {
  ruby -rjson -e '
    rows = File.readlines(ARGV[0], chomp: true).map { |line| line.split("\t", 4) }
    meta = Hash[ARGV[1..].map { |kv| kv.split("=", 2) }]
    order = meta.delete("steps").split
    # The latest result of each step, in run order.
    final = rows.each_with_object({}) { |row, h| h[row[0]] = row }.values
                .sort_by { |row| order.index(row[0]) || order.size }
    verdict = if final.any? { |r| r[1] == "FAIL" } then "FAIL"
              elsif final.any? { |r| %w[WARN SKIP].include?(r[1]) } then "WARN"
              else "PASS" end
    File.write(File.join(meta["workdir"], "summary.json"), JSON.pretty_generate(
      meta.merge("verdict" => verdict,
                 "steps" => final.map { |s, st, sec, d| { "step" => s, "status" => st, "seconds" => sec.to_i, "detail" => d } })) + "\n")
    md = +"# Local upgrade check: Mastodon #{meta["from"]} to #{meta["to"]}\n\n"
    md << "**Verdict: #{verdict}**\n\n"
    %w[generated gem_commit host_ref host_commit workdir].each { |k| md << "- #{k}: `#{meta[k]}`\n" }
    md << "\n| Step | Status | Time | Detail |\n| --- | --- | --- | --- |\n"
    final.each { |s, st, sec, d| md << "| #{s} | #{st} | #{sec}s | #{d.to_s.gsub("|", "\\|")} |\n" }
    md << "\nPending examples are reported as WARN and must be reviewed; a run where every example is pending is a FAIL.\n"
    File.write(File.join(meta["workdir"], "summary.md"), md)
    print verdict
  ' "$RESULTS" "steps=$STEPS" "from=${FROM:-?}" "to=$TO" "workdir=$WORKDIR" \
    "generated=$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    "gem_commit=$(git -C "$GEM_ROOT" rev-parse HEAD)$( [ -n "$(git -C "$GEM_ROOT" status --porcelain)" ] && echo ' (+ uncommitted changes)')" \
    "host_ref=${HOST_REPO:+$HOST_REPO }$HOST_REF" \
    "host_commit=$(git -C "$HOST" rev-parse HEAD 2>/dev/null || echo none)"
}

# --- Run --------------------------------------------------------------------

mkdir -p "$LOGS"
# Keep earlier results for the steps this run leaves out, so a re-run with
# --only updates the summary instead of replacing it.
touch "$RESULTS"
rerun=""
for step in $STEPS; do wanted "$step" && rerun="$rerun $step"; done
awk -F'\t' -v rerun="$rerun " 'index(rerun, " " $1 " ") == 0' "$RESULTS" > "$RESULTS.tmp" && mv "$RESULTS.tmp" "$RESULTS"
trap '[ "$KEEP_SERVICES" = 1 ] || stop_services' EXIT
echo "Workdir: $WORKDIR"

wanted preflight && run_step preflight "tools, gem version and target" step_preflight

if wanted fetch; then run_step fetch "pristine $TO_TAG and host $HOST_REF" step_fetch; fi

if wanted intake; then
  if [ -z "$FROM" ]; then record intake SKIP 0 "pass --from to diff the upstream range"
  elif needs intake fetch; then run_step intake "written to intake.md" step_intake; fi
fi

if wanted method-drift && needs method-drift fetch; then
  run_step method-drift "replaced methods vs $TO_TAG" "$GEM_ROOT/bin/check-method-drift" "$PRISTINE"
fi
if wanted override-drift && needs override-drift fetch; then
  run_step override-drift "installed overrides vs $TO_TAG" "$GEM_ROOT/bin/check-override-drift" "$PRISTINE"
fi

wanted compat-specs && rspec_step compat-specs "$GEM_ROOT" -- spec/compatibility
wanted gem-specs && rspec_step gem-specs "$GEM_ROOT" BUNDLE_GEMFILE="$GEM_ROOT/Gemfile" MASTODON_ROOT= --

if wanted services; then run_step services "$SERVICES PostgreSQL and Redis" step_services; fi

if wanted host-bundle && needs host-bundle fetch services; then
  run_step host-bundle "host Gemfile uses path: $GEM_ROOT" step_host_bundle
fi
if wanted host-install && needs host-install host-bundle; then
  run_step host-install "newsmast_mastodon:install" in_host_test bin/rails newsmast_mastodon:install
fi
if wanted host-db && needs host-db host-install; then
  run_step host-db "${DB_BASENAME}_test prepared, gem migrations re-run" step_host_db
fi
if wanted host-boot && needs host-boot host-db; then
  run_step host-boot "boots as $TO with the local gem" step_host_boot
fi
if wanted host-specs && needs host-specs host-db; then
  # The boot identity lets bin/upgrade check the run with script/ci/check_spec_results.rb.
  rm -f "$LOGS/host-specs.identity.json"
  (host_env; rspec_step host-specs "$GEM_ROOT" MASTODON_ROOT="$HOST" NEWSMAST_STRICT_HOST_BOOT=1 RAILS_ENV=test DB_NAME="$DB_BASENAME" \
    NEWSMAST_SPEC_IDENTITY_PATH="$LOGS/host-specs.identity.json" --)
  # The subshell kept host_env out of the steps above; its result is in results.tsv.
fi

if wanted dev-db && needs dev-db host-install; then run_step dev-db "${DB_BASENAME}_development" step_dev_db; fi
if wanted dev-js && needs dev-js host-install; then run_step dev-js "yarn install in the host" step_dev_js; fi
if wanted dev-admin && needs dev-admin dev-db; then run_step dev-admin "admin + access token in dev-credentials.env" step_dev_admin; fi

if [ -d "$HOST" ]; then (write_env_file); fi
if [ "$PREPARE_DEV" = 1 ]; then write_start_dev; fi

verdict="$(write_summary)"
[ -n "$verdict" ] || { echo "error: could not write the summary" >&2; verdict=FAIL; }
echo
echo "Verdict: $verdict   (summary: $WORKDIR/summary.md)"
if [ "$PREPARE_DEV" = 1 ] && ! grep -qE $'^dev-[a-z]+\t(FAIL|SKIP)\t' "$RESULTS"; then
  echo "Start the host: $WORKDIR/start-dev.sh   (credentials: $WORKDIR/dev-credentials.env)"
fi
if [ "$KEEP_SERVICES" = 1 ] && [ "$SERVICES" = local ]; then
  echo "Services left running; stop them with: $0 --to $TO --workdir $WORKDIR --stop-services"
fi
[ "$verdict" != FAIL ]
