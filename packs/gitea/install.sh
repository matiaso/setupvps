#!/usr/bin/env bash
# Gitea (Git hosting, issues, pull requests) + Gitea Actions runner, behind Caddy.
set -euo pipefail
. "$(dirname "$0")/../lib/base.sh"
APP=/opt/gitea
HOME_URL="https://git.$DOMAIN"
FIREWALL="80/tcp 443/tcp 443/udp 2222/tcp"

prepare_server
start_apps

log "Configuring"
wait_http http://gitea:3000/api/healthz
gitea() { dc exec -T -u git gitea gitea "$@"; }
users="$(gitea admin user list --admin 2>/dev/null || true)"
if [[ "$users" != *gitadmin* ]]; then
  detail "Creating the admin account"
  gitea admin user create --admin --username gitadmin --password "$ADMIN_PW" \
    --email "admin@$DOMAIN" --must-change-password=false >/dev/null
fi
if [ ! -s "$APP/runner/.runner" ]; then
  detail "Registering the CI runner"
  token="$(gitea actions generate-runner-token | tail -1 | tr -d '\r')"
  sed -i '/^RUNNER_TOKEN=/d' "$APP/.env" && echo "RUNNER_TOKEN=$token" >> "$APP/.env"
fi
dc --profile ci up -d runner >/dev/null
finish
