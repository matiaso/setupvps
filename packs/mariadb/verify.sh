#!/usr/bin/env bash
# Proves the mariadb pack works from the outside: MariaDB accepts the generated root password over
# TLS with a trusted certificate for db.<domain>, refuses unencrypted, wrong-password and
# empty-password logins, can create and query a database, and Adminer signs in and runs SQL.
# Needs only python3 and curl (a tiny MySQL protocol client is embedded below).
set -uo pipefail
: "${DOMAIN:?}" "${PASSWORD:?}" "${SERVER_IP:?}"
ADM="https://adminer.$DOMAIN" DB="db.$DOMAIN"
fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }
code() { curl -sS -o /dev/null -w '%{http_code}' --max-time 20 "$@"; }
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/myq.py" <<'PY'
# myq.py tls|plain HOST USER PASSWORD [DB] -- reads one SQL statement per line on stdin, prints
# the rows of the last one tab-separated. Exit 1 with "ERR <code>: <message>" on a server error.
import hashlib, os, socket, ssl, struct, sys

class ServerError(Exception):
    pass

class Conn:
    def __init__(self, sock):
        self.s, self.seq = sock, 0
    def read(self):
        hdr = self._recv(4)
        n = hdr[0] | hdr[1] << 8 | hdr[2] << 16
        self.seq = (hdr[3] + 1) & 0xFF
        return self._recv(n)
    def _recv(self, n):
        b = b""
        while len(b) < n:
            c = self.s.recv(n - len(b))
            if not c:
                raise ServerError("connection closed by the server")
            b += c
        return b
    def write(self, payload):
        self.s.sendall(struct.pack("<I", len(payload))[:3] + bytes([self.seq]) + payload)
        self.seq = (self.seq + 1) & 0xFF

def err(p):
    code = struct.unpack("<H", p[1:3])[0]
    msg = p[9:] if p[3:4] == b"#" else p[3:]
    return ServerError(f"ERR {code}: {msg.decode(errors='replace')}")

def native(password, salt):
    if not password:
        return b""
    h1 = hashlib.sha1(password.encode()).digest()
    h2 = hashlib.sha1(salt + hashlib.sha1(h1).digest()).digest()   # SHA1(salt + SHA1(SHA1(pw)))
    return bytes(a ^ b for a, b in zip(h1, h2))

def lenenc(p, i):
    c = p[i]
    if c < 0xFB: return c, i + 1
    if c == 0xFB: return None, i + 1
    if c == 0xFC: return struct.unpack("<H", p[i+1:i+3])[0], i + 3
    if c == 0xFD: return int.from_bytes(p[i+1:i+4], "little"), i + 4
    return struct.unpack("<Q", p[i+1:i+9])[0], i + 9

def connect(mode, host, user, password, db=None):
    sock = socket.create_connection((host, 3306), timeout=15)
    c = Conn(sock)
    p = c.read()
    if p[0] == 0xFF:
        raise err(p)
    i = p.index(b"\0", 1) + 1          # protocol version, server version
    i += 4                              # connection id
    salt = p[i:i+8]; i += 9             # auth data part 1 + filler
    caps = struct.unpack("<H", p[i:i+2])[0]; i += 2
    i += 3                              # charset, status
    caps |= struct.unpack("<H", p[i:i+2])[0] << 16; i += 2
    alen = p[i]; i += 11
    part2 = max(13, alen - 8)
    salt += p[i:i+part2].rstrip(b"\0"); i += part2
    CLIENT = 0x1 | 0x200 | 0x2000 | 0x8000 | 0x20000 | 0x80000   # long pw, 4.1, transactions, secure conn, multi results, plugin auth
    if db: CLIENT |= 0x8
    if mode == "tls":
        if not caps & 0x800:
            raise ServerError("the server doesn't offer TLS")
        CLIENT |= 0x800
        c.write(struct.pack("<IIB", CLIENT, 1 << 24, 45) + b"\0" * 23)
        ctx = ssl.create_default_context()   # the system's trusted CAs, hostname checked
        c.s = ctx.wrap_socket(sock, server_hostname=host)
    auth = native(password, salt[:20])
    resp = struct.pack("<IIB", CLIENT, 1 << 24, 45) + b"\0" * 23 + user.encode() + b"\0"
    resp += bytes([len(auth)]) + auth
    if db: resp += db.encode() + b"\0"
    resp += b"mysql_native_password\0"
    c.write(resp)
    p = c.read()
    if p[0] == 0xFE:                    # auth switch
        j = p.index(b"\0", 1)
        plugin = p[1:j].decode()
        if plugin != "mysql_native_password":
            raise ServerError(f"the account uses auth plugin {plugin}, which this checker doesn't speak")
        c.write(native(password, p[j+1:].rstrip(b"\0")[:20]))
        p = c.read()
    if p[0] == 0xFF:
        raise err(p)
    if p[0] != 0x00:
        raise ServerError(f"unexpected auth reply {p[:1].hex()}")
    return c

