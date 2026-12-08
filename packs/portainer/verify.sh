#!/usr/bin/env bash
# Proves the Portainer pack works from the outside: admin signs in with the generated password,
# the local Docker environment is connected, and its containers are listed.
set -uo pipefail
: "${DOMAIN:?}" "${PASSWORD:?}" "${SERVER_IP:?}"
URL="https://portainer.$DOMAIN"
fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }
code() { curl -sS -o /dev/null -w '%{http_code}' --max-time 20 "$@"; }
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT

for _ in $(seq 1 36); do [ "$(code "$URL/")" = 200 ] && break; sleep 5; done
[ "$(code "$URL/")" = 200 ] || fail "$URL/ does not answer 200 over HTTPS"
ok "Portainer answers over HTTPS"

st="$(curl -fsS --max-time 20 "$URL/api/users/admin/check" -o /dev/null -w '%{http_code}')"
[ "$st" = 204 ] || fail "no admin user yet (admin/check HTTP $st): anyone could create one"
ok "the admin user exists (the first-user page can't be claimed)"

auth() { curl -sS --max-time 20 -o "$1" -w '%{http_code}' -H 'Content-Type: application/json' \
  --data "$(python3 -c 'import json,sys; print(json.dumps({"username": sys.argv[1], "password": sys.argv[2]}))' "$2" "$3")" "$URL/api/auth"; }
[ "$(auth "$tmp/bad" admin "wrong-$PASSWORD")" = 200 ] && fail "a wrong password is accepted"
ok "wrong password is rejected"
c="$(auth "$tmp/jwt" admin "$PASSWORD")"
[ "$c" = 200 ] || fail "admin can't sign in (HTTP $c): $(head -c 300 "$tmp/jwt")"
JWT="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["jwt"])' "$tmp/jwt")"
ok "admin signs in"

eps="$(curl -fsS --max-time 20 -H "Authorization: Bearer $JWT" "$URL/api/endpoints")" || fail "can't list environments"
EP="$(printf '%s' "$eps" | python3 -c 'import json,sys; e=[x for x in json.load(sys.stdin) if x.get("Type")==1]; print(e[0]["Id"] if e else "")')"
[ -n "$EP" ] || fail "no local Docker environment: $eps"
ok "the local Docker environment is connected"
cs="$(curl -fsS --max-time 30 -H "Authorization: Bearer $JWT" "$URL/api/endpoints/$EP/docker/containers/json")" || fail "can't list containers"
[[ "$cs" == *portainer* && "$cs" == *caddy* ]] || fail "container list doesn't show this server's containers"
ok "Portainer lists this server's containers"

[ "$(code "$URL/api/endpoints")" = 200 ] && fail "the API answers without a login"
ok "the API requires a login"
echo "all checks passed"
