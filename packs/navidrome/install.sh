#!/usr/bin/env bash
# Navidrome music server + File Browser for uploading music, behind Caddy.
set -euo pipefail
. "$(dirname "$0")/../lib/base.sh"
APP=/opt/navidrome
HOME_URL="https://music.$DOMAIN"

prepare_server
mkdir -p "$APP"/{navidrome,music,filebrowser} && chown -R 1000:1000 "$APP"/{navidrome,music,filebrowser}
start_apps

log "Configuring"
wait_http http://navidrome:4533/ping
# Navidrome: the first account must be created through this endpoint, and only while none exists.
created="$(post_json http://navidrome:4533/auth/createAdmin "{\"username\":\"admin\",\"password\":\"$ADMIN_PW\"}" 2>/dev/null || true)"
[[ "$created" == *'"isAdmin":true'* ]] && detail "Created the Navidrome admin"
# File Browser keeps users in a bolt database that is locked while it runs: stop, set, start.
wait_http http://filebrowser:80/health
detail "Setting the File Browser admin password"
dc stop filebrowser >/dev/null
dc run --rm -T --entrypoint filebrowser filebrowser users update admin --password "$ADMIN_PW" \
  --database=/database/filebrowser.db >/dev/null 2>&1 || \
dc run --rm -T --entrypoint filebrowser filebrowser users add admin "$ADMIN_PW" --perm.admin \
  --database=/database/filebrowser.db >/dev/null
dc start filebrowser >/dev/null
finish
