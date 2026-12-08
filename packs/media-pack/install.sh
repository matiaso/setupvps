#!/usr/bin/env bash
# Runs ON the VPS as root. Installs Media Pack into /opt/mediapack.
# Re-running is safe: existing secrets, passwords and app data are kept.
#   DOMAIN=example.tv bash install.sh
set -euo pipefail

DOMAIN="${DOMAIN:?set DOMAIN, e.g. 31-207-4-42.sslip.io}"
TZ="${TZ:-Etc/UTC}"
PUBLIC_IP="${PUBLIC_IP:-$(curl -4fsS https://api.ipify.org)}"
SRC="$(cd "$(dirname "$0")" && pwd)"
APP=/opt/mediapack
AUTHELIA_IMAGE=authelia/authelia:4.39

log() { printf '\n==> %s\n' "$*"; }

[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 1; }
. /etc/os-release
case "$ID" in debian|ubuntu) ;; *) echo "unsupported OS: $ID" >&2; exit 1 ;; esac

log "Swap"
if ! swapon --show | grep -q .; then
  fallocate -l 2G /swapfile
  chmod 600 /swapfile
  mkswap /swapfile >/dev/null
  swapon /swapfile
  grep -q '^/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi

log "Packages"
export DEBIAN_FRONTEND=noninteractive
detail() { printf -- '--> %s\n' "$*"; }
# Shared helpers: nearest fast Ubuntu mirror, first-boot upgrade takeover, Docker Hub mirror.
. "$SRC/../lib/mirrors.sh"
fast_apt_mirror
take_over_first_boot_upgrade
# A freshly installed server is still running cloud-init and unattended-upgrades, which hold
# the dpkg lock. Wait for first boot to finish, and make every apt call (ours and the Docker
# install script's) wait for the lock instead of failing.
if command -v cloud-init >/dev/null && ! cloud-init status 2>/dev/null | grep -qE "status: (done|disabled)"; then
  log "Waiting for the server's first-boot updates"
  timeout 1800 cloud-init status --wait >/dev/null 2>&1 || true
fi
echo 'DPkg::Lock::Timeout "900";' > /etc/apt/apt.conf.d/99mediapack-lock-timeout
apt-get update -qq
apt-get install -y -qq ca-certificates curl openssl ufw fail2ban python3-systemd >/dev/null
docker_mirrors
if ! command -v docker >/dev/null; then
  curl -fsSL https://get.docker.com | sh >/dev/null
fi
systemctl enable --now docker >/dev/null

log "Firewall and Fail2ban"
ufw default deny incoming >/dev/null
ufw default allow outgoing >/dev/null
for rule in 22/tcp 80/tcp 443/tcp 443/udp 6881/tcp 6881/udp; do ufw allow "$rule" >/dev/null; done
ufw --force enable >/dev/null
cat > /etc/fail2ban/jail.d/mediapack.local <<'EOF'
[sshd]
enabled = true
backend = systemd
maxretry = 5
bantime = 1h
EOF
systemctl enable fail2ban >/dev/null
systemctl restart fail2ban

log "Directories"
mkdir -p "$APP"/config/{caddy/data,caddy/config,authelia,jellyfin,seerr,qbittorrent,prowlarr,sonarr,radarr,bazarr,homepage,uptime-kuma,filebrowser} \
         "$APP"/cache/jellyfin \
         "$APP"/data/torrents/{tv,movies} "$APP"/data/media/{tv,movies,downloads} \
         "$APP"/.secrets
chmod 700 "$APP/.secrets"
cp "$SRC/docker-compose.yml" "$SRC/configure.py" "$APP/"
rm -rf "$APP/config/jellyseerr"   # replaced by Seerr

secret() { # secret NAME -> prints value, generating it once
  local f="$APP/.secrets/$1"
  [ -s "$f" ] || { openssl rand -hex 32 > "$f"; chmod 600 "$f"; }
  cat "$f"
}

log "Configuration"
printf 'DOMAIN=%s\nTZ=%s\nPUBLIC_IP=%s\n' "$DOMAIN" "$TZ" "$PUBLIC_IP" > "$APP/.env"
cp "$SRC/templates/Caddyfile" "$APP/config/caddy/Caddyfile"
mkdir -p /var/lib/setupvps/sock
[ -f /etc/setupvps/agent-token.sha256 ] && cat "$SRC/../lib/Caddyfile.backup" >> "$APP/config/caddy/Caddyfile"

sed -e "s/__DOMAIN__/$DOMAIN/g" \
    -e "s/__JWT_SECRET__/$(secret jwt)/" \
    -e "s/__SESSION_SECRET__/$(secret session)/" \
    -e "s/__STORAGE_SECRET__/$(secret storage)/" \
    "$SRC/templates/authelia.yml" > "$APP/config/authelia/configuration.yml"
