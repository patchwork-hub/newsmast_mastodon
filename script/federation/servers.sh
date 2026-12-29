#!/usr/bin/env bash
# Two Mastodons on this machine that can only reach each other: home.test and
# away.test. They share one checkout, and each has its own database, Redis,
# files and keys. nginx gives them HTTPS and logs what one sends to the other.
#
#   script/federation/servers.sh start --host MASTODON --dir DIR [--address IP]
#   script/federation/servers.sh cut   --dir DIR   # away.test refuses every delivery
#   script/federation/servers.sh mend  --dir DIR
#   script/federation/servers.sh stop  --dir DIR
#
# MASTODON has the gem installed. The caller's environment has RAILS_ENV and
# DB_HOST, DB_PORT, DB_USER and DB_PASS, and HOME_REDIS_URL and AWAY_REDIS_URL,
# which must differ. The databases federation_home and federation_away are
# created, and must not exist yet. nginx listens on port 443 and answers this
# machine only. It takes the port on every address, so nothing else may use it
# on any. With --address it takes only that one. On Linux, `--address free`
# picks one where nothing uses the port.
#
# Writes DIR/servers.json for script/federation/run_federation_checks.rb.

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
command="${1:-}"
[ $# -gt 0 ] && shift
host="" dir="" address="127.0.0.1" listen="443"
while [ $# -gt 0 ]; do
  [ $# -ge 2 ] || { echo "error: $1 needs a value" >&2; exit 2; }
  case "$1" in
    --host) host="$2" ;;
    --dir) dir="$2" ;;
    --address) address="$2" listen="$2:443" ;;
    *) echo "error: unknown option $1" >&2; exit 2 ;;
  esac
  shift 2
done
[ -n "$dir" ] || { echo "error: --dir is missing" >&2; exit 2; }

