#!/usr/bin/env bash
# Runs LOCALLY (or in the setupvps app). Gives the setup SSH access to a Servers Guru VPS:
#   1. gets a root password: ROOT_PW if given (e.g. from a rebuild), otherwise it resets
#      the root password through the API (replaces the current one),
#   2. logs in once with it and installs the deploy key,
#   3. verifies key login, then disables SSH password login.
#
#   SG_API_KEY=... ./bootstrap-ssh.sh <server-id> <ipv4>
#   or put the key in ~/.config/setupvps/sg.key (mode 600) and omit SG_API_KEY.
#   ROOT_PW=... ./bootstrap-ssh.sh <server-id> <ipv4>       no API call at all
#
# Optional env: DEPLOY_KEY (private key path), KNOWN_HOSTS (known_hosts file),
#               SSH_WAIT_TRIES (password-login attempts, 10 s apart; default 12),
#               BOOTSTRAP_FRESH_HOST=1 (server was just wiped: ignore host keys during the password
#                 login, since the old system may still answer for a moment; the new key is then
#                 recorded on first key login), EXTRA_AUTHORIZED_KEY (a public key to authorize too,
#                 e.g. the customer's own key generated in their browser)
set -euo pipefail

SERVER_ID="${1:?server id}"
HOST="${2:?server ipv4}"
KEY="${DEPLOY_KEY:-$HOME/.ssh/setupvps_deploy}"
TRIES="${SSH_WAIT_TRIES:-12}"
API=https://my.servers.guru/api
SSH_OPTS=(-o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new)
[ -n "${KNOWN_HOSTS:-}" ] && SSH_OPTS+=(-o "UserKnownHostsFile=$KNOWN_HOSTS")

[ -f "$KEY" ] || ssh-keygen -q -t ed25519 -N '' -C setupvps-deploy -f "$KEY"
PUB="$(cat "$KEY.pub")"

PW_OPTS=("${SSH_OPTS[@]}")
if [ "${BOOTSTRAP_FRESH_HOST:-}" = 1 ]; then
  PW_OPTS=(-o ConnectTimeout=10 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR)
elif ssh -i "$KEY" "${SSH_OPTS[@]}" -o BatchMode=yes "root@$HOST" true 2>/dev/null; then
  echo "Deploy key already works on $HOST"; exit 0
fi
EXTRA="${EXTRA_AUTHORIZED_KEY:-}"

if [ -z "${ROOT_PW:-}" ]; then
  KEY_FILE="${SG_API_KEY_FILE:-$HOME/.config/setupvps/sg.key}"
  if [ -z "${SG_API_KEY:-}" ] && [ -f "$KEY_FILE" ]; then
    SG_API_KEY="$(tr -d '[:space:]' < "$KEY_FILE")"
  fi
  : "${SG_API_KEY:?set SG_API_KEY, create $KEY_FILE, or pass ROOT_PW}"
  echo "Resetting root password of server $SERVER_ID through the Servers Guru API..."
  RESP="$(curl -fsS -X POST -H "X-API-KEY: $SG_API_KEY" "$API/servers/$SERVER_ID/rescue/password")"
  ROOT_PW="$(printf '%s' "$RESP" | python3 -c 'import json,sys; print(json.load(sys.stdin)["password"])')"
fi

ASKPASS="$(mktemp)"; trap 'rm -f "$ASKPASS"' EXIT
printf '#!/bin/sh\nprintf "%%s\\n" "$SETUP_ROOT_PW"\n' > "$ASKPASS"; chmod 700 "$ASKPASS"

# On a brand-new server, cloud-init's ssh step rewrites root's authorized_keys: wait for it to have
# run (at most 5 min) before adding our keys, or they can be wiped right after.
echo "Installing deploy key (retrying until the server accepts the root password)..."
for i in $(seq 1 "$TRIES"); do
  if SETUP_ROOT_PW="$ROOT_PW" SSH_ASKPASS="$ASKPASS" SSH_ASKPASS_REQUIRE=force DISPLAY=: \
     ssh "${PW_OPTS[@]}" -o PubkeyAuthentication=no -o PreferredAuthentications=password,keyboard-interactive \
         -o NumberOfPasswordPrompts=1 \
         "root@$HOST" "timeout 300 sh -c 'while command -v cloud-init >/dev/null && [ ! -e /var/lib/cloud/instance/sem/config_ssh ]; do sleep 2; done'; umask 077; mkdir -p ~/.ssh; for k in '$PUB' '$EXTRA'; do [ -n \"\$k\" ] && { grep -qxF \"\$k\" ~/.ssh/authorized_keys 2>/dev/null || echo \"\$k\" >> ~/.ssh/authorized_keys; }; done; true" </dev/null; then
    break
  fi
  [ "$i" -eq "$TRIES" ] && { echo "password login never succeeded" >&2; exit 1; }
  sleep 10
done
unset ROOT_PW SETUP_ROOT_PW

ssh -i "$KEY" "${SSH_OPTS[@]}" -o BatchMode=yes "root@$HOST" 'cat > /etc/ssh/sshd_config.d/00-setupvps.conf <<EOF
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin prohibit-password
EOF
sshd -t && (systemctl reload ssh 2>/dev/null || systemctl reload sshd)'
echo "Key login works and password login is disabled on $HOST"
