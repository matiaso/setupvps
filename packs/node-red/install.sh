#!/usr/bin/env bash
# Node-RED behind Caddy, with the editor protected by the generated admin password.
set -euo pipefail
. "$(dirname "$0")/../lib/base.sh"
APP=/opt/node-red
HOME_URL="https://nodered.$DOMAIN"

prepare_server
mkdir -p "$APP/data"
[ -f "$APP/data/settings.js" ] || cp "$PACK_SRC/settings.js" "$APP/data/settings.js"
chown -R 1000:1000 "$APP/data"   # Node-RED runs as "node-red" (uid 1000)
# Node-RED stores the admin password as a bcrypt hash; Caddy's image can make one.
docker pull -q caddy:2 >/dev/null
EXTRA_ENV="ADMIN_HASH='$(docker run --rm caddy:2 caddy hash-password --plaintext "$(admin_password)")'"
start_apps

log "Configuring"
wait_http http://node-red:1880/
finish
