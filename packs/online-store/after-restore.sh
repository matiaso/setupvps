#!/usr/bin/env bash
# Run by the backup agent after a backup from another server was restored here (cwd = the pack
# folder; OLD_DOMAIN, NEW_DOMAIN set). WordPress keeps its address in the database.
set -euo pipefail
wp() { docker compose -f caddy.yml -f compose.yml --profile tools run --rm -T cli wp "$@"; }
for _ in $(seq 1 40); do wp db check >/dev/null 2>&1 && break; sleep 3; done
wp search-replace "$OLD_DOMAIN" "$NEW_DOMAIN" --all-tables --precise --skip-columns=guid --quiet
wp cache flush >/dev/null 2>&1 || true
