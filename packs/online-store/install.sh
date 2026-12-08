#!/usr/bin/env bash
# Online store: WordPress + WooCommerce (Storefront theme, store pages) with MariaDB, a Valkey
# object cache and a real cron, behind Caddy. Ends with an admin login and a store ready to set up.
set -euo pipefail
. "$(dirname "$0")/../lib/base.sh"
APP=/opt/online-store
HOME_URL="https://$DOMAIN"
EXTRA_FILES="php-uploads.ini"

prepare_server
start_apps

log "Configuring"
wait_http http://wordpress/wp-login.php
# The wordpress container copies WordPress and writes wp-config.php on first start.
for _ in $(seq 1 60); do [ -f "$APP/wordpress/wp-config.php" ] && break; sleep 2; done
wp() { dc --profile tools run --rm -T cli wp "$@"; }
# use plugin|theme NAME: install it from wordpress.org if needed and activate it. Retries: a download
# can fail on a busy network, and WordPress's cached theme list can miss a theme installed a moment ago.
use() {
  local out=""
  for _ in 1 2 3 4; do
    if wp "$1" is-installed "$2" 2>/dev/null; then
      out="$(wp "$1" activate "$2" 2>&1)" && return 0
      wp eval 'wp_clean_themes_cache(); wp_clean_plugins_cache();' >/dev/null 2>&1 || true
    else
      out="$(wp "$1" install "$2" --activate 2>&1)" && return 0
    fi
    sleep 5
  done
  echo "could not install the $2 $1: $(printf '%s' "$out" | grep -E 'Error|Warning' | tail -2)" >&2; exit 1
}
fresh=""
if ! wp core is-installed >/dev/null 2>&1; then
  fresh=1
  detail "Installing WordPress"
  wp core install --url="https://$DOMAIN" --title="My Store" --admin_user=admin \
    --admin_password="$ADMIN_PW" --admin_email="admin@$DOMAIN" --skip-email >/dev/null
  wp rewrite structure '/%postname%/' >/dev/null
fi
detail "Installing WooCommerce and the Storefront theme"
use plugin woocommerce
use theme storefront
detail "Creating the store pages"
# Shop, Cart, Checkout and My account (WooCommerce skips the ones that exist).
wp eval 'WC_Install::install(); WC_Install::create_pages();' >/dev/null
# A new store starts in "coming soon" mode: visitors see a holding page until you launch it
# (WooCommerce → Settings → Site visibility); you, signed in, see the real store.
if [ -n "$fresh" ]; then   # first install only: a re-run keeps the customer's choice
  wp option update woocommerce_coming_soon yes --quiet
  wp option update woocommerce_store_pages_only no --quiet   # the whole site, not just the shop pages
fi
detail "Turning on the object cache"
use plugin redis-cache
wp redis enable --force >/dev/null 2>&1 || true
wp redis status 2>/dev/null | grep -q 'Status: Connected' || detail "The object cache isn't connected; the store works without it"
wp rewrite flush --quiet
finish
