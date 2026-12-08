#!/usr/bin/env bash
# WireGuard VPN with the wg-easy web UI (add devices, QR codes) behind Caddy.
set -euo pipefail
. "$(dirname "$0")/../lib/base.sh"
APP=/opt/wireguard
HOME_URL="https://vpn.$DOMAIN"
FIREWALL="80/tcp 443/tcp 443/udp 51820/udp"

prepare_server
start_apps

log "Configuring"
wait_http http://wg-easy:51821/
finish
