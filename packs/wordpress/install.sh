#!/usr/bin/env bash
# WordPress + MariaDB behind Caddy, installed and ready to log in.
set -euo pipefail
. "$(dirname "$0")/../lib/base.sh"
APP=/opt/wordpress
HOME_URL="https://$DOMAIN"

prepare_server
start_apps

log "Configuring"
wait_http http://wordpress/wp-login.php
# The wordpress container copies WordPress and writes wp-config.php on first start.
for _ in $(seq 1 60); do [ -f "$APP/wordpress/wp-config.php" ] && break; sleep 2; done
wp() { dc --profile tools run --rm -T cli wp "$@"; }
for _ in $(seq 1 30); do wp db check >/dev/null 2>&1 && break; sleep 3; done   # MariaDB ready
if ! wp core is-installed >/dev/null 2>&1; then
  detail "Installing WordPress"
  wp core install --url="https://$DOMAIN" --title="My Site" --admin_user=admin \
    --admin_password="$ADMIN_PW" --admin_email="admin@$DOMAIN" --skip-email >/dev/null
  wp rewrite structure '/%postname%/' >/dev/null
fi
finish
