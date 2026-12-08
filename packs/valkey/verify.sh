#!/usr/bin/env bash
# Proves the valkey pack works from the outside: Valkey on valkey.<domain>:6379 accepts the generated
# password over TLS with a trusted certificate (as user admin and password-only), refuses
# unauthenticated, wrong-password and unencrypted connections, keeps the internal port closed,
# stores, expires and queues data, and phpRedisAdmin signs in and shows a key written over TLS.
# Needs only python3 and curl (a tiny RESP client is embedded below).
set -uo pipefail
: "${DOMAIN:?}" "${PASSWORD:?}" "${SERVER_IP:?}"
ADM="https://admin.$DOMAIN" VK="valkey.$DOMAIN"
fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }
code() { curl -sS -o /dev/null -w '%{http_code}' --max-time 20 "$@"; }
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/resp.py" <<'PY'
# resp.py tls|plain HOST PORT -- reads one command per line on stdin (space-separated words, AUTH
# arguments come from $VK_USER/$VK_PASS when the line is just "AUTH"), prints each reply on its own
# line. Exit 1 on the first error reply ("ERR <message>"), 2 on a connection error.
import os, socket, ssl, sys

def enc(args):
    out = b"*%d\r\n" % len(args)
    for a in args:
        a = a.encode()
        out += b"$%d\r\n%s\r\n" % (len(a), a)
    return out

class R:
    def __init__(self, s): self.s, self.buf = s, b""
    def line(self):
        while b"\r\n" not in self.buf:
            c = self.s.recv(65536)
            if not c: raise ConnectionError("connection closed by the server")
            self.buf += c
        l, self.buf = self.buf.split(b"\r\n", 1)
        return l
    def n(self, k):
        while len(self.buf) < k + 2:
            c = self.s.recv(65536)
            if not c: raise ConnectionError("connection closed by the server")
            self.buf += c
        d, self.buf = self.buf[:k], self.buf[k+2:]
        return d
    def reply(self):
        l = self.line(); t, rest = l[:1], l[1:].decode(errors="replace")
        if t == b"+": return rest
        if t == b"-": raise RuntimeError(rest)
        if t == b":": return int(rest)
        if t == b"$":
            k = int(rest); return None if k < 0 else self.n(k).decode(errors="replace")
        if t == b"*":
            k = int(rest); return None if k < 0 else [self.reply() for _ in range(k)]
        raise ConnectionError(f"not a RESP reply: {l[:60]!r}")

mode, host, port = sys.argv[1], sys.argv[2], int(sys.argv[3])
try:
    s = socket.create_connection((host, port), timeout=15)
    if mode == "tls":
        s = ssl.create_default_context().wrap_socket(s, server_hostname=host)   # system CAs + hostname
    r = R(s)
    for line in sys.stdin.read().splitlines():
        if not line.strip(): continue
        args = line.split(" ")
        if args == ["AUTH"]:
            args = ["AUTH"] + ([os.environ["VK_USER"]] if os.environ.get("VK_USER") else []) + [os.environ.get("VK_PASS", "")]
        s.sendall(enc(args))
        v = r.reply()
        print(" ".join(map(str, v)) if isinstance(v, list) else v)
except RuntimeError as e:
    print(f"ERR {e}", file=sys.stderr); sys.exit(1)
except (OSError, ssl.SSLError, ConnectionError) as e:
    print(f"connection error: {e}", file=sys.stderr); sys.exit(2)
PY
vk() { python3 -I "$tmp/resp.py" "$@"; }                         # vk tls|plain HOST PORT <<< "CMDS"
va() { VK_USER="$1" VK_PASS="$2" vk tls "$VK" 6379; }            # va USER PASSWORD <<< "AUTH\nCMDS"

# --- Valkey on valkey.<domain>:6379 ----------------------------------------------------------------
for _ in $(seq 1 36); do printf 'AUTH\nPING\n' | va admin "$PASSWORD" >/dev/null 2>&1 && break; sleep 5; done
r="$(printf 'AUTH\nPING\n' | va admin "$PASSWORD" 2>&1)" || fail "user admin can't sign in over TLS with a verified certificate for $VK: $r"
[ "$r" = $'OK\nPONG' ] || fail "unexpected reply to AUTH/PING: $r"
info="$(printf 'AUTH\nINFO server\n' | va admin "$PASSWORD" 2>&1)" || fail "INFO failed: $info"
ver="$(printf '%s' "$info" | tr '\r' '\n' | sed -n 's/^valkey_version://p')"
[ -n "$ver" ] || fail "INFO doesn't report a Valkey version"
ok "Valkey $ver accepts user admin with the generated password over TLS, certificate trusted for $VK"
r="$(printf 'AUTH\nPING\n' | va "" "$PASSWORD" 2>&1)" || fail "password-only AUTH (user default) fails: $r"
ok "password-only AUTH (user default) works"

