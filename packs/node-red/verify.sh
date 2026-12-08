#!/usr/bin/env bash
# Proves the Node-RED pack works from the outside: the editor requires a login, admin signs in
# with the generated password, and a deployed flow serves a public HTTP endpoint.
set -uo pipefail
: "${DOMAIN:?}" "${PASSWORD:?}" "${SERVER_IP:?}"
URL="https://nodered.$DOMAIN"
fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }
code() { curl -sS -o /dev/null -w '%{http_code}' --max-time 30 "$@"; }
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT

for _ in $(seq 1 36); do [ "$(code "$URL/")" = 200 ] && break; sleep 5; done
[ "$(code "$URL/")" = 200 ] || fail "$URL/ does not answer 200 over HTTPS"
ok "the editor answers over HTTPS"

scheme="$(curl -fsS --max-time 20 "$URL/auth/login")" || fail "no /auth/login"
[[ "$scheme" == *credentials* ]] || fail "the editor has no login: $scheme"
[ "$(code "$URL/flows")" = 401 ] || fail "the flows API answers without a login"
ok "the editor and its API require a login"

token() { curl -sS --max-time 60 -o "$1" -w '%{http_code}' --data-urlencode client_id=node-red-admin \
  --data-urlencode grant_type=password --data-urlencode scope='*' --data-urlencode "username=$2" \
  --data-urlencode "password=$3" "$URL/auth/token"; }
[ "$(token "$tmp/bad" admin "wrong-$PASSWORD")" = 200 ] && fail "a wrong password is accepted"
ok "wrong password is rejected"
c="$(token "$tmp/tok" admin "$PASSWORD")"
[ "$c" = 200 ] || fail "admin can't sign in (HTTP $c): $(head -c 300 "$tmp/tok")"
TOK="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["access_token"])' "$tmp/tok")"
ok "admin signs in"

# Main feature: deploy a flow with an HTTP endpoint and call it.
path="verify-$RANDOM$RANDOM"; marker="setupvps verify $(date +%s) $RANDOM"
python3 - "$path" "$marker" > "$tmp/flow.json" <<'PY'
import json, sys
path, marker = sys.argv[1:]
print(json.dumps({"flows": [
  {"id": "vtab", "type": "tab", "label": "verify"},
  {"id": "vin", "type": "http in", "z": "vtab", "url": "/" + path, "method": "get", "wires": [["vfn"]]},
  {"id": "vfn", "type": "change", "z": "vtab", "rules": [{"t": "set", "p": "payload", "pt": "msg", "to": marker, "tot": "str"}], "wires": [["vout"]]},
  {"id": "vout", "type": "http response", "z": "vtab", "statusCode": "", "headers": {}, "wires": []}]}))
PY
c="$(code -X POST -H "Authorization: Bearer $TOK" -H 'Content-Type: application/json' -H 'Node-RED-API-Version: v2' -H 'Node-RED-Deployment-Type: full' --data @"$tmp/flow.json" "$URL/flows")"
[[ "$c" == 20* ]] || fail "deploying a flow returned HTTP $c"
ok "deployed a flow with an HTTP endpoint"
out=""; for _ in 1 2 3 4 5; do out="$(curl -fsS --max-time 20 "$URL/$path")" && [ "$out" = "$marker" ] && break; sleep 2; done
[ "$out" = "$marker" ] || fail "the flow's endpoint $URL/$path didn't answer ($out)"
ok "the flow answers at $URL/$path"
c="$(code -X POST -H "Authorization: Bearer $TOK" -H 'Content-Type: application/json' -H 'Node-RED-API-Version: v2' -H 'Node-RED-Deployment-Type: full' --data '{"flows":[]}' "$URL/flows")"
[[ "$c" == 20* ]] || fail "clearing the test flow returned HTTP $c"
ok "test flow removed"
echo "all checks passed"
