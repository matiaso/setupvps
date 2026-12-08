#!/usr/bin/env bash
# Ghost blog with MySQL, behind Caddy. Creates the owner account during install.
set -euo pipefail
. "$(dirname "$0")/../lib/base.sh"
APP=/opt/ghost
HOME_URL="https://blog.$DOMAIN"

prepare_server
mkdir -p "$APP/content" && chown 1000:1000 "$APP/content"   # Ghost runs as "node" (uid 1000)
start_apps

log "Configuring"
# Ghost's first start creates its database tables (a few minutes on a small server).
wait_http http://ghost:2368/ghost/api/admin/site/ 900
# Until an owner exists, anyone could claim the blog: create ours right away. Called from inside
# the Ghost container, with the headers Caddy would add (Ghost wants https and its own origin).
ghost_api() {   # ghost_api METHOD PATH [JSON] -> prints "HTTP-status body"
  dc exec -T -e M="$1" -e P="$2" -e B="${3:-}" -e H="blog.$DOMAIN" ghost node -e '
    const h = {"Host": process.env.H, "X-Forwarded-Proto": "https", "Origin": "https://" + process.env.H, "Content-Type": "application/json"};
    fetch("http://127.0.0.1:2368" + process.env.P, {method: process.env.M, headers: h, body: process.env.B || undefined, redirect: "manual"})
      .then(async r => console.log(r.status, await r.text())).catch(e => { console.log(0, String(e)); });'
}
for _ in $(seq 1 60); do
  status="$(ghost_api GET /ghost/api/admin/authentication/setup/)"
  [[ "$status" == 200* ]] && break; sleep 5
done
if [[ "$status" == *'"status":false'* ]]; then
  detail "Creating the owner account"
  body="$(ADMIN_PW="$ADMIN_PW" DOMAIN="$DOMAIN" python3 -c 'import json, os; print(json.dumps({"setup": [{"name": "Admin", "email": "admin@" + os.environ["DOMAIN"], "password": os.environ["ADMIN_PW"], "blogTitle": "My Blog"}]}))')"
  res="$(ghost_api POST /ghost/api/admin/authentication/setup/ "$body")"
  [[ "$res" == 201* ]] || { echo "could not create the Ghost owner: ${res:0:300}" >&2; exit 1; }
elif [[ "$status" != *'"status":true'* ]]; then
  echo "Ghost didn't answer its setup check: ${status:0:300}" >&2; exit 1
fi
finish
