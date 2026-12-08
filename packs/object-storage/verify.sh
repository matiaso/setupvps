#!/usr/bin/env bash
# Proves the S3 Object Storage pack works from the outside: the console loads over HTTPS, admin
# signs in the way the console does (STS AssumeRole) with the generated password, and the S3 API
# creates a bucket, stores an object, returns it byte for byte and deletes it again. Also checks
# that the image's default login (rustfsadmin/rustfsadmin), a wrong password and anonymous
# requests are rejected.
set -uo pipefail
: "${DOMAIN:?}" "${PASSWORD:?}" "${SERVER_IP:?}"
S3="https://s3.$DOMAIN"
CONSOLE="https://console.$DOMAIN"
fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }
code() { curl -sS -o /dev/null -w '%{http_code}' --max-time 20 "$@"; }
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT

for _ in $(seq 1 36); do [ "$(code "$S3/")" = 403 ] && break; sleep 5; done
c="$(code "$S3/")"
[ "$c" = 403 ] || fail "$S3/ does not answer over HTTPS with AccessDenied (HTTP $c)"
ok "the S3 API answers over HTTPS and refuses anonymous requests"

[ "$(code "http://s3.$DOMAIN/")" = 308 ] || fail "plain HTTP is not redirected to HTTPS"
ok "plain HTTP redirects to HTTPS"

c="$(curl -sS -L -o "$tmp/console.html" -w '%{http_code} %{url_effective}' --max-time 20 "$CONSOLE/")"
[ "${c%% *}" = 200 ] || fail "the console doesn't load (HTTP $c)"
[[ "${c#* }" == "$CONSOLE/rustfs/console/"* ]] || fail "the console host doesn't open the console (ended at ${c#* })"
grep -qi '<html' "$tmp/console.html" || fail "the console page isn't HTML"
ok "the web console loads at $CONSOLE"

cat > "$tmp/s3check.py" <<'PY'
# Minimal AWS Signature V4 client (stdlib only). Usage: s3check.py <s3-endpoint> <password> <console-url>
import datetime, hashlib, hmac, os, sys, urllib.error, urllib.parse, urllib.request

ENDPOINT, PASSWORD, CONSOLE = sys.argv[1], sys.argv[2], sys.argv[3]
REGION = "us-east-1"

def req(method, path, key, secret, body=b"", service="s3", query="", headers=None, endpoint=None):
    endpoint = endpoint or ENDPOINT
    HOST = urllib.parse.urlparse(endpoint).netloc
    now = datetime.datetime.now(datetime.timezone.utc)
    amz_date, day = now.strftime("%Y%m%dT%H%M%SZ"), now.strftime("%Y%m%d")
    payload_hash = hashlib.sha256(body).hexdigest()
    h = {"host": HOST, "x-amz-date": amz_date, "x-amz-content-sha256": payload_hash}
    h.update({k.lower(): v for k, v in (headers or {}).items()})
    signed = ";".join(sorted(h))
    canon_q = "&".join(sorted(query.split("&"))) if query else ""
    canon = "\n".join([method, urllib.parse.quote(path), canon_q,
                       "".join(f"{k}:{h[k].strip()}\n" for k in sorted(h)), signed, payload_hash])
    scope = f"{day}/{REGION}/{service}/aws4_request"
    sts = "\n".join(["AWS4-HMAC-SHA256", amz_date, scope, hashlib.sha256(canon.encode()).hexdigest()])
    k = ("AWS4" + secret).encode()
    for part in (day, REGION, service, "aws4_request"):
        k = hmac.new(k, part.encode(), hashlib.sha256).digest()
    sig = hmac.new(k, sts.encode(), hashlib.sha256).hexdigest()
    h["authorization"] = f"AWS4-HMAC-SHA256 Credential={key}/{scope}, SignedHeaders={signed}, Signature={sig}"
    url = endpoint + urllib.parse.quote(path) + (f"?{query}" if query else "")
    r = urllib.request.Request(url, data=body if method in ("PUT", "POST") else None, method=method,
                               headers={k: v for k, v in h.items() if k != "host"})
    try:
        with urllib.request.urlopen(r, timeout=60) as resp:
            return resp.status, resp.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()

def fail(msg):
    print(f"FAIL: {msg}", file=sys.stderr); sys.exit(1)

def ok(msg):
    print(f"ok: {msg}")

def assume_role(key, secret, endpoint=None):
    body = b"Action=AssumeRole&Version=2011-06-15&DurationSeconds=900"
    return req("POST", "/", key, secret, body, service="sts",
               headers={"content-type": "application/x-www-form-urlencoded"}, endpoint=endpoint)

# Logins the console would accept or refuse.
# The console page signs in with STS AssumeRole on its own origin (console.<domain>).
for who, key, secret in (("the default login rustfsadmin/rustfsadmin", "rustfsadmin", "rustfsadmin"),
                         ("a wrong password", "admin", "wrong-" + PASSWORD)):
    st, body = assume_role(key, secret, CONSOLE)
    if st == 200 or b"<SecretAccessKey>" in body:
        fail(f"{who} is accepted by the console login (HTTP {st})")
    st, body = req("GET", "/", key, secret)
    if st == 200:
        fail(f"{who} can list buckets")
    ok(f"{who} is rejected (console login and S3 API)")

st, body = assume_role("admin", PASSWORD, CONSOLE)
if st != 200 or b"<SecretAccessKey>" not in body:
    fail(f"admin can't sign in to the console (AssumeRole HTTP {st}): {body[:300]!r}")
ok("admin signs in to the console with the generated password")
st, body = req("GET", "/rustfs/admin/v3/info", "admin", PASSWORD, endpoint=CONSOLE)
if st != 200:
    fail(f"the console can't reach the admin API (HTTP {st}): {body[:300]!r}")
ok("the console reaches the admin API as admin")

st, body = req("GET", "/", "admin", PASSWORD)
if st != 200 or b"ListAllMyBucketsResult" not in body:
    fail(f"admin can't list buckets (HTTP {st}): {body[:300]!r}")
ok("admin lists buckets over the S3 API")

bucket = f"verify-{os.getpid()}-{int(datetime.datetime.now().timestamp())}"
data = os.urandom(3_000_000)
st, body = req("PUT", f"/{bucket}", "admin", PASSWORD)
if st != 200:
    fail(f"can't create bucket {bucket} (HTTP {st}): {body[:300]!r}")
try:
    st, body = req("PUT", f"/{bucket}/dir/hello.bin", "admin", PASSWORD, data,
                   headers={"content-type": "application/octet-stream"})
    if st != 200:
        fail(f"can't upload an object (HTTP {st}): {body[:300]!r}")
    st, body = req("GET", f"/{bucket}", "admin", PASSWORD, query="list-type=2")
    if st != 200 or b"<Key>dir/hello.bin</Key>" not in body:
        fail(f"the uploaded object isn't listed (HTTP {st}): {body[:300]!r}")
    st, body = req("GET", f"/{bucket}/dir/hello.bin", "admin", PASSWORD)
    if st != 200 or body != data:
        fail(f"the object downloaded differs from the upload (HTTP {st}, {len(body)} bytes)")
    ok("bucket created, 3 MB object uploaded, listed and downloaded byte for byte")

    anon = urllib.request.Request(f"{ENDPOINT}/{bucket}/dir/hello.bin")
    try:
        urllib.request.urlopen(anon, timeout=30)
        fail("the object can be downloaded without a login")
    except urllib.error.HTTPError as e:
        if e.code != 403:
            fail(f"anonymous download gave HTTP {e.code}, expected 403")
    ok("objects are private: anonymous download is refused")

    st, body = req("DELETE", f"/{bucket}/dir/hello.bin", "admin", PASSWORD)
    if st != 204:
        fail(f"can't delete the object (HTTP {st}): {body[:300]!r}")
finally:
    req("DELETE", f"/{bucket}/dir/hello.bin", "admin", PASSWORD)
    st, body = req("DELETE", f"/{bucket}", "admin", PASSWORD)
if st != 204:
    fail(f"can't delete the bucket (HTTP {st}): {body[:300]!r}")
ok("object and bucket deleted")
PY
python3 -I "$tmp/s3check.py" "$S3" "$PASSWORD" "$CONSOLE" || fail "S3 checks failed"
echo "all checks passed"
