#!/usr/bin/env bash
# Static website: Caddy serves ./site with automatic HTTPS; File Browser edits the same folder.
set -euo pipefail
. "$(dirname "$0")/../lib/base.sh"
APP=/opt/static-site
HOME_URL="https://www.$DOMAIN"

prepare_server
# File Browser runs as uid 1000 and needs to write the site and its own database.
mkdir -p "$APP/site" "$APP/filebrowser/database" "$APP/filebrowser/config"
# A placeholder page until the customer uploads their own (never overwrite their files).
[ -n "$(ls -A "$APP/site")" ] || cp "$PACK_SRC/index.html" "$APP/site/index.html"
chown -R 1000:1000 "$APP/site" "$APP/filebrowser"
start_apps

log "Configuring"
wait_http http://filebrowser:80/health
# On first start File Browser creates "admin" with a random password printed to its log.
# Set ours instead (the database is locked while File Browser runs, so stop it briefly).
detail "Setting up the admin account"
dc stop filebrowser >/dev/null 2>&1
fb() { dc run --rm --no-deps -T --entrypoint filebrowser filebrowser "$@" --database /database/filebrowser.db; }
users="$(fb users ls)"
if [[ "$users" =~ (^|[[:space:]])admin([[:space:]]|$) ]]; then
  fb users update admin --password "$ADMIN_PW" --perm.admin >/dev/null
else
  fb users add admin "$ADMIN_PW" --perm.admin >/dev/null
fi
fb config set --branding.name "Website files" >/dev/null
dc start filebrowser >/dev/null 2>&1
wait_http http://filebrowser:80/health 120
finish
