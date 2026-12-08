#!/bin/sh
# Gives MariaDB the Let's Encrypt certificate Caddy keeps for db.<domain>, and reloads it when
# the certificate was renewed. Run by install.sh and daily by setupvps-mariadb-cert.timer.
set -eu
APP=/opt/mariadb
DOMAIN="$(sed -n 's/^DOMAIN=//p' "$APP/.env")"
crt="$(find "$APP/caddy/data/caddy/certificates" -name "db.$DOMAIN.crt" 2>/dev/null | head -1)"
[ -n "$crt" ] || { echo "no certificate for db.$DOMAIN yet"; exit 0; }
cmp -s "$crt" "$APP/tls/server.crt" && exit 0
install -o 999 -g 999 -m 600 "${crt%.crt}.key" "$APP/tls/server.key"
install -o 999 -g 999 -m 644 "$crt" "$APP/tls/server.crt"
cd "$APP" && docker compose -f caddy.yml -f compose.yml exec -T mariadb mariadb -uroot -e 'FLUSH SSL' >/dev/null
echo "MariaDB now uses the certificate for db.$DOMAIN"
