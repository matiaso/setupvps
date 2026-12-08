#!/usr/bin/env bash
# PostgreSQL 18 reachable from the internet over TLS (Let's Encrypt certificate for db.<domain>),
# with pgAdmin in the browser, behind Caddy.
set -euo pipefail
. "$(dirname "$0")/../lib/base.sh"
APP=/opt/postgres
HOME_URL="https://pgadmin.$DOMAIN"
FIREWALL="80/tcp 443/tcp 443/udp 5432/tcp"
EXTRA_FILES="pg_hba.conf servers.json sync-cert.sh"

prepare_server
mkdir -p "$APP/tls" "$APP/pgadmin"
chown 5050:5050 "$APP/pgadmin"   # pgAdmin runs as uid 5050
if [ ! -s "$APP/tls/server.crt" ]; then
  # A temporary self-signed certificate, replaced by Let's Encrypt's as soon as Caddy has it.
  openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=db.$DOMAIN" \
    -keyout "$APP/tls/server.key" -out "$APP/tls/server.crt" 2>/dev/null
  chown 999:999 "$APP/tls/server.key" "$APP/tls/server.crt"; chmod 600 "$APP/tls/server.key"
fi
start_apps

log "Configuring"
detail "Waiting for PostgreSQL to start"
for _ in $(seq 1 60); do dc exec -T postgres pg_isready -qU postgres && break; sleep 3; done
dc exec -T postgres pg_isready -qU postgres || { echo "PostgreSQL didn't start" >&2; exit 1; }
# A re-run with an existing database keeps its password in sync with the one shown at setup.
dc exec -T postgres psql -qU postgres -v pw="$ADMIN_PW" >/dev/null <<'SQL'
ALTER USER postgres WITH PASSWORD :'pw';
SQL
detail "Getting the certificate for db.$DOMAIN"
for _ in $(seq 1 36); do
  [ -n "$(find "$APP/caddy/data/caddy/certificates" -name "db.$DOMAIN.crt" 2>/dev/null)" ] && break; sleep 5
done
"$APP/sync-cert.sh"
cat > /etc/systemd/system/setupvps-postgres-cert.service <<UNIT
[Unit]
Description=Give PostgreSQL the renewed db.$DOMAIN certificate
[Service]
Type=oneshot
ExecStart=$APP/sync-cert.sh
UNIT
cat > /etc/systemd/system/setupvps-postgres-cert.timer <<'UNIT'
[Unit]
Description=Daily PostgreSQL certificate sync
[Timer]
OnCalendar=daily
RandomizedDelaySec=1h
Persistent=true
[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload && systemctl enable --now setupvps-postgres-cert.timer >/dev/null
wait_http http://pgadmin:80/misc/ping 600
finish
