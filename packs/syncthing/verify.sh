#!/usr/bin/env bash
# Proves the Syncthing pack works from the outside: the web GUI needs a login and rejects wrong or
# empty passwords, admin signs in over HTTPS with the generated password, both sync listeners
# (TCP + QUIC) are up, the sync port answers from the internet with this node's device
# certificate, a new device connecting over the internet shows up as asking to connect, and a
# folder can be added and scanned.
set -uo pipefail
: "${DOMAIN:?}" "${PASSWORD:?}" "${SERVER_IP:?}"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT

# A throwaway device certificate, like a new Syncthing install would make.
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 -subj /CN=syncthing \
  -keyout "$tmp/key.pem" -out "$tmp/cert.pem" >/dev/null 2>&1 || { echo "FAIL: openssl couldn't make a test certificate" >&2; exit 1; }

exec python3 -I - "$DOMAIN" "$PASSWORD" "$SERVER_IP" "$tmp/cert.pem" "$tmp/key.pem" <<'PY'
import base64, hashlib, http.cookiejar, json, random, socket, ssl, struct, sys, time
import urllib.error, urllib.request

domain, password, server_ip, cert, key = sys.argv[1:]
URL = f"https://sync.{domain}"

def fail(msg):
    print(f"FAIL: {msg}", file=sys.stderr); sys.exit(1)
def ok(msg):
    print(f"ok: {msg}")

jar = http.cookiejar.CookieJar()
opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(jar))

def csrf_headers():
    # Older Syncthing versions want the CSRF cookie echoed back as a header; harmless otherwise.
    return {f"X-{c.name}": c.value for c in jar if c.name.startswith("CSRF-Token-")}

def req(method, path, body=None, auth=True):
    data = json.dumps(body).encode() if body is not None else None
    headers = {"Content-Type": "application/json"} if data is not None else {}
    if auth:
        headers.update(csrf_headers())
    r = urllib.request.Request(URL + path, data=data, method=method, headers=headers)
    try:
        with (opener if auth else urllib.request.build_opener()).open(r, timeout=30) as resp:
            return resp.status, resp.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()
    except (urllib.error.URLError, OSError) as e:
        return 0, str(e).encode()

def norm(device_id):
    """Device ID without dashes and Luhn check characters = base32(sha256(cert DER))."""
    s = device_id.replace("-", "").upper()
    return "".join(s[i:i + 13] for i in range(0, 56, 14))

def cert_id(der):
    return base64.b32encode(hashlib.sha256(der).digest()).decode().rstrip("=")

# 1. The GUI answers over HTTPS.
for _ in range(36):
    code, _body = req("GET", "/", auth=False)
    if code == 200:
        break
    time.sleep(5)
else:
    fail(f"{URL}/ does not answer 200 over HTTPS (last: {code})")
ok("the web GUI answers over HTTPS")

# 2. Nothing works without a login; wrong and empty passwords are rejected.
code, _ = req("GET", "/rest/system/status", auth=False)
if code not in (401, 403):
    fail(f"the REST API answers without a login (HTTP {code})")
ok("the API requires a login")
req("GET", "/")   # picks up the CSRF cookie on versions that use one
for user, pw, what in (("admin", "wrong-" + password, "a wrong password"),
                       ("admin", "", "an empty password"),
                       ("", "", "an empty login (Syncthing's default)")):
    code, _ = req("POST", "/rest/noauth/auth/password", {"username": user, "password": pw, "stayLoggedIn": False})
    if 200 <= code < 300:
        fail(f"{what} is accepted (HTTP {code})")
    code, _ = req("GET", "/rest/system/status")
    if code == 200:
        fail(f"the API answers after signing in with {what}")
ok("wrong, empty and default logins are rejected")
code, body = req("POST", "/rest/noauth/auth/password", {"username": "admin", "password": password, "stayLoggedIn": False})
if not 200 <= code < 300:
    fail(f"admin can't sign in (HTTP {code}): {body[:300]!r}")
code, body = req("GET", "/rest/system/status")
if code != 200:
    fail(f"the API refuses the signed-in admin (HTTP {code}): {body[:300]!r}")
status = json.loads(body)
my_id = status["myID"]
code, body = req("GET", "/rest/system/version")
version = json.loads(body).get("version", "?") if code == 200 else "?"
ok(f"admin signs in (Syncthing {version}, device {my_id})")

