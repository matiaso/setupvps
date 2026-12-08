#!/usr/bin/env bash
# Run by the backup agent after a backup from another server was restored here (cwd = the pack
# folder; OLD_DOMAIN, NEW_DOMAIN set). BookStack stores full links inside pages and images.
set -euo pipefail
for _ in $(seq 1 40); do
  docker compose -f caddy.yml -f compose.yml exec -T bookstack php /app/www/artisan --version >/dev/null 2>&1 && break; sleep 3
done
docker compose -f caddy.yml -f compose.yml exec -T bookstack \
  php /app/www/artisan bookstack:update-url "https://wiki.$OLD_DOMAIN" "https://wiki.$NEW_DOMAIN" --force >/dev/null