chmod 600 "$APP/config/authelia/configuration.yml"

ADMIN_PW="$(secret admin_password | cut -c1-24)"
if [ ! -s "$APP/config/authelia/users_database.yml" ]; then
  HASH="$(docker run --rm "$AUTHELIA_IMAGE" authelia crypto hash generate argon2 --password "$ADMIN_PW" 2>/dev/null | sed -n 's/^Digest: \(\$argon2.*\)$/\1/p')"
  [ -n "$HASH" ] || { echo "could not hash admin password" >&2; exit 1; }
  cat > "$APP/config/authelia/users_database.yml" <<EOF
users:
  admin:
    disabled: false
    displayname: 'Admin'
    password: '$HASH'
    email: 'admin@$DOMAIN'
    groups: ['admins']
EOF
  chmod 600 "$APP/config/authelia/users_database.yml"
fi

chown -R 1000:1000 "$APP/config" "$APP/cache" "$APP/data"
chown -R root:root "$APP/config/caddy" "$APP/config/authelia"

log "Starting containers"
cd "$APP"
docker compose pull -q
docker compose up -d --remove-orphans
# Caddy does not watch its config file; reload so a changed Caddyfile takes effect.
docker compose exec -T caddy caddy reload --config /etc/caddy/Caddyfile >/dev/null

log "Preconfiguring services"
# Sonarr/Radarr/Prowlarr: Authelia in front is the login, so their own auth is "External".
for s in sonarr radarr prowlarr; do
  f="$APP/config/$s/config.xml"
  for _ in $(seq 1 90); do [ -s "$f" ] && grep -q '<ApiKey>' "$f" && break; sleep 2; done
  if ! grep -q '<AuthenticationMethod>External</AuthenticationMethod>' "$f"; then
    if grep -q '<AuthenticationMethod>' "$f"; then
      sed -i 's#<AuthenticationMethod>[^<]*</AuthenticationMethod>#<AuthenticationMethod>External</AuthenticationMethod>#' "$f"
    else
      sed -i 's#</Config>#  <AuthenticationMethod>External</AuthenticationMethod>\n</Config>#' "$f"
    fi
    docker compose restart "$s" >/dev/null
  fi
done
# qBittorrent prints a temporary WebUI password on each start until one is set.
QBIT_TEMP_PW=""
if ! grep -qs 'WebUI\\Password_PBKDF2' "$APP/config/qbittorrent/qBittorrent/qBittorrent.conf"; then
  for _ in $(seq 1 60); do
    QBIT_TEMP_PW="$(docker compose logs qbittorrent 2>&1 | sed -n 's/.*temporary password is provided for this session: \([^ ]*\).*/\1/p' | tail -1)"
    [ -n "$QBIT_TEMP_PW" ] && break; sleep 2
  done
fi
docker run --rm --network mediapack_mediapack -v "$APP:/opt/mediapack" \
  -e DOMAIN="$DOMAIN" -e ADMIN_PW="$ADMIN_PW" -e QBIT_TEMP_PW="$QBIT_TEMP_PW" \
  python:3.14-slim sh -c 'pip install -q --root-user-action=ignore --disable-pip-version-check uptime-kuma-api && python /opt/mediapack/configure.py'

log "Done"
# Machine-readable result for the setupvps/mytv.surf app (it hides this line from its logs).
echo "##result admin_password $ADMIN_PW"
# Backup agent: backs up the settings (not the media files or caches), if setup asked for it.
if [ -f /etc/setupvps/agent-token.sha256 ]; then
  echo "==> Setting up backups"
  PACK_ID=media-pack bash "$SRC/../lib/backup-setup.sh" "$APP" data cache || echo "--> Backups couldn't be set up; the apps work without them"
fi

cat <<EOF
One login for everything: admin / $ADMIN_PW   (stored in $APP/.secrets/admin_password, first 24 chars)
Authelia guards the admin apps; Jellyfin and Seerr use the same admin account directly.

  https://home.$DOMAIN       dashboard
  https://jellyfin.$DOMAIN   Jellyfin
  https://requests.$DOMAIN   Seerr (request movies and shows)
  https://sonarr.$DOMAIN  https://radarr.$DOMAIN  https://prowlarr.$DOMAIN
  https://bazarr.$DOMAIN  https://qbit.$DOMAIN    https://status.$DOMAIN  https://files.$DOMAIN

Still yours to choose: indexers in Prowlarr (tag Cloudflare-protected ones 'flaresolverr').
EOF
