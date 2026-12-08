#!/usr/bin/env bash
# Umami website analytics with PostgreSQL, behind Caddy.
set -euo pipefail
. "$(dirname "$0")/../lib/base.sh"
APP=/opt/umami
HOME_URL="https://analytics.$DOMAIN"

prepare_server
start_apps

log "Configuring"
wait_http http://umami:3000/api/heartbeat
# Umami creates admin / "umami" on first start. Replace that well-known password.
login="$(post_json http://umami:3000/api/auth/login '{"username":"admin","password":"umami"}' 2>/dev/null || true)"
if [[ "$login" == *'"token"'* ]]; then
  detail "Setting the admin password"
  token="$(printf '%s' "$login" | sed -E 's/.*"token":"([^"]+)".*/\1/')"
  dc exec -T caddy wget -q -O /dev/null -T 30 --header 'Content-Type: application/json' \
    --header "Authorization: Bearer $token" \
    --post-data "{\"currentPassword\":\"umami\",\"newPassword\":\"$ADMIN_PW\"}" http://umami:3000/api/me/password
fi
finish
