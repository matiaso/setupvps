#!/usr/bin/env bash
# Invoice Ninja (php-fpm + queue workers) with MariaDB and Valkey; Caddy serves it.
set -euo pipefail
. "$(dirname "$0")/../lib/base.sh"
APP=/opt/invoiceninja
HOME_URL="https://invoice.$DOMAIN"

prepare_server
# Laravel APP_KEY: "base64:<32 random bytes>", generated once.
mkdir -p "$APP/.secrets" && chmod 700 "$APP/.secrets"
[ -s "$APP/.secrets/app_key" ] || { echo "base64:$(openssl rand -base64 32)" > "$APP/.secrets/app_key"; chmod 600 "$APP/.secrets/app_key"; }
EXTRA_ENV="APP_KEY=$(cat "$APP/.secrets/app_key")"
start_apps

log "Configuring"
detail "Setting up the database and your account (first start takes a few minutes)"
for _ in $(seq 1 120); do
  dc logs app 2>&1 | grep -qE "Production setup completed|Initialization failed" && break
  sleep 5
done
accounts="$(dc exec -T -u www-data app php artisan tinker --execute='echo App\Models\User::count();' 2>/dev/null | tail -1 | tr -d '\r')"
[ "${accounts:-0}" -ge 1 ] || { echo "Invoice Ninja did not create the account" >&2; dc logs --tail=30 app >&2; exit 1; }
finish
