#!/usr/bin/env bash
# verify.sh for the Xray pack. Env: DOMAIN, PASSWORD, SERVER_IP. Runs on the operator's machine
# (needs curl, python3 and docker). Exits 0 only if the panel login works, the default login is
# rejected, and a real Xray client connected through the server comes out with the server's IP.
set -euo pipefail
: "${DOMAIN:?}" "${PASSWORD:?}" "${SERVER_IP:?}"
PANEL="https://xray.$DOMAIN:8443"
TMP="$(mktemp -d)"; trap 'docker rm -f "xray-verify-$$" >/dev/null 2>&1; rm -rf "$TMP"' EXIT

# 3x-ui requires a CSRF token (from /csrf-token, sent back as X-CSRF-Token) for the login POST.
login() {  # login JAR USER PASSWORD
  local token
  token="$(curl -s -m 30 -c "$1" -b "$1" "$PANEL/csrf-token" | python3 -c 'import json,sys; print(json.load(sys.stdin)["obj"])')"
  curl -s -m 30 -c "$1" -b "$1" -H "X-CSRF-Token: $token" \
    --data-urlencode "username=$2" --data-urlencode "password=$3" "$PANEL/login"
}
[[ "$(login "$TMP/cookies" admin "$PASSWORD")" == *'"success":true'* ]] || { echo "FAIL: panel login with the generated password"; exit 1; }
echo "ok: panel login"
[[ "$(login "$TMP/default" admin admin)" != *'"success":true'* ]] || { echo "FAIL: default admin/admin still works"; exit 1; }
echo "ok: default admin/admin rejected"

curl -s -m 30 -b "$TMP/cookies" "$PANEL/panel/api/inbounds/list" > "$TMP/inbounds.json"
python3 - "$TMP/inbounds.json" "$SERVER_IP" > "$TMP/client.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
j = lambda v: json.loads(v) if isinstance(v, str) else v   # 3x-ui returns these as objects or JSON strings
ib = next(i for i in data["obj"] if i["port"] == 443 and i["protocol"] == "vless")
client = j(ib["settings"])["clients"][0]
r = j(ib["streamSettings"])["realitySettings"]
print(json.dumps({"log": {"loglevel": "warning"},
  "inbounds": [{"port": 1080, "listen": "0.0.0.0", "protocol": "socks", "settings": {"udp": True}}],
  "outbounds": [{"protocol": "vless",
                 "settings": {"vnext": [{"address": sys.argv[2], "port": 443,
                                         "users": [{"id": client["id"], "encryption": "none", "flow": client["flow"]}]}]},
                 "streamSettings": {"network": "tcp", "security": "reality",
                                    "realitySettings": {"serverName": r["serverNames"][0], "fingerprint": "chrome",
                                                        "publicKey": r["settings"]["publicKey"],
                                                        "shortId": r["shortIds"][0], "spiderX": "/"}}}]}))
PY
echo "ok: VLESS-Reality connection on port 443 ($(python3 -c "import json;print(json.load(open('$TMP/client.json'))['outbounds'][0]['streamSettings']['realitySettings']['serverName'])"))"

docker run -d --name "xray-verify-$$" -p 127.0.0.1::1080 -v "$TMP/client.json:/c.json:ro" \
  --entrypoint /app/bin/xray-linux-amd64 ghcr.io/mhsanaei/3x-ui:latest run -c /c.json >/dev/null
sleep 3
port="$(docker port "xray-verify-$$" 1080/tcp | head -1 | sed 's/.*://')"
seen="$(curl -s -m 20 -x "socks5h://127.0.0.1:$port" https://api.ipify.org || true)"
[ "$seen" = "$SERVER_IP" ] || { echo "FAIL: traffic through the VPN came out as '$seen', expected $SERVER_IP"; exit 1; }
echo "ok: traffic through the VPN comes out as $SERVER_IP"
