#!/usr/bin/env bash
# Proves the Odoo pack works from the outside: admin@<domain> signs in with the generated
# password, admin/admin and wrong passwords fail, the database manager is hidden, and a contact
# can be created, read and deleted through Odoo's API.
set -uo pipefail
: "${DOMAIN:?}" "${PASSWORD:?}" "${SERVER_IP:?}"
URL="https://odoo.$DOMAIN" DB=odoo
fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }
code() { curl -sS -o /dev/null -w '%{http_code}' --max-time 30 "$@"; }
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
rpc() {   # rpc PATH JSON-params [cookie-jar] -> prints the JSON-RPC response
  curl -sS --max-time 60 -H 'Content-Type: application/json' ${3:+-b "$3" -c "$3"} \
    --data "{\"jsonrpc\":\"2.0\",\"method\":\"call\",\"params\":$2}" "$URL$1"
}
uid() { python3 -c 'import json,sys; r=json.load(sys.stdin).get("result") or {}; print(r.get("uid") or "")'; }
creds() { python3 -c 'import json,sys; print(json.dumps({"db": sys.argv[1], "login": sys.argv[2], "password": sys.argv[3]}))' "$@"; }

for _ in $(seq 1 36); do [ "$(code "$URL/web/login")" = 200 ] && break; sleep 5; done
[ "$(code "$URL/web/login")" = 200 ] || fail "$URL/web/login does not answer 200 over HTTPS"
ok "Odoo answers over HTTPS"

[ -n "$(rpc /web/session/authenticate "$(creds $DB admin admin)" | uid)" ] && fail "the default login admin/admin works"
ok "default login admin/admin is rejected"
[ -n "$(rpc /web/session/authenticate "$(creds $DB "admin@$DOMAIN" "wrong-$PASSWORD")" | uid)" ] && fail "a wrong password is accepted"
ok "wrong password is rejected"
r="$(rpc /web/session/authenticate "$(creds $DB "admin@$DOMAIN" "$PASSWORD")" "$tmp/jar")"
[ -n "$(printf '%s' "$r" | uid)" ] || fail "admin@$DOMAIN can't sign in: ${r:0:300}"
ok "admin@$DOMAIN signs in"

page="$(curl -sS --max-time 30 "$URL/web/database/manager")"
[[ "$page" == *"database manager has been disabled"* || "$page" != *"Create Database"* ]] || fail "the database manager is open to the internet"
ok "the database manager is hidden"

name="Verify $RANDOM$RANDOM"
r="$(rpc /web/dataset/call_kw "{\"model\":\"res.partner\",\"method\":\"create\",\"args\":[{\"name\":\"$name\"}],\"kwargs\":{}}" "$tmp/jar")"
id="$(printf '%s' "$r" | python3 -c 'import json,sys; r=json.load(sys.stdin)["result"]; print(r[0] if isinstance(r, list) else r)' 2>/dev/null)"
[ -n "$id" ] || fail "creating a contact failed: ${r:0:300}"
r="$(rpc /web/dataset/call_kw "{\"model\":\"res.partner\",\"method\":\"read\",\"args\":[[$id],[\"name\"]],\"kwargs\":{}}" "$tmp/jar")"
[[ "$r" == *"$name"* ]] || fail "reading the contact back failed: ${r:0:300}"
r="$(rpc /web/dataset/call_kw "{\"model\":\"res.partner\",\"method\":\"unlink\",\"args\":[[$id]],\"kwargs\":{}}" "$tmp/jar")"
[[ "$r" == *'"result": true'* || "$r" == *'"result":true'* ]] || fail "deleting the contact failed: ${r:0:300}"
ok "created, read and deleted a contact"

r="$(rpc /web/dataset/call_kw '{"model":"res.partner","method":"search_count","args":[[]],"kwargs":{}}')"
[[ "$r" == *'"error"'* ]] || fail "Odoo's API answers without a login"
ok "Odoo's API requires a login"
echo "all checks passed"
