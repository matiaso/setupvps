#!/usr/bin/env bash
# Valkey 9 (Redis-compatible) reachable from the internet over TLS only (Let's Encrypt certificate
# for valkey.<domain>, port 6379), password required, with phpRedisAdmin in the browser, behind Caddy.
set -euo pipefail
. "$(dirname "$0")/../lib/base.sh"
APP=/opt/valkey
HOME_URL="https://admin.$DOMAIN"
FIREWALL="80/tcp 443/tcp 443/udp 6379/tcp"
EXTRA_FILES="sync-cert.sh"

prepare_server
ADMIN_PW="$(admin_password)"

# Valkey's background saves fork; without overcommit they can fail when memory is tight.
echo 'vm.overcommit_memory = 1' > /etc/sysctl.d/90-valkey.conf
sysctl -q -p /etc/sysctl.d/90-valkey.conf

mkdir -p "$APP/tls" "$APP/conf" "$APP/data"
if [ ! -s "$APP/tls/server.crt" ]; then
  # A temporary self-signed certificate, replaced by Let's Encrypt's as soon as Caddy has it.
  openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=valkey.$DOMAIN" \
    -keyout "$APP/tls/server.key" -out "$APP/tls/server.crt" 2>/dev/null
  chown 999:999 "$APP/tls/server.key" "$APP/tls/server.crt"; chmod 600 "$APP/tls/server.key"
fi

conf="$APP/conf/valkey.conf"
if [ ! -s "$conf" ]; then
  # Written once: changes made later with CONFIG SET + CONFIG REWRITE are kept on re-runs.
  # Up to 40% of the RAM for data (the rest is for the system, forks and phpRedisAdmin).
  maxmem_mb=$(( $(awk '/MemTotal/ {print $2}' /proc/meminfo) * 40 / 100 / 1024 ))
  cat > "$conf" <<CONF
# Valkey settings (written by setupvps). Change them with CONFIG SET, then CONFIG REWRITE.
bind * -::*
protected-mode no
# From the internet: TLS only, on 6379.
tls-port 6379
tls-cert-file /tls/server.crt
tls-key-file /tls/server.key
tls-auth-clients no
tls-protocols "TLSv1.2 TLSv1.3"
# Unencrypted, only inside this server's Docker network (not published): used by phpRedisAdmin.
port 6380
# Password only (user "default") or user "admin" + password: both are full-access accounts.
user default on >$ADMIN_PW ~* &* +@all
user admin on >$ADMIN_PW ~* &* +@all
# Durable: append-only file synced every second, plus snapshots.
dir /data
appendonly yes
appendfsync everysec
# When full, evict least-recently-used keys that have an expiry (cache entries); keys without
# one (queues, sessions without TTL) are never evicted.
maxmemory ${maxmem_mb}mb
maxmemory-policy volatile-lru
CONF
else
  # A re-run keeps the settings but syncs the password with the one shown at setup.
  sed -i -E "s,^user (default|admin) .*,user \1 on >$ADMIN_PW ~* \\&* +@all," "$conf"
fi
chown -R 999:999 "$APP/conf"; chmod 700 "$APP/conf"; chmod 600 "$conf"
start_apps

log "Configuring"
detail "Waiting for Valkey to start"
vk() { dc exec -T valkey valkey-cli -p 6380 --user admin --pass "$ADMIN_PW" --no-auth-warning "$@"; }
valkey_up() {   # any answer, even "NOAUTH", means the server is running
  for _ in $(seq 1 60); do [ -n "$(dc exec -T valkey valkey-cli -p 6380 PING 2>/dev/null)" ] && return 0; sleep 3; done
  echo "Valkey didn't start" >&2; dc logs --tail=30 valkey >&2; exit 1
}
valkey_up
# On a re-run the running server still has the old valkey.conf: restart it if the password changed.
if [ "$(vk PING 2>/dev/null)" != PONG ]; then dc restart valkey >/dev/null; valkey_up; fi
[ "$(vk PING 2>&1)" = PONG ] || { echo "the generated password doesn't work on Valkey" >&2; exit 1; }
[ "$(dc exec -T valkey valkey-cli -p 6380 --pass "$ADMIN_PW" --no-auth-warning PING 2>&1)" = PONG ] \
  || { echo "password-only login (user default) doesn't work" >&2; exit 1; }
# Make sure no password-less access remains.
out="$(dc exec -T valkey valkey-cli -p 6380 PING 2>&1 || true)"
[[ "$out" == *NOAUTH* ]] || { echo "Valkey answers without a password: $out" >&2; exit 1; }

detail "Getting the certificate for valkey.$DOMAIN"
for _ in $(seq 1 36); do
  [ -n "$(find "$APP/caddy/data/caddy/certificates" -name "valkey.$DOMAIN.crt" 2>/dev/null)" ] && break; sleep 5
done
"$APP/sync-cert.sh"
cat > /etc/systemd/system/setupvps-valkey-cert.service <<UNIT
[Unit]
Description=Give Valkey the renewed valkey.$DOMAIN certificate
[Service]
Type=oneshot
ExecStart=$APP/sync-cert.sh
UNIT
cat > /etc/systemd/system/setupvps-valkey-cert.timer <<'UNIT'
[Unit]
Description=Daily Valkey certificate sync
[Timer]
OnCalendar=daily
RandomizedDelaySec=1h
Persistent=true
[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload && systemctl enable --now setupvps-valkey-cert.timer >/dev/null
wait_http http://phpredisadmin:80/login.php 300
finish
