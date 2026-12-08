# Shared building blocks for pack installers. Source it from a pack's install.sh:
#
#   #!/usr/bin/env bash
#   set -euo pipefail
#   . "$(dirname "$0")/../lib/base.sh"
#   APP=/opt/<pack-id>                    # where the pack lives on the server
#   HOME_URL="https://app.$DOMAIN"        # where the bare IP redirects
#   FIREWALL="80/tcp 443/tcp 443/udp"     # extra ports to open (22/tcp is always open)
#   prepare_server                        # ==> Preparing the server
#   start_apps                            # ==> Starting the apps   (compose.yml + Caddyfile)
#   log "Configuring"                     # ==> Configuring          (pack-specific setup)
#   ...
#   finish                                # (installs the backup agent for $APP if setup asked for it;
#                                         #  BACKUP_EXCLUDE="cache tmp" leaves folders out of backups)
#
# Environment (set by provision/deploy.sh): DOMAIN, PUBLIC_IP, TZ.
# Output convention: "==> step", "--> detail", "##result key value" (see packs/README.md).

DOMAIN="${DOMAIN:?DOMAIN not set}"
PUBLIC_IP="${PUBLIC_IP:-$(curl -4fsS https://api.ipify.org)}"
TZ="${TZ:-Etc/UTC}"
PACK_SRC="$(cd "$(dirname "${BASH_SOURCE[1]}")" && pwd)"
LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FIREWALL="${FIREWALL:-80/tcp 443/tcp 443/udp}"
SWAP_SIZE="${SWAP_SIZE:-2G}"
MIN_DISK_GB="${MIN_DISK_GB:-5}"   # free space needed for the pack's images and data
export DEBIAN_FRONTEND=noninteractive

log() { printf '\n==> %s\n' "$*"; }
detail() { printf -- '--> %s\n' "$*"; }

[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 1; }
. "$LIB/mirrors.sh"
. /etc/os-release
case "$ID" in debian|ubuntu) ;; *) echo "unsupported OS: $ID" >&2; exit 1 ;; esac

# secret NAME [length] -> prints a value generated once and kept in $APP/.secrets/NAME
secret() {
  local f="$APP/.secrets/$1" len="${2:-40}"
  mkdir -p "$APP/.secrets"; chmod 700 "$APP/.secrets"
  [ -s "$f" ] || { openssl rand -base64 64 | tr -dc 'A-Za-z0-9' | head -c "$len" > "$f"; chmod 600 "$f"; }
  cat "$f"
}

# The admin password shown to the customer. Mixed case, digit and "_", so password rules accept it.
admin_password() {
  local f="$APP/.secrets/admin_password"
  mkdir -p "$APP/.secrets"; chmod 700 "$APP/.secrets"
  [ -s "$f" ] || { printf '%sAa9_' "$(openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | head -c 20)" > "$f"; chmod 600 "$f"; }
  cat "$f"
}

prepare_server() {
  log "Preparing the server"
  local free_gb
  free_gb=$(( $(df --output=avail -k / | tail -1) / 1048576 ))
  if [ "$free_gb" -lt "$MIN_DISK_GB" ]; then
    echo "Not enough disk space: ${free_gb} GB free, this pack needs at least ${MIN_DISK_GB} GB." >&2
    exit 1
  fi
  fast_apt_mirror
  take_over_first_boot_upgrade
  # Fresh Servers Guru images run a full upgrade on first boot and hold the dpkg lock.
  if command -v cloud-init >/dev/null && ! cloud-init status 2>/dev/null | grep -qE "status: (done|disabled)"; then
    detail "Waiting for the server's first-boot updates (often 10+ minutes on a brand-new server)"
    timeout 1800 cloud-init status --wait >/dev/null 2>&1 || true
  fi
  echo 'DPkg::Lock::Timeout "900";' > /etc/apt/apt.conf.d/99setupvps-lock-timeout

  if ! swapon --show | grep -q .; then
    detail "Adding $SWAP_SIZE of swap"
    fallocate -l "$SWAP_SIZE" /swapfile && chmod 600 /swapfile && mkswap /swapfile >/dev/null && swapon /swapfile
    grep -q '^/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
  fi

  detail "Installing system packages"
  apt-get update -qq
  apt-get install -y -qq ca-certificates curl openssl ufw fail2ban python3-systemd >/dev/null
  docker_mirrors
  if ! command -v docker >/dev/null; then
    detail "Installing Docker"
    curl -fsSL https://get.docker.com | sh >/dev/null
  fi
  systemctl enable --now docker >/dev/null

  detail "Setting up the firewall and Fail2ban"
  ufw default deny incoming >/dev/null
  ufw default allow outgoing >/dev/null
  for rule in 22/tcp $FIREWALL; do ufw allow "$rule" >/dev/null; done
  ufw --force enable >/dev/null
  cat > /etc/fail2ban/jail.d/setupvps.local <<'EOF'
[sshd]
enabled = true
backend = systemd
maxretry = 5
bantime = 1h
EOF
  systemctl enable fail2ban >/dev/null
  systemctl restart fail2ban
}

