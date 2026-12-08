#!/usr/bin/env bash
# Portainer CE (Docker dashboard) behind Caddy, managing this server's Docker.
set -euo pipefail
. "$(dirname "$0")/../lib/base.sh"
APP=/opt/portainer
HOME_URL="https://portainer.$DOMAIN"

prepare_server
admin_password >/dev/null   # .secrets/admin_password must exist before Portainer starts
start_apps

log "Configuring"
wait_http http://portainer:9000/api/system/status
finish