out="$(printf 'PING\n' | vk tls "$VK" 6379 2>&1)" && fail "commands work without signing in"
[[ "$out" == *NOAUTH* ]] || fail "unexpected reply without signing in: $out"
ok "commands without a password are refused (NOAUTH)"
out="$(printf 'AUTH\nPING\n' | va admin "wrong-$PASSWORD" 2>&1)" && fail "a wrong password is accepted for admin"
[[ "$out" == *WRONGPASS* ]] || fail "unexpected reply for a wrong password: $out"
out="$(printf 'AUTH\nPING\n' | va "" "wrong-$PASSWORD" 2>&1)" && fail "a wrong password is accepted for default"
[[ "$out" == *WRONGPASS* ]] || fail "unexpected reply for a wrong password (default): $out"
out="$(printf 'AUTH\nPING\n' | va default "" 2>&1)" && fail "an empty password is accepted"
ok "wrong and empty passwords are rejected"
out="$(printf 'PING\n' | vk plain "$VK" 6379 2>&1)" && fail "an unencrypted connection on 6379 gets answers: $out"
[[ "$out" == *PONG* || "$out" == *NOAUTH* ]] && fail "an unencrypted connection on 6379 gets answers: $out"
ok "unencrypted connections on 6379 get no answer"
out="$(printf 'PING\n' | timeout 25 python3 -I "$tmp/resp.py" plain "$SERVER_IP" 6380 2>&1)" && fail "the internal port 6380 is reachable from the internet"
[[ "$out" == *NOAUTH* || "$out" == *PONG* ]] && fail "the internal port 6380 answers from the internet"
ok "the internal plain-text port 6380 isn't reachable from the internet"

key="verify:$RANDOM$RANDOM"
r="$(va admin "$PASSWORD" 2>&1 <<CMDS
AUTH
SET $key hello_valkey EX 600
GET $key
TTL $key
DEL $key:q
LPUSH $key:q job1 job2
RPOP $key:q
INCR $key:n
INCR $key:n
CONFIG GET appendonly
CONFIG GET maxmemory-policy
CMDS
)" || fail "data commands failed: $r"
mapfile -t L <<< "$r"
[ "${L[1]}" = OK ] && [ "${L[2]}" = hello_valkey ] || fail "SET/GET returned: ${L[*]:1:2}"
[ "${L[3]}" -gt 0 ] 2>/dev/null && [ "${L[3]}" -le 600 ] || fail "TTL is '${L[3]}'"
[ "${L[5]}" = 2 ] && [ "${L[6]}" = job1 ] || fail "queue (LPUSH/RPOP) returned: ${L[*]:5:2}"
[ "${L[8]}" = 2 ] || fail "INCR returned ${L[8]}"
[ "${L[9]}" = "appendonly yes" ] || fail "persistence: ${L[9]}"
ok "SET/GET with expiry (TTL ${L[3]}s), a queue (LPUSH/RPOP) and counters work; ${L[9]}, ${L[10]}"

# --- phpRedisAdmin on admin.<domain> -----------------------------------------------------------------
for _ in $(seq 1 36); do [ "$(code "$ADM/login.php")" = 200 ] && break; sleep 5; done
[ "$(code "$ADM/login.php")" = 200 ] || fail "phpRedisAdmin doesn't answer over HTTPS"
ok "phpRedisAdmin answers over HTTPS"
[ "$(code "$ADM/index.php")" = 302 ] || fail "phpRedisAdmin's main page doesn't require a login"
adm_login() {   # adm_login PASSWORD -> 0 if signed in
  rm -f "$tmp/jar"
  local tok
  tok="$(curl -fsS --max-time 20 -c "$tmp/jar" -b "$tmp/jar" "$ADM/login.php" \
    | python3 -I -c 'import re,sys; m=re.search(r"name=\"csrf\" value=\"([0-9a-f]+)\"", sys.stdin.read()); print(m.group(1) if m else "")')"
  [ -n "$tok" ] || { echo "no csrf token on the login page" >&2; return 2; }
  curl -sS --max-time 30 -c "$tmp/jar" -b "$tmp/jar" -o /dev/null --data-urlencode "csrf=$tok" \
    --data-urlencode "username=admin" --data-urlencode "password=$1" "$ADM/login.php"
  [ "$(code -c "$tmp/jar" -b "$tmp/jar" "$ADM/index.php")" = 200 ]
}
adm_login "wrong-$PASSWORD" && fail "phpRedisAdmin accepts a wrong password"
ok "phpRedisAdmin rejects a wrong password"
adm_login "$PASSWORD" || fail "admin can't sign in to phpRedisAdmin"
ok "admin signs in to phpRedisAdmin"
page="$(curl -sS --max-time 30 -b "$tmp/jar" -G --data-urlencode "s=0" --data-urlencode "d=0" --data-urlencode "key=$key" "$ADM/view.php")"
[[ "$page" == *hello_valkey* ]] || fail "phpRedisAdmin doesn't show the key written over TLS: $(printf '%s' "$page" | head -c 300)"
ok "phpRedisAdmin shows the key written over TLS"

r="$(printf 'AUTH\nDEL %s %s:q %s:n\n' "$key" "$key" "$key" | va admin "$PASSWORD" 2>&1)" || fail "cleanup failed: $r"
echo "all checks passed"
