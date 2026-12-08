#!/usr/bin/env bash
# Syncthing as an always-on sync node, with its web GUI behind Caddy and the generated admin login.
set -euo pipefail
. "$(dirname "$0")/../lib/base.sh"
APP=/opt/syncthing
HOME_URL="https://sync.$DOMAIN"
FIREWALL="80/tcp 443/tcp 443/udp 22000/tcp 22000/udp"

prepare_server
mkdir -p "$APP/data" && chown 1000:1000 "$APP/data"   # Syncthing runs as uid 1000
start_apps

log "Configuring"
API="http://127.0.0.1:8384/rest"
KEY="$(secret API_KEY 32)"
api() { local method="$1" path="$2"; shift 2; curl -fsS --max-time 30 -X "$method" -H "X-API-Key: $KEY" "$@" "$API$path"; }

detail "Waiting for Syncthing to start"
start=$SECONDS
until api GET /system/ping >/dev/null 2>&1; do
  if [ $((SECONDS - start)) -ge 600 ]; then
    echo "Syncthing didn't answer on its API" >&2; dc logs --tail=40 syncthing >&2; exit 1
  fi
  sleep 5
done

# Syncthing ships with no GUI login at all. Set ours; Syncthing stores it as a bcrypt hash.
detail "Setting up the admin login"
api PATCH /config/gui -H 'Content-Type: application/json' \
  --data "{\"user\":\"admin\",\"password\":\"$ADMIN_PW\",\"insecureAdminAccess\":false}" >/dev/null
gui="$(api GET /config/gui)"
[[ "$gui" == *'"user":"admin"'* || "$gui" == *'"user": "admin"'* ]] || { echo "could not set the Syncthing admin user" >&2; exit 1; }
[[ "$gui" == *'"password":"$2'* || "$gui" == *'"password": "$2'* ]] || { echo "the Syncthing password wasn't stored as a hash" >&2; exit 1; }
# No anonymous usage reporting (and no prompt about it); the owner can turn it on in Settings.
api PATCH /config/options -H 'Content-Type: application/json' --data '{"urAccepted":-1}' >/dev/null
detail "Device ID: $(api GET /system/status | python3 -c 'import json,sys; print(json.load(sys.stdin)["myID"])')"
finish
