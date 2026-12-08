#!/usr/bin/env bash
# Proves the postgres pack works from the outside: PostgreSQL accepts the generated password over
# TLS with a trusted certificate (verify-full), refuses unencrypted and wrong-password logins, can
# create and query a database, and pgAdmin signs in.
set -uo pipefail
: "${DOMAIN:?}" "${PASSWORD:?}" "${SERVER_IP:?}"
PGA="https://pgadmin.$DOMAIN" DB="db.$DOMAIN"
fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }
code() { curl -sS -o /dev/null -w '%{http_code}' --max-time 20 "$@"; }
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
# The system's CA bundle: libpq 16+ understands sslrootcert=system.
pg() { PGCONNECT_TIMEOUT=15 PGPASSWORD="$1" psql "host=$DB port=5432 user=postgres dbname=${3:-postgres} sslmode=$2 sslrootcert=system" -XqtA "${@:4}"; }

for _ in $(seq 1 36); do pg "$PASSWORD" verify-full postgres -c 'select 1' >/dev/null 2>&1 && break; sleep 5; done
v="$(pg "$PASSWORD" verify-full postgres -c 'show server_version' 2>&1)" || fail "can't connect with sslmode=verify-full: $v"
ok "PostgreSQL $v accepts the generated password over TLS with a trusted certificate for $DB"
out="$(PGCONNECT_TIMEOUT=15 PGPASSWORD="$PASSWORD" psql "host=$DB port=5432 user=postgres dbname=postgres sslmode=disable" -XqtA -c 'select 1' 2>&1)" \
  && fail "an unencrypted connection from the internet is accepted"
[[ "$out" == *"no encryption"* ]] || fail "unexpected error for an unencrypted connection: $out"
ok "unencrypted connections are refused by the server"
pg "wrong-$PASSWORD" require postgres -c 'select 1' >/dev/null 2>&1 && fail "a wrong password is accepted"
ok "wrong password is rejected"

name="verify_$RANDOM$RANDOM"
pg "$PASSWORD" verify-full postgres -c "create database $name" >/dev/null || fail "can't create a database"
r="$(pg "$PASSWORD" verify-full "$name" -c "create table t (v text); insert into t values ('hello'); select v from t")" || fail "can't write and read a table"
pg "$PASSWORD" verify-full postgres -c "drop database $name" >/dev/null || fail "can't drop the test database"
[ "$r" = hello ] || fail "read back '$r'"
ok "created a database, wrote and read a table, dropped it"

for _ in $(seq 1 36); do [ "$(code "$PGA/misc/ping")" = 200 ] && break; sleep 5; done
[ "$(code "$PGA/misc/ping")" = 200 ] || fail "pgAdmin doesn't answer over HTTPS"
ok "pgAdmin answers over HTTPS"
pga_login() {   # pga_login PASSWORD -> 0 if signed in
  rm -f "$tmp/jar"
  local page tok
  page="$(curl -fsS --max-time 20 -c "$tmp/jar" -b "$tmp/jar" "$PGA/login")" || return 2
  tok="$(printf '%s' "$page" | python3 -c 'import re,sys; m=re.search(r"\"csrfToken\":\s*\"([^\"]+)\"", sys.stdin.read()); print(m.group(1) if m else "")')"
  [ -n "$tok" ] || return 2
  curl -sS --max-time 30 -c "$tmp/jar" -b "$tmp/jar" -o /dev/null -H "Referer: $PGA/login" \
    --data-urlencode "email=admin@$DOMAIN" --data-urlencode "password=$1" --data-urlencode "csrf_token=$tok" \
    "$PGA/authenticate/login"
  [ "$(code -b "$tmp/jar" "$PGA/browser/")" = 200 ]
}
pga_login "wrong-$PASSWORD" && fail "pgAdmin accepts a wrong password"
ok "pgAdmin rejects a wrong password"
pga_login "$PASSWORD" || fail "admin@$DOMAIN can't sign in to pgAdmin"
ok "admin@$DOMAIN signs in to pgAdmin"
echo "all checks passed"
