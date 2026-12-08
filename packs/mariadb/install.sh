#!/usr/bin/env bash
# MariaDB 12 (LTS) reachable from the internet over TLS only (Let's Encrypt certificate for
# db.<domain>), with Adminer in the browser, behind Caddy.
set -euo pipefail
. "$(dirname "$0")/../lib/base.sh"
APP=/opt/mariadb
HOME_URL="https://adminer.$DOMAIN"
FIREWALL="80/tcp 443/tcp 443/udp 3306/tcp"
EXTRA_FILES="adminer-plugins sync-cert.sh"

prepare_server
mkdir -p "$APP/tls"
if [ ! -s "$APP/tls/server.crt" ]; then
  # A temporary self-signed certificate, replaced by Let's Encrypt's as soon as Caddy has it.
  openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=db.$DOMAIN" \
    -keyout "$APP/tls/server.key" -out "$APP/tls/server.crt" 2>/dev/null
  chown 999:999 "$APP/tls/server.key" "$APP/tls/server.crt"; chmod 600 "$APP/tls/server.key"
fi
start_apps

log "Configuring"
detail "Waiting for MariaDB to start"
# Root connects over the container's local socket (allowed without TLS).
sql() { dc exec -T -e MYSQL_PWD="$ADMIN_PW" mariadb mariadb -uroot "$@"; }
for _ in $(seq 1 100); do sql -e 'SELECT 1' >/dev/null 2>&1 && break; sleep 3; done
sql -e 'SELECT 1' >/dev/null || { echo "MariaDB didn't start" >&2; dc logs --tail=30 mariadb >&2; exit 1; }
# The image creates root@'%' and root@localhost with this password; keep both in sync with the one
# shown at setup (root inside the container also signs in through the socket without a password,
# which sync-cert.sh uses), and drop anonymous accounts if there are any.
detail "Setting up the root account"
sql <<SQL
ALTER USER 'root'@'%' IDENTIFIED BY '$ADMIN_PW';
ALTER USER 'root'@'localhost' IDENTIFIED VIA mysql_native_password USING PASSWORD('$ADMIN_PW') OR unix_socket;
DELETE FROM mysql.global_priv WHERE User = '';
FLUSH PRIVILEGES;
SQL
detail "Getting the certificate for db.$DOMAIN"
for _ in $(seq 1 36); do
  [ -n "$(find "$APP/caddy/data/caddy/certificates" -name "db.$DOMAIN.crt" 2>/dev/null)" ] && break; sleep 5
done
"$APP/sync-cert.sh"
cat > /etc/systemd/system/setupvps-mariadb-cert.service <<UNIT
[Unit]
Description=Give MariaDB the renewed db.$DOMAIN certificate
[Service]
Type=oneshot
ExecStart=$APP/sync-cert.sh
UNIT
cat > /etc/systemd/system/setupvps-mariadb-cert.timer <<'UNIT'
[Unit]
Description=Daily MariaDB certificate sync
[Timer]
OnCalendar=daily
RandomizedDelaySec=1h
Persistent=true
[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload && systemctl enable --now setupvps-mariadb-cert.timer >/dev/null
wait_http http://adminer:8080/ 300
finish