stop() {
  local pid
  for pid in "$dir"/*.pid; do
    [ -f "$pid" ] || continue
    kill "$(cat "$pid")" 2>/dev/null || true
    rm -f "$pid"
  done
}

case "$command" in
  stop) stop; exit 0 ;;
  cut) touch "$dir/cut"; exit 0 ;;
  mend) rm -f "$dir/cut"; exit 0 ;;
  start) ;;
  *) sed -n '2,19p' "${BASH_SOURCE[0]}" >&2; exit 2 ;;
esac

[ -f "$host/config/puma.rb" ] || { echo "error: --host is not a Mastodon checkout" >&2; exit 2; }
: "${RAILS_ENV:?}" "${DB_HOST:?}" "${HOME_REDIS_URL:?}" "${AWAY_REDIS_URL:?}"
[ "$HOME_REDIS_URL" != "$AWAY_REDIS_URL" ] || { echo "error: the servers must not share a Redis" >&2; exit 2; }
if [ -e "$dir/servers.json" ]; then echo "error: $dir was used before" >&2; exit 2; fi
if [ "$address" = free ]; then
  address="$(ruby "$here/free_address.rb")"
  listen="$address:443"
  echo "nginx will listen on $listen"
fi
host="$(cd "$host" && pwd)"
mkdir -p "$dir/logs" "$dir/tmp"
dir="$(cd "$dir" && pwd)"

# A certificate authority that only these processes trust.
(
  cd "$dir"
  openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj "/CN=Federation test" -keyout ca.key -out ca.pem \
    -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign"
  openssl req -newkey rsa:2048 -nodes -subj "/CN=home.test" -keyout server.key -out server.csr
  printf 'subjectAltName=DNS:home.test,DNS:away.test\nbasicConstraints=CA:FALSE\n' > server.ext
  openssl x509 -req -days 2 -in server.csr -CA ca.pem -CAkey ca.key -CAcreateserial -extfile server.ext -out server.pem
) > "$dir/logs/certificates.log" 2>&1 || { cat "$dir/logs/certificates.log" >&2; exit 1; }
printf '%s home.test away.test\n' "$address" > "$dir/hosts"

# DIR/home and DIR/away run a command as that server.
server() {
  local name="$1" port="$2" redis="$3"
  mkdir -p "$dir/files-$name"
  cat > "$dir/$name" <<EOF
#!/usr/bin/env bash
unset DATABASE_URL
export LOCAL_DOMAIN=$name.test LOCAL_HTTPS=true PORT=$port DB_NAME=federation_$name REDIS_URL='$redis'
export PAPERCLIP_ROOT_PATH='$dir/files-$name' SMTP_DELIVERY_METHOD=test ES_ENABLED=false
export SSL_CERT_FILE='$dir/ca.pem' ALLOWED_PRIVATE_ADDRESSES=$address
export FEDERATION_HOSTS='$dir/hosts' RUBYOPT="-r$here/resolve_names.rb \${RUBYOPT:-}"
export SECRET_KEY_BASE=test-only-secret-key-base-of-$name-for-a-server-that-is-thrown-away-afterwards
export ACTIVE_RECORD_ENCRYPTION_PRIMARY_KEY=test-only-primary-key-$name-0000000
export ACTIVE_RECORD_ENCRYPTION_DETERMINISTIC_KEY=test-only-deterministic-key-$name-0
export ACTIVE_RECORD_ENCRYPTION_KEY_DERIVATION_SALT=test-only-derivation-salt-$name-000
export WEB_CONCURRENCY=0 SMOKE_ENVIRONMENT=staging
cd '$host'
exec "\$@"
EOF
  chmod +x "$dir/$name"
}
server home 3101 "$HOME_REDIS_URL"
server away 3102 "$AWAY_REDIS_URL"

proxied() {
  cat <<EOF
  server {
    listen $listen ssl;
    server_name $1.test;
    location /system/ { alias '$dir/files-$1/'; }
    location / {
      proxy_pass http://127.0.0.1:$2;
    }
    location ~ /inbox\$ {
      if (-f '$dir/cut') { return 503; }
      proxy_pass http://127.0.0.1:$2;
    }
  }
EOF
}
# The log has the body of each delivery, so the buffer must hold a whole one.
cat > "$dir/nginx.conf" <<EOF
pid '$dir/nginx.pid';
error_log '$dir/logs/nginx-error.log';
events {}
http {
  log_format delivery escape=json '{"host":"\$host","method":"\$request_method","path":"\$request_uri","status":"\$status","agent":"\$http_user_agent","body":"\$request_body"}';
  access_log '$dir/logs/proxy.jsonl' delivery;
  client_body_buffer_size 2m;
  client_max_body_size 40m;
  client_body_temp_path '$dir/tmp/body';
  proxy_temp_path '$dir/tmp/proxy';
  fastcgi_temp_path '$dir/tmp/fastcgi';
  uwsgi_temp_path '$dir/tmp/uwsgi';
  scgi_temp_path '$dir/tmp/scgi';
  ssl_certificate '$dir/server.pem';
  ssl_certificate_key '$dir/server.key';
  proxy_set_header Host \$host;
  proxy_set_header X-Forwarded-Proto https;
  proxy_set_header X-Forwarded-For \$remote_addr;
  allow 127.0.0.0/8;
  deny all;
$(proxied home 3101)
$(proxied away 3102)
}
EOF

echo "Creating the databases and accounts"
prepare() {
  "$dir/$1" bin/rails db:prepare
  "$dir/$1" bin/rails runner "$here/../staging/smoke_accounts.rb" create "$dir/accounts-$1.json" "$1.test"
}
prepare home > "$dir/logs/prepare-home.log" 2>&1 & first=$!
prepare away > "$dir/logs/prepare-away.log" 2>&1 & second=$!
failed=0
wait "$first" || failed=1
wait "$second" || failed=1
if [ "$failed" = 1 ]; then tail -n 15 "$dir"/logs/prepare-*.log >&2; exit 1; fi

nginx -e "$dir/logs/nginx-error.log" -c "$dir/nginx.conf" || {
  echo "Who uses port 443:" >&2
  { ss -Hltnp 'sport = :443' || lsof -nP -iTCP:443 -sTCP:LISTEN; } >&2 2>/dev/null || true
  exit 1
}
for name in home away; do
  nohup "$dir/$name" bundle exec puma -C config/puma.rb > "$dir/logs/web-$name.log" 2>&1 & echo $! > "$dir/web-$name.pid"
  nohup "$dir/$name" bundle exec sidekiq > "$dir/logs/sidekiq-$name.log" 2>&1 & echo $! > "$dir/sidekiq-$name.pid"
done
for name in home away; do
  ready=0
  for _ in $(seq 60); do
    if curl --fail --silent --max-time 5 --cacert "$dir/ca.pem" --resolve "$name.test:443:$address" "https://$name.test/health" > /dev/null; then ready=1; break; fi
    sleep 2
  done
  if [ "$ready" = 0 ]; then
    echo "error: $name.test did not answer within two minutes" >&2
    tail -n 15 "$dir/logs/web-$name.log" "$dir/logs/nginx-error.log" >&2
    stop
    exit 1
  fi
done

cat > "$dir/servers.json" <<EOF
{
  "home": { "url": "https://home.test", "accounts": "$dir/accounts-home.json", "run": "$dir/home" },
  "away": { "url": "https://away.test", "accounts": "$dir/accounts-away.json", "run": "$dir/away" },
  "address": "$address",
  "certificate": "$dir/ca.pem",
  "log": "$dir/logs/proxy.jsonl"
}
EOF
echo "https://home.test and https://away.test are running"
