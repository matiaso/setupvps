#!/usr/bin/env bash
# Proves the online-store pack works from the outside: the admin signs in with the generated
# password, WooCommerce creates a product, the product page shows it and it goes into the cart,
# visitors see the "coming soon" page until the store is launched, and wrong logins fail.
set -uo pipefail
: "${DOMAIN:?}" "${PASSWORD:?}" "${SERVER_IP:?}"
URL="https://$DOMAIN"
fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }
code() { curl -sS -o /dev/null -w '%{http_code}' --max-time 30 "$@"; }
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT

for _ in $(seq 1 36); do [ "$(code "$URL/wp-login.php")" = 200 ] && break; sleep 5; done
[ "$(code "$URL/wp-login.php")" = 200 ] || fail "$URL/wp-login.php does not answer 200 over HTTPS"
ok "the store answers over HTTPS"

login() {   # login JAR PASSWORD -> 0 if WordPress set its logged-in cookie
  curl -sS --max-time 30 -o /dev/null -c "$1" -b "wordpress_test_cookie=WP%20Cookie%20check" \
    --data-urlencode log=admin --data-urlencode "pwd=$2" --data-urlencode testcookie=1 \
    --data-urlencode "redirect_to=$URL/wp-admin/" "$URL/wp-login.php"
  grep -q 'wordpress_logged_in' "$1"
}
login "$tmp/bad" "wrong-$PASSWORD" && fail "a wrong password is accepted"
ok "wrong password is rejected"
login "$tmp/jar" "$PASSWORD" || fail "admin can't sign in with the generated password"
dash="$(curl -sS --max-time 30 -b "$tmp/jar" "$URL/wp-admin/")"
[[ "$dash" == *woocommerce* ]] || fail "the dashboard doesn't show WooCommerce"
ok "admin signs in; WooCommerce is active"

NONCE="$(curl -fsS --max-time 30 -b "$tmp/jar" "$URL/wp-admin/admin-ajax.php?action=rest-nonce")" || fail "no REST nonce"
api() { curl -sS --max-time 60 -b "$tmp/jar" -H "X-WP-Nonce: $NONCE" -H 'Content-Type: application/json' "$@"; }
name="Verify product $RANDOM$RANDOM"
r="$(api --data "{\"name\":\"$name\",\"type\":\"simple\",\"regular_price\":\"19.90\",\"status\":\"publish\"}" "$URL/wp-json/wc/v3/products")"
read -r id link < <(printf '%s' "$r" | python3 -c 'import json,sys; p=json.load(sys.stdin); print(p["id"], p["permalink"])' 2>/dev/null)
[ -n "${id:-}" ] || fail "creating a product failed: ${r:0:300}"
ok "created a product through WooCommerce (id $id)"

page="$(curl -sS --max-time 30 -b "$tmp/jar" "$link")"
[[ "$page" == *"$name"* && "$page" == *"19.90"* ]] || fail "the product page doesn't show the product and its price ($link)"
ok "the product page shows it with its price"
shop="$(curl -sS --max-time 30 -b "$tmp/jar" "$URL/shop/")"
[[ "$shop" == *"$name"* ]] || fail "the shop page doesn't list the product"
ok "the shop page lists it"

# Cart, through WooCommerce's Store API (what the cart and checkout blocks use).
curl -sS --max-time 30 -b "$tmp/jar" -c "$tmp/jar" -D "$tmp/h" -o /dev/null "$URL/wp-json/wc/store/v1/cart"
SN="$(tr -d '\r' < "$tmp/h" | sed -n 's/^[Nn]once: //p' | head -1)"
[ -n "$SN" ] || fail "the Store API gave no nonce"
r="$(curl -sS --max-time 30 -b "$tmp/jar" -c "$tmp/jar" -H "Nonce: $SN" -H 'Content-Type: application/json' \
  --data "{\"id\":$id,\"quantity\":2}" "$URL/wp-json/wc/store/v1/cart/add-item")"
n="$(printf '%s' "$r" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("items_count", 0))' 2>/dev/null)"
[ "${n:-0}" = 2 ] || fail "adding the product to the cart failed: ${r:0:300}"
total="$(printf '%s' "$r" | python3 -c 'import json,sys; t=json.load(sys.stdin)["totals"]; print(int(t["total_items"]) / 10 ** t["currency_minor_unit"])')"
[ "$total" = 39.8 ] || fail "cart total is $total, expected 39.8"
ok "2 × the product go into the cart (total $total)"

home="$(curl -sS --max-time 30 "$URL/")"; shop="$(curl -sS --max-time 30 "$URL/shop/")"
[[ "${home,,}" == *"coming soon"* ]] || fail "visitors see the home page before the store is launched"
[[ "${shop,,}" == *"coming soon"* && "$shop" != *"$name"* ]] || fail "visitors see the shop before the store is launched"
ok "visitors see the coming-soon page until the store is launched"

r="$(api -X DELETE "$URL/wp-json/wc/v3/products/$id?force=true")"
[[ "$r" == *"\"id\":$id"* ]] || fail "deleting the test product failed: ${r:0:200}"
ok "test product deleted"
[ "$(code "$URL/wp-json/wc/v3/products")" = 401 ] || fail "the WooCommerce API answers without a login"
ok "the WooCommerce API requires a login"
echo "all checks passed"