# 3. Both sync listeners are up.
services = status.get("connectionServiceStatus", {})
for proto in ("tcp", "quic"):
    found = [(addr, s) for addr, s in services.items() if addr.startswith(proto + "://") and ":22000" in addr]
    if not found:
        fail(f"no {proto} listener on port 22000: {services}")
    for addr, s in found:
        if s.get("error"):
            fail(f"the {addr} listener has an error: {s['error']}")
ok("TCP and QUIC sync listeners are running on port 22000")

# 4. The sync port answers from the internet with this node's certificate, and a new device that
#    connects shows up as asking to connect (what the customer accepts in the GUI).
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
ctx.check_hostname = False
ctx.verify_mode = ssl.CERT_NONE   # Syncthing devices use self-signed certs; we check the device ID instead
ctx.minimum_version = ssl.TLSVersion.TLSv1_3
ctx.load_cert_chain(cert, key)
ctx.set_alpn_protocols(["bep/1.0"])
name = f"setupvps-verify-{random.randint(1000, 9999)}"
with open(cert) as f:
    our_der = ssl.PEM_cert_to_DER_cert(f.read())
our_id = cert_id(our_der)

def pb_str(field, s):
    b = s.encode()
    return bytes([field << 3 | 2, len(b)]) + b

hello = pb_str(1, name) + pb_str(2, "syncthing") + pb_str(3, "v2.0.0")
try:
    with socket.create_connection((server_ip, 22000), timeout=20) as raw:
        with ctx.wrap_socket(raw) as tls:
            peer = tls.getpeercert(binary_form=True)
            if cert_id(peer) != norm(my_id):
                fail(f"port 22000 presents a different device certificate ({cert_id(peer)})")
            ok(f"port 22000 answers from the internet with device {my_id}")
            tls.sendall(struct.pack(">IH", 0x2EA7D90B, len(hello)) + hello)
            head = b""
            while len(head) < 6:
                chunk = tls.recv(6 - len(head))
                if not chunk:
                    break
                head += chunk
            if len(head) == 6 and struct.unpack(">I", head[:4])[0] == 0x2EA7D90B:
                ok("the node answered the sync protocol handshake")
            else:
                fail(f"no sync protocol handshake from the node ({head!r})")
except (OSError, ssl.SSLError) as e:
    fail(f"can't open a sync connection to {server_ip}:22000: {e}")

pending = {}
for _ in range(15):
    code, body = req("GET", "/rest/cluster/pending/devices")
    if code == 200:
        pending = json.loads(body) or {}
        if any(norm(d) == our_id for d in pending):
            break
    time.sleep(2)
match = [d for d in pending if norm(d) == our_id]
if not match:
    fail(f"the test device didn't show up as asking to connect (pending: {list(pending)})")
ok(f"a new device connecting over the internet shows up in the GUI as asking to connect ({pending[match[0]].get('name')})")
code, _ = req("DELETE", f"/rest/cluster/pending/devices?device={match[0]}")
if not 200 <= code < 300:
    fail(f"couldn't dismiss the test device (HTTP {code})")
ok("test device dismissed")

# 5. A folder can be added, is scanned and becomes idle, and can be removed again.
fid = f"verify-{random.randint(100000, 999999)}"
code, body = req("POST", "/rest/config/folders", {"id": fid, "label": "setupvps verify", "path": f"/var/syncthing/{fid}",
                                                  "type": "sendreceive", "devices": [{"deviceID": my_id}]})
if not 200 <= code < 300:
    fail(f"adding a folder returned HTTP {code}: {body[:300]!r}")
state = None
for _ in range(30):
    code, body = req("GET", f"/rest/db/status?folder={fid}")
    if code == 200:
        st = json.loads(body)
        state = st.get("state")
        if st.get("error"):
            fail(f"the new folder has an error: {st['error']}")
        if state == "idle":
            break
    time.sleep(2)
if state != "idle":
    fail(f"the new folder didn't become idle (state {state!r}, HTTP {code})")
ok("a new folder is created, scanned and idle")
code, _ = req("DELETE", f"/rest/config/folders/{fid}")
if not 200 <= code < 300:
    fail(f"removing the test folder returned HTTP {code}")
ok("test folder removed")
print("all checks passed")
PY
