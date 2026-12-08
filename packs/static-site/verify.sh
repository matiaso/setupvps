#!/usr/bin/env bash
# Proves the static-site pack works from the outside: the website is served over HTTPS, the
# admin signs in to File Browser, an uploaded page goes live, and wrong/default logins fail.
set -uo pipefail
: "${DOMAIN:?}" "${PASSWORD:?}" "${SERVER_IP:?}"
SITE="https://www.$DOMAIN" FILES="https://files.$DOMAIN"
fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }
code() { curl -sS -o /dev/null -w '%{http_code}' --max-time 20 "$@"; }

# Certificates can take a minute right after install.
for url in "$SITE/" "https://$DOMAIN/" "$FILES/"; do
  for _ in $(seq 1 36); do [ "$(code "$url")" = 200 ] && break; sleep 5; done
  [ "$(code "$url")" = 200 ] || fail "$url does not answer 200 over HTTPS"
  ok "$url answers over HTTPS"
done

login() { curl -sS --max-time 20 -o "$1" -w '%{http_code}' -H 'Content-Type: application/json' \
  --data "$(python3 -c 'import json,sys; print(json.dumps({"username": sys.argv[1], "password": sys.argv[2], "recaptcha": ""}))' "$2" "$3")" \
  "$FILES/api/login"; }
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT

[ "$(login "$tmp/bad" admin admin)" = 200 ] && fail "the default login admin/admin is accepted"
ok "default login admin/admin is rejected"
[ "$(login "$tmp/bad" admin "wrong-${PASSWORD}")" = 200 ] && fail "a wrong password is accepted"
ok "wrong password is rejected"

[ "$(login "$tmp/token" admin "$PASSWORD")" = 200 ] || fail "admin can't sign in with the generated password: $(cat "$tmp/token")"
TOKEN="$(cat "$tmp/token")"
[ "${#TOKEN}" -gt 20 ] || fail "login returned no token"
ok "admin signs in to File Browser"

# Main feature: a file uploaded in File Browser is live on the website.
name="verify-$RANDOM$RANDOM.html"
marker="setupvps verify $(date +%s) $RANDOM"
printf '<!doctype html><title>verify</title><p>%s</p>\n' "$marker" > "$tmp/page.html"
c="$(code -X POST -H "X-Auth: $TOKEN" --data-binary @"$tmp/page.html" "$FILES/api/resources/$name?override=true")"
[ "$c" = 200 ] || fail "upload through File Browser returned HTTP $c"
ok "uploaded $name through File Browser"

page="$(curl -fsS --max-time 20 "$SITE/$name")" || fail "$SITE/$name is not served"
[[ "$page" == *"$marker"* ]] || fail "$SITE/$name doesn't contain the uploaded content"
page="$(curl -fsS --max-time 20 "$SITE/${name%.html}")" || fail "$SITE/${name%.html} (clean URL) is not served"
[[ "$page" == *"$marker"* ]] || fail "clean URL serves the wrong content"
ok "the uploaded page is live at $SITE/$name (and without .html)"

listing="$(curl -fsS --max-time 20 -H "X-Auth: $TOKEN" "$FILES/api/resources/")" || fail "can't list files"
[[ "$listing" == *"$name"* ]] || fail "uploaded file missing from the File Browser listing"
ok "File Browser lists the uploaded file"

c="$(code -X DELETE -H "X-Auth: $TOKEN" "$FILES/api/resources/$name")"
[[ "$c" == 2* ]] || fail "delete through File Browser returned HTTP $c"
[ "$(code "$SITE/$name")" = 404 ] || fail "deleted page is still served"
ok "deleting the file takes it off the website"

[ "$(code "$FILES/api/resources/")" = 200 ] && fail "File Browser API answers without a login"
ok "File Browser API requires a login"
echo "all checks passed"
