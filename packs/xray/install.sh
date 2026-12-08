#!/usr/bin/env bash
# Xray VPN: 3x-ui panel + a ready VLESS-Reality connection on port 443.
set -euo pipefail
. "$(dirname "$0")/../lib/base.sh"
APP=/opt/xray
HOME_URL="https://xray.$DOMAIN:8443"
FIREWALL="80/tcp 443/tcp 8443/tcp"
EXTRA_ENV="BACKUP_PORT=8443"   # 443 belongs to Xray; the backup agent goes on 8443 with the panel

prepare_server
start_apps

log "Configuring"
xui() { dc exec -T xui /app/x-ui "$@"; }
xray() { dc exec -T xui /app/bin/xray-linux-amd64 "$@"; }
wait_http http://xui:2053/

detail "Securing the panel"   # 3x-ui starts with admin / admin
xui setting -username admin -password "$ADMIN_PW" -port 2053 -webBasePath / >/dev/null
dc restart xui >/dev/null
wait_http http://xui:2053/
token="$(xui setting -getApiToken 2>/dev/null | sed -n 's/^apiToken: //p' | tr -d '\r')"
[ -n "$token" ] || { echo "could not get a 3x-ui API token" >&2; exit 1; }
api() {  # api PATH [JSON]
  if [ $# -gt 1 ]; then
    dc exec -T caddy wget -q -O - -T 30 --header "Authorization: Bearer $token" \
      --header 'Content-Type: application/json' --post-data "$2" "http://xui:2053$1"
  else
    dc exec -T caddy wget -q -O - -T 30 --header "Authorization: Bearer $token" "http://xui:2053$1"
  fi
}

inbounds="$(api /panel/api/inbounds/list)"
if [[ "$inbounds" != *'"port":443'* ]]; then
  # Reality makes the connection look like a visit to another TLS 1.3 site. Pick a nearby,
  # not-too-famous one: very popular targets (Microsoft, Apple) get server IPs blocked faster.
  detail "Choosing the site the VPN traffic imitates"
  target="" best=99
  for host in www.nvidia.com www.amd.com www.samsung.com www.tesla.com addons.mozilla.org www.lovelive-anime.jp www.yahoo.com; do
    r="$(curl -s -o /dev/null --tlsv1.3 --http2 -m 5 -w '%{http_version} %{time_connect}' "https://$host/" 2>/dev/null || true)"
    [ "${r%% *}" = 2 ] || continue
    t="${r##* }"
    if awk "BEGIN {exit !($t < $best)}"; then best="$t"; target="$host"; fi
  done
  target="${target:-www.nvidia.com}"
  detail "Creating the VLESS-Reality connection (imitating $target)"
  keys="$(xray x25519)"
  priv="$(printf '%s\n' "$keys" | sed -n 's/^PrivateKey: //p' | tr -d '\r')"
  pub="$(printf '%s\n' "$keys" | sed -n 's/^Password (PublicKey): //p' | tr -d '\r')"
  uuid="$(xray uuid | tr -d '\r')"
  sid="$(openssl rand -hex 8)"
  body="$(python3 - "$uuid" "$priv" "$pub" "$sid" "$target" <<'PY'
import json, sys
uuid, priv, pub, sid, target = sys.argv[1:6]
client = {"id": uuid, "flow": "xtls-rprx-vision", "email": "first-device", "limitIp": 0, "totalGB": 0,
          "expiryTime": 0, "enable": True, "tgId": "", "subId": "", "reset": 0}
stream = {"network": "tcp", "security": "reality", "externalProxy": [],
          "realitySettings": {"show": False, "xver": 0, "target": f"{target}:443", "serverNames": [target],
                              "privateKey": priv, "minClientVer": "", "maxClientVer": "", "maxTimediff": 0,
                              "shortIds": [sid],
                              "settings": {"publicKey": pub, "fingerprint": "chrome", "serverName": "", "spiderX": "/"}},
          "tcpSettings": {"acceptProxyProtocol": False, "header": {"type": "none"}}}
print(json.dumps({"up": 0, "down": 0, "total": 0, "remark": "Reality", "enable": True, "expiryTime": 0,
                  "listen": "", "port": 443, "protocol": "vless",
                  "settings": json.dumps({"clients": [client], "decryption": "none", "fallbacks": []}),
                  "streamSettings": json.dumps(stream),
                  "sniffing": json.dumps({"enabled": True, "destOverride": ["http", "tls", "quic", "fakedns"],
                                          "metadataOnly": False, "routeOnly": False}),
                  "allocate": json.dumps({"strategy": "always", "refresh": 5, "concurrency": 3})}))
PY
)"
  created="$(api /panel/api/inbounds/add "$body")"
  [[ "$created" == *'"success":true'* ]] || { echo "could not create the Xray connection: $created" >&2; exit 1; }
fi
finish
