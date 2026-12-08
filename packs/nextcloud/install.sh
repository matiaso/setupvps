#!/usr/bin/env bash
# Nextcloud with PostgreSQL, Valkey (Redis) and background jobs, behind Caddy.
set -euo pipefail
. "$(dirname "$0")/../lib/base.sh"
APP=/opt/nextcloud
HOME_URL="https://cloud.$DOMAIN"

prepare_server
start_apps

log "Configuring"
occ() { dc exec -T -u www-data app php occ "$@"; }
detail "Installing Nextcloud (this takes a few minutes the first time)"
# Ask occ, not status.php: Nextcloud answers 400 to requests for the internal hostname "app".
for _ in $(seq 1 120); do
  status="$(occ status --output=json 2>/dev/null || true)"
  [[ "$status" == *'"installed":true'* ]] && break
  sleep 5
done
[[ "$status" == *'"installed":true'* ]] || { echo "Nextcloud did not finish installing" >&2; exit 1; }
# The image's entrypoint keeps writing config.php (trusted domains) after "installed" turns
# true. Writing config at the same time loses its changes, so wait for it to finish first.
for _ in $(seq 1 60); do
  dc logs app 2>&1 | grep -q "Initializing finished" && break
  sleep 5
done
occ config:system:set trusted_domains 1 --value="cloud.$DOMAIN" >/dev/null
detail "Switching background jobs to cron"
occ background:cron >/dev/null
occ config:system:set maintenance_window_start --type=integer --value=1 >/dev/null
occ config:system:set default_phone_region --value=US >/dev/null
finish