# Copies compose.yml (+ Caddyfile, + any extra files listed in $EXTRA_FILES) into $APP, writes
# .env with DOMAIN/PUBLIC_IP/TZ/HOME_URL/ADMIN_PASSWORD/ADMIN_EMAIL, the lines in $EXTRA_ENV and
# one generated value per line of the pack's "secrets" file ("NAME [length]"), then starts
# everything with Caddy in front.
start_apps() {
  log "Starting the apps"
  mkdir -p "$APP"
  ADMIN_PW="$(admin_password)"
  {
    printf 'DOMAIN=%s\nPUBLIC_IP=%s\nTZ=%s\nHOME_URL=%s\nADMIN_PASSWORD=%s\nADMIN_EMAIL=admin@%s\n' \
      "$DOMAIN" "$PUBLIC_IP" "$TZ" "${HOME_URL:?HOME_URL not set}" "$ADMIN_PW" "$DOMAIN"
    [ -n "${EXTRA_ENV:-}" ] && printf '%s\n' "$EXTRA_ENV"
    if [ -f "$PACK_SRC/secrets" ]; then
      while read -r name len; do
        [ -n "$name" ] && [ "${name#\#}" = "$name" ] && printf '%s=%s\n' "$name" "$(secret "$name" "${len:-40}")"
      done < "$PACK_SRC/secrets"
    fi
  } > "$APP/.env"
  chmod 600 "$APP/.env"
  cp "$PACK_SRC/compose.yml" "$APP/compose.yml"
  cp "$LIB/caddy.yml" "$APP/caddy.yml"
  cat "$LIB/Caddyfile.head" "$PACK_SRC/Caddyfile" > "$APP/Caddyfile"
  [ -f /etc/setupvps/agent-token.sha256 ] && cat "$LIB/Caddyfile.backup" >> "$APP/Caddyfile"
  mkdir -p /var/lib/setupvps/sock
  for f in ${EXTRA_FILES:-}; do cp -r "$PACK_SRC/$f" "$APP/"; done
  cd "$APP"
  detail "Downloading the app images"
  pull_images
  detail "Starting the containers"
  docker compose -f caddy.yml -f compose.yml up -d --remove-orphans
  # Caddy doesn't watch its config file; reload so a changed Caddyfile takes effect on re-runs.
  docker compose -f caddy.yml -f compose.yml exec -T caddy caddy reload --config /etc/caddy/Caddyfile >/dev/null 2>&1 || true
}

dc() { (cd "$APP" && docker compose -f caddy.yml -f compose.yml "$@"); }

# Pull every image of the pack one at a time. Downloads from a registry CDN (seen with ghcr.io)
# can stall on a dead connection that Docker never times out. Each pull is watched: if no bytes
# arrive for 3 minutes, Docker is restarted (dropping the connection) and the pull resumes;
# finished layers are kept. Up to 5 attempts per image.
download_bytes() {
  du -sb /var/lib/containerd/io.containerd.content.v1.content/ingest /var/lib/docker/tmp 2>/dev/null \
    | awk '{s += $1} END {print s + 0}'
}

# pull_one IMAGE: 0 = pulled, 1 = stalled (killed), 2 = failed (Docker's error in $PULL_ERROR)
pull_one() {
  local image="$1" last=-1 idle=0 size pid errfile rc
  errfile="$(mktemp)"
  docker pull -q "$image" >/dev/null 2>"$errfile" &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    sleep 10
    size="$(download_bytes)"
    if [ "$size" = "$last" ]; then idle=$((idle + 10)); else idle=0; last="$size"; fi
    if [ "$idle" -ge 180 ]; then kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; rm -f "$errfile"; return 1; fi
  done
  wait "$pid"; rc=$?
  PULL_ERROR="$(tail -1 "$errfile")"; rm -f "$errfile"
  [ "$rc" -eq 0 ] && return 0 || return 2
}

pull_images() {
  local image attempt rc
  for image in $(dc config --images | sort -u); do
    docker image inspect "$image" >/dev/null 2>&1 && continue
    detail "Downloading $image"
    for attempt in 1 2 3 4 5; do
      rc=0; pull_one "$image" || rc=$?
      [ "$rc" -eq 0 ] && break
      if [ "$rc" -eq 1 ]; then
        detail "Downloading $image stalled; resuming (attempt $((attempt + 1)) of 5)"
        systemctl restart docker && sleep 5
      else
        detail "Downloading $image failed: ${PULL_ERROR:-unknown error}"
        systemctl is-active --quiet docker || systemctl restart docker
        sleep 10
      fi
      [ "$attempt" -eq 5 ] && { echo "could not download $image: ${PULL_ERROR:-stalled}" >&2; exit 1; }
    done
  done
}

# wait_http URL [timeout-seconds]: wait until URL answers with a status below 500, from inside
# the pack's docker network (so internal service names work).
wait_http() {
  local url="$1" timeout="${2:-600}" start=$SECONDS
  detail "Waiting for ${url#http://} to start"
  until dc exec -T caddy wget -q -O /dev/null -T 5 "$url" 2>/dev/null || \
        dc exec -T caddy wget -S -O /dev/null -T 5 "$url" 2>&1 | grep -qE 'HTTP/[0-9.]+ [1-4][0-9][0-9]'; do
    [ $((SECONDS - start)) -lt "$timeout" ] || { echo "timed out waiting for $url" >&2; return 1; }
    sleep 5
  done
}

# get URL / post_json URL JSON: call an app from inside the pack's docker network (via Caddy's
# busybox wget). Prints the response body; fails on HTTP errors.
get() { dc exec -T caddy wget -q -O - -T 30 "$1"; }
post_json() { dc exec -T caddy wget -q -O - -T 60 --header 'Content-Type: application/json' --post-data "$2" "$1"; }

finish() {
  if [ -f /etc/setupvps/agent-token.sha256 ]; then   # backup/restore from the customer's browser
    log "Setting up backups"
    PACK_ID="$(basename "$PACK_SRC")" bash "$LIB/backup-setup.sh" "$APP" ${BACKUP_EXCLUDE:-} || detail "Backups couldn't be set up; the apps work without them"
  fi
  log "Done"
  echo "##result admin_password $ADMIN_PW"
  echo "Installed. Open $HOME_URL"
}
