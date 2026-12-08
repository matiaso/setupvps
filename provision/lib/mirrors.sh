# Fast download sources, chosen from where the server actually is. Sourced by base.sh and by
# packs with their own installer (media-pack). Each function prints its own "--> " detail.
#
#   fast_apt_mirror               measure nearby Ubuntu mirrors, switch apt to the fastest
#   take_over_first_boot_upgrade  restart cloud-init's first-boot upgrade on the fast mirror
#   docker_mirrors                Docker Hub through mirror.gcr.io (falls back to Docker Hub)

# Country of this server, e.g. "SG" (empty if unknown).
server_country() {
  curl -fsS -m 5 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null | sed -n 's/^loc=//p' | tr -d '\r'
}

fast_apt_mirror() {
  [ "${ID:-}" = ubuntu ] || return 0          # Debian's deb.debian.org is already a global CDN
  [ -f /etc/apt/.setupvps-mirror ] && return 0
  local cc file candidates m result code speed best="" best_speed=0
  cc="$(server_country)"
  file="dists/$VERSION_CODENAME/main/binary-amd64/Packages.gz"   # a few MB: enough to measure
  candidates="http://archive.ubuntu.com/ubuntu"
  if [ -n "$cc" ]; then
    candidates="http://$(echo "$cc" | tr 'A-Z' 'a-z').archive.ubuntu.com/ubuntu $candidates"
    candidates="$candidates $(curl -fsS -m 10 "http://mirrors.ubuntu.com/$cc.txt" 2>/dev/null | head -8 | tr '\n' ' ')"
  fi
  detail "Finding the fastest Ubuntu mirror near this server${cc:+ ($cc)}"
  for m in $candidates; do
    m="${m%/}"
    result="$(curl -s -o /dev/null -m 8 -w '%{http_code} %{speed_download}' "$m/$file" 2>/dev/null || true)"
    code="${result%% *}"; speed="${result##* }"; speed="${speed%.*}"
    [ "$code" = 200 ] && [ "${speed:-0}" -gt "$best_speed" ] && { best="$m"; best_speed="$speed"; }
  done
  [ -n "$best" ] || return 0
  detail "Using $best ($((best_speed / 1048576)) MB/s)"
  if [ -f /etc/apt/sources.list.d/ubuntu.sources ]; then      # deb822 (Ubuntu 24.04+)
    sed -i -E "s#^URIs: .*#URIs: $best/#" /etc/apt/sources.list.d/ubuntu.sources
  fi
  if [ -f /etc/apt/sources.list ]; then                        # classic format
    sed -i -E "s#https?://([a-z]{2}\.)?(archive|security)\.ubuntu\.com/ubuntu/?#$best/#g" /etc/apt/sources.list
  fi
  touch /etc/apt/.setupvps-mirror
}

# Fresh Servers Guru images run a full upgrade on first boot from archive.ubuntu.com, which can
# be very slow far from Europe. If it's still downloading (dpkg not yet running), stop it and do
# the same upgrade from the fast mirror. Once dpkg is installing packages it is left alone.
take_over_first_boot_upgrade() {
  local pid
  pid="$(pgrep -f 'apt-get .*(dist-upgrade|upgrade)' | head -1 || true)"
  [ -n "$pid" ] || return 0
  pgrep -x dpkg >/dev/null && return 0
  kill -STOP "$pid" 2>/dev/null || return 0
  if pgrep -x dpkg >/dev/null; then kill -CONT "$pid"; return 0; fi
  detail "Restarting the server's first-boot updates on the fast mirror"
  pkill -KILL -P "$pid" 2>/dev/null || true                    # apt's http download workers
  kill -KILL "$pid" 2>/dev/null || true
  sleep 2
  dpkg --configure -a >/dev/null 2>&1 || true
  apt-get update -qq
  apt-get -y -qq -o Dpkg::Options::=--force-confold -o Dpkg::Options::=--force-confdef dist-upgrade >/dev/null
}

docker_mirrors() {
  mkdir -p /etc/docker
  [ -s /etc/docker/daemon.json ] && grep -q registry-mirrors /etc/docker/daemon.json && return 0
  [ -s /etc/docker/daemon.json ] && return 0                   # someone else's config: leave it
  detail "Using Google's Docker Hub mirror (mirror.gcr.io) for faster image downloads"
  cat > /etc/docker/daemon.json <<'EOF'
{
  "registry-mirrors": ["https://mirror.gcr.io"],
  "max-concurrent-downloads": 6
}
EOF
  if systemctl is-active --quiet docker; then systemctl restart docker; fi
}
