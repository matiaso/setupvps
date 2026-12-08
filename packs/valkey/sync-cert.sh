#!/bin/sh
# Gives Valkey the Let's Encrypt certificate Caddy keeps for valkey.<domain>, and reloads it when
# the certificate was renewed. Run by install.sh and daily by setupvps-valkey-cert.timer.
set -eu
APP=/opt/valkey
DOMAIN="$(sed -n 's/^DOMAIN=//p' "$APP/.env")"
crt="$(find "$APP/caddy/data/caddy/certificates" -name "valkey.$DOMAIN.crt" 2>/dev/null | head -1)"
[ -n "$crt" ] || { echo "no certificate for valkey.$DOMAIN yet"; exit 0; }
cmp -s "$crt" "$APP/tls/server.crt" && exit 0
install -o 999 -g 999 -m 600 "${crt%.crt}.key" "$APP/tls/server.key"
install -o 999 -g 999 -m 644 "$crt" "$APP/tls/server.crt"
pw="$(cat "$APP/.secrets/admin_password")"
# Setting the same paths again makes Valkey load the new files (no restart, no dropped clients).
cd "$APP" && docker compose -f caddy.yml -f compose.yml exec -T valkey \
  valkey-cli -p 6380 --user admin --pass "$pw" --no-auth-warning \
  CONFIG SET tls-cert-file /tls/server.crt tls-key-file /tls/server.key | grep -q OK
echo "Valkey now uses the certificate for valkey.$DOMAIN"
