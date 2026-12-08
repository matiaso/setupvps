#!/usr/bin/env bash
# WireGuard VPN (wg-easy web UI) whose devices use Pi-hole for DNS, so ads and trackers are
# blocked everywhere. Both web pages are behind Caddy; Pi-hole isn't reachable from the internet.
set -euo pipefail
. "$(dirname "$0")/../lib/base.sh"
APP=/opt/vpn-adblock
HOME_URL="https://vpn.$DOMAIN"
FIREWALL="80/tcp 443/tcp 443/udp 51820/udp"

prepare_server
start_apps

log "Configuring"
wait_http http://wg-easy:51821/
wait_http http://pihole:80/admin/
detail "Downloading the ad and tracker block lists"
for _ in $(seq 1 60); do   # Pi-hole builds its block list on first start
  n="$(dc exec -T pihole pihole-FTL sqlite3 /etc/pihole/gravity.db 'SELECT COUNT(*) FROM gravity' 2>/dev/null || echo 0)"
  [ "${n:-0}" -gt 1000 ] 2>/dev/null && break; sleep 5
done
[ "${n:-0}" -gt 1000 ] 2>/dev/null || { detail "Updating the block lists"; dc exec -T pihole pihole -g >/dev/null; }
finish
