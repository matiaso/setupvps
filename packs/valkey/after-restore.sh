#!/usr/bin/env bash
# Run by the backup agent after a backup from another server was restored here (cwd = the pack
# folder). The restored TLS certificate is for the old address: switch to this server's.
set -euo pipefail
for _ in $(seq 1 60); do
  [ -n "$(find caddy/data/caddy/certificates -name "valkey.$NEW_DOMAIN.crt" 2>/dev/null)" ] && break; sleep 5
done
./sync-cert.sh >/dev/null
echo "NOTE: Valkey is now at valkey.$NEW_DOMAIN: update the host in your apps' connection settings."
