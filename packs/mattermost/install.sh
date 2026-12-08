#!/usr/bin/env bash
# Mattermost team chat with PostgreSQL, behind Caddy.
set -euo pipefail
. "$(dirname "$0")/../lib/base.sh"
APP=/opt/mattermost
HOME_URL="https://chat.$DOMAIN"

prepare_server
mkdir -p "$APP"/mattermost/{config,data,logs,plugins,client-plugins,bleve-indexes}
chown -R 2000:2000 "$APP/mattermost"   # the image runs as uid 2000
start_apps

log "Configuring"
wait_http http://mattermost:8065/api/v4/system/ping 900
mm() { dc exec -T mattermost mmctl --local "$@"; }
for _ in $(seq 1 30); do mm system status >/dev/null 2>&1 && break; sleep 3; done
users="$(mm user list --all 2>/dev/null || true)"
if [[ "$users" != *admin* ]]; then
  detail "Creating the admin account and your first team"
  mm user create --email "admin@$DOMAIN" --username admin --password "$ADMIN_PW" --system-admin >/dev/null
  mm team create --name team --display-name "My Team" >/dev/null
  mm team users add team admin >/dev/null
fi
finish
