#!/usr/bin/env bash
# Proves the Ghost pack works from the outside: the blog answers over HTTPS, the owner signs in
# with the generated password, a published post appears on the blog, and the blog can't be
# claimed again (setup is done).
set -uo pipefail
: "${DOMAIN:?}" "${PASSWORD:?}" "${SERVER_IP:?}"
BLOG="https://blog.$DOMAIN" API="https://blog.$DOMAIN/ghost/api/admin"
fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }
code() { curl -sS -o /dev/null -w '%{http_code}' --max-time 20 "$@"; }
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
H=(-H "Origin: $BLOG" -H 'Content-Type: application/json' -H 'Accept-Version: v6.0')

for _ in $(seq 1 36); do [ "$(code "$BLOG/")" = 200 ] && break; sleep 5; done
[ "$(code "$BLOG/")" = 200 ] || fail "$BLOG/ does not answer 200 over HTTPS"
ok "the blog answers over HTTPS"

setup="$(curl -fsS --max-time 20 "${H[@]}" "$API/authentication/setup/")" || fail "setup status unavailable"
[[ "$setup" == *'"status":true'* ]] || fail "Ghost still offers its setup page: anyone could claim the blog ($setup)"
ok "the owner account exists (setup can't be claimed)"

login() { curl -sS --max-time 30 -c "$1" -o "$tmp/login.out" -w '%{http_code}' "${H[@]}" \
  --data "$(python3 -c 'import json,sys; print(json.dumps({"username": sys.argv[1], "password": sys.argv[2]}))' "$2" "$3")" "$API/session/"; }
[ "$(login "$tmp/bad" "admin@$DOMAIN" "wrong-$PASSWORD")" = 201 ] && fail "a wrong password is accepted"
ok "wrong password is rejected"
c="$(login "$tmp/jar" "admin@$DOMAIN" "$PASSWORD")"
[ "$c" = 201 ] || fail "the owner can't sign in (HTTP $c): $(head -c 300 "$tmp/login.out")"
me="$(curl -fsS --max-time 20 -b "$tmp/jar" "${H[@]}" "$API/users/me/")" || fail "signed-in session doesn't work"
[[ "$me" == *"admin@$DOMAIN"* ]] || fail "users/me doesn't return the owner"
ok "the owner signs in to Ghost Admin"

marker="setupvps verify $(date +%s) $RANDOM"
post="$(curl -fsS --max-time 30 -b "$tmp/jar" "${H[@]}" \
  --data "{\"posts\":[{\"title\":\"Verify $RANDOM\",\"html\":\"<p>$marker</p>\",\"status\":\"published\"}]}" \
  "$API/posts/?source=html")" || fail "creating a post failed"
read -r id slug < <(printf '%s' "$post" | python3 -c 'import json,sys; p=json.load(sys.stdin)["posts"][0]; print(p["id"], p["slug"])')
[ -n "${slug:-}" ] || fail "no post slug returned"
page=""; for _ in 1 2 3 4 5 6; do page="$(curl -fsS --max-time 20 "$BLOG/$slug/")" && [[ "$page" == *"$marker"* ]] && break; sleep 3; done
[[ "$page" == *"$marker"* ]] || fail "the published post isn't on the blog at $BLOG/$slug/"
ok "a published post is live at $BLOG/$slug/"
c="$(code -X DELETE -b "$tmp/jar" "${H[@]}" "$API/posts/$id/")"
[ "$c" = 204 ] || fail "deleting the post returned HTTP $c"
ok "the post can be deleted"

[ "$(code "${H[@]}" "$API/users/me/")" = 200 ] && fail "Ghost Admin API answers without a login"
ok "Ghost Admin API requires a login"
echo "all checks passed"
