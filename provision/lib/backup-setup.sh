#!/usr/bin/env bash
# Runs ON the VPS at the end of a pack install, when setup left /etc/setupvps/agent-token.sha256.
#   PACK_ID=<pack> backup-setup.sh <app-dir> [folders to leave out of backups, relative to app-dir...]
# Installs the backup agent (backup-agent.py) as a systemd service. Caddy serves it at
# https://backup.<domain> through /var/lib/setupvps/sock/backup.sock (see Caddyfile.backup).
set -euo pipefail
APP_DIR="${1:?app directory}"; shift
[ -f /etc/setupvps/agent-token.sha256 ] || exit 0
command -v age >/dev/null && command -v zstd >/dev/null || apt-get install -y -qq age zstd >/dev/null
command -v python3 >/dev/null || apt-get install -y -qq python3-minimal >/dev/null
install -d -m 0755 /usr/local/lib/setupvps /var/lib/setupvps
install -d -m 0750 /var/lib/setupvps/sock
install -m 0755 "$(dirname "$0")/backup-agent.py" /usr/local/lib/setupvps/backup-agent.py
printf 'APP=%s\nPACK=%s\nEXCLUDE=%s\n' "$APP_DIR" "${PACK_ID:-}" "$*" > /etc/setupvps/backup.conf

cat > /etc/systemd/system/setupvps-backup-agent.service <<'UNIT'
[Unit]
Description=setupvps backup agent (backup and restore from the customer's browser)
After=network-online.target docker.service
Wants=network-online.target

[Service]
ExecStart=/usr/bin/python3 /usr/local/lib/setupvps/backup-agent.py serve
Restart=always
RestartSec=3
Nice=10
IOSchedulingClass=idle

[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable setupvps-backup-agent >/dev/null 2>&1
systemctl restart setupvps-backup-agent
echo "--> Backup agent ready"