def query(c, sql):
    c.seq = 0
    c.write(b"\x03" + sql.encode())
    p = c.read()
    if p[0] == 0xFF: raise err(p)
    if p[0] == 0x00: return []
    ncols, _ = lenenc(p, 0)
    for _ in range(ncols): c.read()
    p = c.read()                        # EOF after the column definitions
    rows = []
    while True:
        p = c.read()
        if p[0] == 0xFF: raise err(p)
        if p[0] == 0xFE and len(p) < 9: return rows
        i, row = 0, []
        for _ in range(ncols):
            n, i = lenenc(p, i)
            if n is None: row.append("NULL")
            else: row.append(p[i:i+n].decode(errors="replace")); i += n
        rows.append(row)

try:
    mode, host, user, password = sys.argv[1:5]
    c = connect(mode, host, user, password, sys.argv[5] if len(sys.argv) > 5 else None)
    rows = []
    for line in sys.stdin.read().splitlines():
        if line.strip():
            rows = query(c, line)
    for r in rows:
        print("\t".join(r))
except ServerError as e:
    print(e, file=sys.stderr); sys.exit(1)
except (OSError, ssl.SSLError) as e:
    print(f"connection error: {e}", file=sys.stderr); sys.exit(2)
PY
my() { python3 -I "$tmp/myq.py" "$@"; }   # my tls|plain USER PASSWORD [DB] <<< "SQL"

# --- MariaDB on db.<domain>:3306 ----------------------------------------------------------------
for _ in $(seq 1 36); do my tls "$DB" root "$PASSWORD" <<< "SELECT 1" >/dev/null 2>&1 && break; sleep 5; done
v="$(my tls "$DB" root "$PASSWORD" <<< "SELECT VERSION()" 2>&1)" || fail "root can't connect over TLS with a verified certificate for $DB: $v"
ok "MariaDB $v accepts root with the generated password over TLS, certificate trusted for $DB"
r="$(my tls "$DB" root "$PASSWORD" <<< "SELECT @@require_secure_transport" 2>&1)"
[ "$r" = 1 ] || fail "require_secure_transport is '$r'"
out="$(my plain "$DB" root "$PASSWORD" <<< "SELECT 1" 2>&1)" && fail "an unencrypted connection from the internet is accepted"
[[ "$out" == *"insecure transport"* ]] || fail "unexpected error for an unencrypted connection: $out"
ok "unencrypted connections are refused by the server"
out="$(my tls "$DB" root "wrong-$PASSWORD" <<< "SELECT 1" 2>&1)" && fail "a wrong password is accepted"
[[ "$out" == "ERR 1045"* ]] || fail "unexpected error for a wrong password: $out"
ok "wrong password is rejected"
out="$(my tls "$DB" root "" <<< "SELECT 1" 2>&1)" && fail "root without a password is accepted"
[[ "$out" == "ERR 1045"* ]] || fail "unexpected error for an empty password: $out"
ok "root without a password is rejected"
n="$(my tls "$DB" root "$PASSWORD" <<< "SELECT COUNT(*) FROM mysql.global_priv WHERE User = ''")" || fail "can't list accounts"
[ "$n" = 0 ] || fail "$n anonymous accounts exist"
ok "no anonymous accounts"

