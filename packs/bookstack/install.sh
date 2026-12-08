#!/usr/bin/env bash
# BookStack wiki with MariaDB, behind Caddy.
set -euo pipefail
. "$(dirname "$0")/../lib/base.sh"
APP=/opt/bookstack
HOME_URL="https://wiki.$DOMAIN"

prepare_server
# Laravel wants APP_KEY as "base64:<32 random bytes>"; generate it once.
mkdir -p "$APP/.secrets" && chmod 700 "$APP/.secrets"
[ -s "$APP/.secrets/app_key" ] || { echo "base64:$(openssl rand -base64 32)" > "$APP/.secrets/app_key"; chmod 600 "$APP/.secrets/app_key"; }
EXTRA_ENV="APP_KEY=$(cat "$APP/.secrets/app_key")"
start_apps

log "Configuring"
wait_http http://bookstack/login 900
# BookStack seeds admin@admin.com / "password". Turn that account into ours.
detail "Setting up the admin account"
dc exec -T bookstack php /app/www/artisan tinker --execute="
\$n = DB::table('users')->where('email', 'admin@admin.com')->update(['email' => 'admin@$DOMAIN', 'password' => Hash::make('$ADMIN_PW')]);
echo 'updated:' . \$n;" | grep -q 'updated:' || { echo "could not set the BookStack admin" >&2; exit 1; }
finish
