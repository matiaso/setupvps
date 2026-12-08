#!/usr/bin/env bash
# Proves the vpn-adblock pack works from the outside: both admin pages sign in with the generated
# password, Pi-hole is blocking with a loaded block list, and a new VPN device gets Pi-hole as DNS.
set -uo pipefail
: "${DOMAIN:?}" "${PASSWORD:?}" "${SERVER_IP:?}"
VPN="https://vpn.$DOMAIN" PH="https://adblock.$DOMAIN"
fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }
code() { curl -sS -o /dev/null -w '%{http_code}' --max-time 20 "$@"; }
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
j() { python3 -c "import json,sys; print(json.dumps(dict(zip(sys.argv[1::2], sys.argv[2::2]))))" "$@"; }

for url in "$VPN/" "$PH/admin/"; do
  for _ in $(seq 1 36); do c="$(code "$url")"; [[ "$c" == 200 || "$c" == 30* ]] && break; sleep 5; done
  [[ "$c" == 200 || "$c" == 30* ]] || fail "$url does not answer over HTTPS (HTTP $c)"
  ok "$url answers over HTTPS"
done

# Pi-hole
[ "$(code -H 'Content-Type: application/json' --data "$(j password "wrong-$PASSWORD")" "$PH/api/auth")" = 200 ] && fail "Pi-hole accepts a wrong password"
ok "Pi-hole rejects a wrong password"
c="$(curl -sS --max-time 20 -o "$tmp/auth" -w '%{http_code}' -H 'Content-Type: application/json' --data "$(j password "$PASSWORD")" "$PH/api/auth")"
[ "$c" = 200 ] || fail "Pi-hole sign-in failed (HTTP $c): $(head -c 200 "$tmp/auth")"
SID="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["session"]["sid"])' "$tmp/auth")"
ok "admin signs in to Pi-hole"
[ "$(code "$PH/api/dns/blocking")" = 401 ] || fail "Pi-hole's API answers without a login"
ok "Pi-hole's API requires a login"
b="$(curl -fsS --max-time 20 -H "X-FTL-SID: $SID" "$PH/api/dns/blocking")" || fail "can't read the blocking status"
[[ "$b" == *'"blocking":"enabled"'* ]] || fail "blocking isn't enabled: $b"
s="$(curl -fsS --max-time 20 -H "X-FTL-SID: $SID" "$PH/api/stats/summary")" || fail "can't read Pi-hole stats"
n="$(printf '%s' "$s" | python3 -c 'import json,sys; print(json.load(sys.stdin)["gravity"]["domains_being_blocked"])')"
[ "${n:-0}" -gt 1000 ] || fail "the block list has only ${n:-0} domains"
ok "Pi-hole is blocking $n ad and tracker domains"
q="$(curl -fsS --max-time 20 -H "X-FTL-SID: $SID" "$PH/api/search/doubleclick.net?partial=true&N=5")" || fail "search failed"
[[ "$q" == *doubleclick* ]] || fail "doubleclick isn't on the block list"
ok "a known ad domain (doubleclick) is blocked"
curl -sS --max-time 10 -o /dev/null -X DELETE -H "X-FTL-SID: $SID" "$PH/api/auth"

# wg-easy: a new device's configuration uses Pi-hole as DNS.
[ "$(code -H 'Content-Type: application/json' --data "{\"username\":\"admin\",\"password\":\"wrong-$PASSWORD\",\"remember\":false}" "$VPN/api/auth/password")" = 401 ] || fail "wg-easy doesn't reject a wrong password with 401"
ok "wg-easy rejects a wrong password"
c="$(curl -sS --max-time 20 -c "$tmp/jar" -o "$tmp/s" -w '%{http_code}' -H 'Content-Type: application/json' --data "$(python3 -c 'import json,sys; print(json.dumps({"username": "admin", "password": sys.argv[1], "remember": False}))' "$PASSWORD")" "$VPN/api/auth/password")"
[ "$c" = 200 ] || fail "wg-easy sign-in failed (HTTP $c): $(head -c 200 "$tmp/s")"
[ "$(code "$VPN/api/client")" = 401 ] || fail "wg-easy's API answers without a login"
ok "admin signs in to wg-easy; its API requires a login"
name="verify-$RANDOM"
c="$(curl -sS --max-time 20 -b "$tmp/jar" -o "$tmp/new" -w '%{http_code}' -H 'Content-Type: application/json' --data "{\"name\":\"$name\",\"expiresAt\":null}" "$VPN/api/client")"
[[ "$c" == 20* ]] || fail "creating a VPN device failed (HTTP $c): $(head -c 200 "$tmp/new")"
id="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["clientId"])' "$tmp/new")" || fail "no clientId returned"
conf="$(curl -fsS --max-time 20 -b "$tmp/jar" "$VPN/api/client/$id/configuration")" || fail "can't download the device configuration"
[ -n "${WG_CONF_OUT:-}" ] && { printf '%s\n' "$conf" > "$WG_CONF_OUT"; KEEP_CLIENT=1; }   # for the tunnel test (k8s/nix-lab-wg-test.yaml)
[ -n "${KEEP_CLIENT:-}" ] || curl -sS --max-time 20 -b "$tmp/jar" -o /dev/null -X DELETE "$VPN/api/client/$id"
[[ "$conf" == *"Endpoint = $SERVER_IP:51820"* ]] || fail "device configuration has the wrong endpoint"
grep -qE '^DNS = 10\.53\.0\.53' <<<"$conf" || fail "VPN devices don't use Pi-hole for DNS: $(grep '^DNS' <<<"$conf")"
ok "a new VPN device gets the server endpoint and Pi-hole (10.53.0.53) as DNS"
echo "all checks passed"