name="verify_$RANDOM$RANDOM"
r="$(my tls "$DB" root "$PASSWORD" <<SQL 2>&1
CREATE DATABASE $name
CREATE TABLE $name.t (v VARCHAR(20))
INSERT INTO $name.t VALUES ('hello')
SELECT v FROM $name.t
SQL
)" || fail "can't create a database and write and read a table: $r"
d="$(my tls "$DB" root "$PASSWORD" <<< "DROP DATABASE $name" 2>&1)" || fail "can't drop the test database: $d"
[ "$r" = hello ] || fail "read back '$r'"
ok "created a database, wrote and read a table, dropped it"

# --- Adminer on adminer.<domain> -----------------------------------------------------------------
for _ in $(seq 1 36); do [ "$(code "$ADM/")" = 200 ] && break; sleep 5; done
[ "$(code "$ADM/")" = 200 ] || fail "Adminer doesn't answer over HTTPS"
ok "Adminer answers over HTTPS"
token() { python3 -I -c 'import re,sys; m=re.search(r"name=.token. value=.([^\x27\"]+)", sys.stdin.read()); print(m.group(1) if m else "")'; }
SRV="$ADM/?server=mariadb&username=root"
adm_login() {   # adm_login PASSWORD -> 0 if signed in
  rm -f "$tmp/jar"
  local tok
  tok="$(curl -fsS --max-time 20 -c "$tmp/jar" -b "$tmp/jar" "$ADM/" | token)"
  [ -n "$tok" ] || { echo "no login token on Adminer's page" >&2; return 2; }
  curl -sS --max-time 30 -c "$tmp/jar" -b "$tmp/jar" -o /dev/null \
    --data-urlencode "auth[driver]=server" --data-urlencode "auth[server]=mariadb" \
    --data-urlencode "auth[username]=root" --data-urlencode "auth[password]=$1" \
    --data-urlencode "auth[db]=" --data-urlencode "token=$tok" "$ADM/"
  [ "$(code -c "$tmp/jar" -b "$tmp/jar" "$SRV")" = 200 ]
}
adm_login "wrong-$PASSWORD" && fail "Adminer accepts a wrong password"
ok "Adminer rejects a wrong password"
adm_login "$PASSWORD" || fail "root can't sign in to Adminer"
ok "root signs in to Adminer"
tok="$(curl -fsS --max-time 20 -c "$tmp/jar" -b "$tmp/jar" "$SRV&sql=" | token)"
[ -n "$tok" ] || fail "no token on Adminer's SQL page"
page="$(curl -sS --max-time 30 -c "$tmp/jar" -b "$tmp/jar" --data-urlencode "query=SELECT CONCAT('adminer_', 'works') AS r, VARIABLE_VALUE AS c FROM information_schema.SESSION_STATUS WHERE VARIABLE_NAME = 'Ssl_cipher'" \
  --data-urlencode "limit=" --data-urlencode "token=$tok" "$SRV&sql=")"
[[ "$page" == *adminer_works* ]] || fail "Adminer's SQL command didn't return the result: $(printf '%s' "$page" | grep -o "class='error'[^<]*<[^<]*" | head -3)"
ok "Adminer runs SQL on MariaDB (over TLS: $(printf '%s' "$page" | grep -oE 'TLS_[A-Z0-9_]+|ECDHE[-A-Z0-9]+' | head -1))"
echo "all checks passed"
