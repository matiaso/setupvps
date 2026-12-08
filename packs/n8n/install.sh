#!/usr/bin/env bash
# n8n workflow automation with PostgreSQL, behind Caddy.
set -euo pipefail
. "$(dirname "$0")/../lib/base.sh"
APP=/opt/n8n
HOME_URL="https://n8n.$DOMAIN"

prepare_server
mkdir -p "$APP/n8n" && chown 1000:1000 "$APP/n8n"   # n8n runs as "node" (uid 1000)
start_apps

log "Configuring"
wait_http http://n8n:5678/healthz
settings="$(get http://n8n:5678/rest/settings)"   # capture first: grep -q + pipefail would SIGPIPE wget
if [[ "$settings" == *'"showSetupOnFirstLoad":true'* ]]; then
  detail "Creating the owner account"
  post_json http://n8n:5678/rest/owner/setup \
    "{\"email\":\"admin@$DOMAIN\",\"firstName\":\"Admin\",\"lastName\":\"User\",\"password\":\"$ADMIN_PW\"}" >/dev/null
fi
finish
