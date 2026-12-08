#!/usr/bin/env bash
# Proves the Backup Server pack works from the outside with a real restic client: admin signs in
# over HTTPS, a repository is created, a backup is made, restored and checked. Also checks that
# anonymous and wrong logins are rejected, that backups can't be deleted over the network
# (append-only) and that admin can't reach another user's folder (private repos).
set -uo pipefail
: "${DOMAIN:?}" "${PASSWORD:?}" "${SERVER_IP:?}"
URL="https://restic.$DOMAIN"
fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }
code() { curl -sS -o /dev/null -w '%{http_code}' --max-time 20 "$@"; }
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT

# restic client: the one on PATH, or the official 0.20.0 release (checksum pinned), cached.
RESTIC="$(command -v restic || true)"
if [ -z "$RESTIC" ]; then
  RESTIC="${XDG_CACHE_HOME:-$HOME/.cache}/setupvps-verify/restic-0.20.0"
  if [ ! -x "$RESTIC" ]; then
    mkdir -p "$(dirname "$RESTIC")"
    curl -fsSL --max-time 120 -o "$tmp/restic.bz2" \
      https://github.com/restic/restic/releases/download/v0.20.0/restic_0.20.0_linux_amd64.bz2 || fail "can't download restic"
    echo "0ccd9fa7885074a24603b051e01bf9bd8b5e45d6a1791e9d9887e9e9372107f7  $tmp/restic.bz2" | sha256sum -c --quiet - \
      || fail "restic download checksum mismatch"
    bzip2 -dc "$tmp/restic.bz2" > "$RESTIC.part" && chmod +x "$RESTIC.part" && mv "$RESTIC.part" "$RESTIC"
  fi
fi
ok "restic client: $("$RESTIC" version | head -1)"

for _ in $(seq 1 36); do [ "$(code "$URL/")" = 401 ] && break; sleep 5; done
[ "$(code "$URL/")" = 401 ] || fail "$URL/ does not answer over HTTPS with a login prompt (HTTP $(code "$URL/"))"
ok "the server answers over HTTPS and asks for a login"

[ "$(code "http://restic.$DOMAIN/")" = 308 ] || fail "plain HTTP is not redirected to HTTPS"
ok "plain HTTP redirects to HTTPS"

REPO_NAME="verify-$(date +%s)-$RANDOM"
[ "$(code -X POST "$URL/admin/$REPO_NAME/?create=true")" = 401 ] || fail "a repository can be created without a login"
[ "$(code -u "admin:" -X POST "$URL/admin/$REPO_NAME/?create=true")" = 401 ] || fail "an empty password is accepted"
[ "$(code -u "admin:wrong-$PASSWORD" -X POST "$URL/admin/$REPO_NAME/?create=true")" = 401 ] || fail "a wrong password is accepted"
ok "no login, an empty password and a wrong password are rejected"

c="$(code -u "admin:$PASSWORD" -X POST "$URL/someoneelse/$REPO_NAME/?create=true")"
case "$c" in 401|403|404) ;; *) fail "admin can create a repository in another user's folder (HTTP $c)" ;; esac
ok "admin can't reach another user's folder (HTTP $c)"

export RESTIC_REPOSITORY="rest:https://admin:$PASSWORD@restic.$DOMAIN/admin/$REPO_NAME"
export RESTIC_PASSWORD="verify-$RANDOM-$RANDOM-$RANDOM"
export RESTIC_CACHE_DIR="$tmp/cache"

"$RESTIC" init >"$tmp/out" 2>&1 || fail "restic init failed: $(tail -5 "$tmp/out")"
ok "admin signs in and creates a repository"

mkdir -p "$tmp/src/sub"
head -c 3000000 /dev/urandom > "$tmp/src/random.bin"
echo "hello from setupvps verify $REPO_NAME" > "$tmp/src/sub/hello.txt"
"$RESTIC" backup --host verify "$tmp/src" >"$tmp/out" 2>&1 || fail "restic backup failed: $(tail -5 "$tmp/out")"
"$RESTIC" snapshots --json >"$tmp/snaps" 2>"$tmp/out" || fail "can't list snapshots: $(tail -5 "$tmp/out")"
SNAP="$(python3 -c 'import json,sys; s=json.load(open(sys.argv[1])); print(s[0]["short_id"] if len(s)==1 else "")' "$tmp/snaps")"
[ -n "$SNAP" ] || fail "expected one snapshot, got: $(head -c 300 "$tmp/snaps")"
ok "backup uploaded (snapshot $SNAP)"

"$RESTIC" restore latest --target "$tmp/restore" >"$tmp/out" 2>&1 || fail "restic restore failed: $(tail -5 "$tmp/out")"
diff -r "$tmp/src" "$tmp/restore$tmp/src" >/dev/null || fail "restored files differ from the originals"
ok "restore gives back identical files"

"$RESTIC" check --read-data >"$tmp/out" 2>&1 || fail "restic check failed: $(tail -5 "$tmp/out")"
ok "repository check (with data) passes"

"$RESTIC" forget "$SNAP" >"$tmp/out" 2>&1 && fail "a snapshot could be deleted over the network (not append-only)"
"$RESTIC" snapshots --no-lock --json >"$tmp/snaps" 2>/dev/null
python3 -c 'import json,sys; sys.exit(0 if len(json.load(open(sys.argv[1])))==1 else 1)' "$tmp/snaps" \
  || fail "the snapshot is gone after a refused forget"
ok "deleting a snapshot is refused and the backup stays (append-only)"

echo "all checks passed"
