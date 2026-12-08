#!/usr/bin/env bash
# Runs LOCALLY (or in the app). Copies a pack folder to the VPS and runs its install.sh there.
#   ./deploy.sh <pack-dir> <ipv4> [domain]     domain defaults to <ip-with-dashes>.sslip.io
#
# The pack's install.sh runs as root with DOMAIN, PUBLIC_IP and TZ set. See packs/README.md for
# the output convention (==> steps, --> details, ##result key value).
# Optional env: DEPLOY_KEY, KNOWN_HOSTS, TZ, BACKUP_AGENT_HASH + BACKUP_RECIPIENT (+ BACKUP_ORIGIN)
set -euo pipefail

PACK="$(cd "${1:?pack directory}" && pwd)"
HOST="${2:?server ipv4}"
DOMAIN="${3:-$(echo "$HOST" | tr . -).sslip.io}"
KEY="${DEPLOY_KEY:-$HOME/.ssh/setupvps_deploy}"
ID="$(basename "$PACK")"
[ -x "$PACK/install.sh" ] || [ -f "$PACK/install.sh" ] || { echo "$PACK has no install.sh" >&2; exit 1; }

SSH=(ssh -i "$KEY" -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ServerAliveInterval=30)
[ -n "${KNOWN_HOSTS:-}" ] && SSH+=(-o "UserKnownHostsFile=$KNOWN_HOSTS")
SSH+=("root@$HOST")

REMOTE="/opt/setupvps/$ID"
LIB="$(cd "$(dirname "$0")" && pwd)/lib"
# The pack goes to /opt/setupvps/<id>, the shared helpers to /opt/setupvps/lib.
tar -C "$PACK" --exclude=pack.json --exclude=__pycache__ -cz . \
  | "${SSH[@]}" "rm -rf '$REMOTE' && mkdir -p '$REMOTE' && tar -xz -C '$REMOTE'"
tar -C "$LIB" -cz . | "${SSH[@]}" "rm -rf /opt/setupvps/lib && mkdir -p /opt/setupvps/lib && tar -xz -C /opt/setupvps/lib"
# Backup agent (optional): the hash of the token the customer's browser made (the token itself
# never reaches us) and their SSH public key, which backups are encrypted to.
if [ -n "${BACKUP_AGENT_HASH:-}" ]; then
  printf '%s\n' "$BACKUP_AGENT_HASH" \
    | "${SSH[@]}" "umask 077 && mkdir -p /etc/setupvps && cat > /etc/setupvps/agent-token.sha256"
  printf '%s\n' "$BACKUP_RECIPIENT" | "${SSH[@]}" "cat > /etc/setupvps/backup-recipient.pub"
  # The website the customer set up from, whose backups page may talk to the agent.
  printf '%s\n' "${BACKUP_ORIGIN:-}" | "${SSH[@]}" "cat > /etc/setupvps/agent-origins"
fi
"${SSH[@]}" "DOMAIN='$DOMAIN' PUBLIC_IP='$HOST' TZ='${TZ:-Etc/UTC}' bash '$REMOTE/install.sh'"
