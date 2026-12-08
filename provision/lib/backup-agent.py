#!/usr/bin/env python3
"""setupvps backup agent: backs up and restores this server's pack, driven from the customer's browser.

The customer's S3 credentials never come here. Their browser (on the setup website) keeps
them and signs short-lived S3 links; this agent only receives those links:

  POST /backup   {"upload_url", "recipients"}       archive the pack, encrypt (to the customer's backup
                                                    key from their passphrase, and this server's SSH key),
                                                    PUT to the link
  POST /list     {"list_url"}                       GET the bucket listing link, return the backups
  POST /restore  {"download_url", "identities"}     GET the archive, decrypt with the customer's backup
                                                    key or SSH key (sent for this restore only, not stored),
                                                    swap it in (the current data is kept aside). A
                                                    backup from another server of the same pack is
                                                    moved to this server's address.
  GET  /status                                      what's running, how the last operation went

Every request needs "Authorization: Bearer <token>". The token was made in the customer's browser at
setup; only its SHA-256 is on this server (/etc/setupvps/agent-token.sha256). Archives are tar +
zstd, encrypted with age to the customer's SSH public key (/etc/setupvps/backup-recipient.pub).

Caddy serves it at https://backup.<domain> through a Unix socket (no extra open port).

  backup-agent.py serve        run the agent (systemd: setupvps-backup-agent.service)
  backup-agent.py new-token    print a new token and make it the only valid one (if the browser lost it)
"""
import datetime as dt
import hashlib
import hmac
import http.server
import json
import os
import secrets
import shutil
import socket
import socketserver
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET

ETC = "/etc/setupvps"
CONF = f"{ETC}/backup.conf"                    # APP=/opt/<pack>, EXCLUDE="cache data"
TOKEN_HASH = f"{ETC}/agent-token.sha256"
RECIPIENT = f"{ETC}/backup-recipient.pub"
STATE = "/var/lib/setupvps/backup-state.json"
SOCKET = os.environ.get("AGENT_SOCKET", "/var/lib/setupvps/sock/backup.sock")
TCP = os.environ.get("AGENT_TCP", "")          # tests only, e.g. "0.0.0.0:8765"
ORIGINS_FILE = f"{ETC}/agent-origins"         # the website the customer set up from (deploy.sh)
ORIGINS = {"https://setupvps.co", *os.environ.get("AGENT_EXTRA_ORIGINS", "").split(),
           *(open(ORIGINS_FILE).read().split() if os.path.exists(ORIGINS_FILE) else [])}
WORK = "/var/tmp"
MAX_BODY = 64 * 1024

lock = threading.Lock()
state = {"op": None, "state": "idle"}


def conf():
    out = {}
    for line in open(CONF):
        if "=" in line and not line.lstrip().startswith("#"):
            k, v = line.strip().split("=", 1)
            out[k] = v.strip().strip("'\"")
    return out


def save_state(**kw):
    state.update(kw)
    os.makedirs(os.path.dirname(STATE), exist_ok=True)
    with open(STATE + ".tmp", "w") as f:
        json.dump(state, f)
    os.replace(STATE + ".tmp", STATE)


def run(cmd, **kw):
    return subprocess.run(cmd, check=True, capture_output=True, text=True, **kw).stdout


def app_containers(app):
    """Running containers of the pack, except Caddy (it carries this agent's connection)."""
    try:
        out = run(["docker", "ps", "--filter", f"label=com.docker.compose.project.working_dir={app}",
                   "--format", '{{.ID}} {{.Label "com.docker.compose.service"}}'])
    except (OSError, subprocess.CalledProcessError):
        return []
    return [line.split()[0] for line in out.splitlines() if line.split()[1:2] != ["caddy"]]


def stop(ids):
    if ids:
        run(["docker", "stop", "-t", "60", *ids])


def start(ids):
    if ids:
        subprocess.run(["docker", "start", *ids], capture_output=True)


def request(method, url, data=None, headers=None, timeout=60):
    if urllib.parse.urlsplit(url).scheme not in ("https", "http"):
        raise ValueError("links must be http(s)")
    req = urllib.request.Request(url, data=data, method=method, headers=headers or {})
    return urllib.request.urlopen(req, timeout=timeout)


def s3_error(e):
    body = e.read()[:300].decode(errors="replace") if hasattr(e, "read") else ""
    return f"{e} {body}".strip()


# --------------------------------------------------------------------------- operations
MANIFEST = ".setupvps-backup.json"
# The new server's own files win over the backup's: how its apps run (compose, Caddy) and its HTTPS
# certificates. Everything else (data, settings, passwords in .env) comes from the backup.
KEEP_FILES = ["compose.yml", "caddy.yml", "Caddyfile", "docker-compose.yml", "config/caddy/Caddyfile"]
KEEP_DIRS = ["caddy/data", "caddy/config", "config/caddy/data", "config/caddy/config"]


def read_env(path):
    try:
        return dict(l.rstrip("\n").split("=", 1) for l in open(path) if "=" in l and not l.startswith("#"))
    except OSError:
        return {}


def compose(app, *args):
    """docker compose in the pack's folder, with the files the installer used."""
    files = ["-f", "caddy.yml", "-f", "compose.yml"] if os.path.exists(os.path.join(app, "caddy.yml")) else []
    return subprocess.run(["docker", "compose", *files, *args], cwd=app, capture_output=True, text=True)


AGE_RECIPIENT = __import__("re").compile(r"^age1[0-9a-z]{58}$")


def do_backup(upload_url, recipients=()):
    c = conf()
    app, excludes = c["APP"], c.get("EXCLUDE", "").split()
    env = read_env(os.path.join(app, ".env"))
    with open(os.path.join(app, MANIFEST), "w") as f:   # where this backup comes from (used on restore)
        json.dump({"pack": c.get("PACK"), "domain": env.get("DOMAIN"), "public_ip": env.get("PUBLIC_IP"),
                   "created": time.time(), "format": 1}, f)
    tmp = tempfile.NamedTemporaryFile(dir=WORK, prefix="setupvps-backup.", delete=False).name
    ids = app_containers(app)
    try:
        save_state(step="Stopping the apps for a consistent copy" if ids else "Archiving")
        stop(ids)
        try:
            save_state(step="Archiving and encrypting")
            tar = ["tar", "-C", app, "--warning=no-file-changed", *[f"--exclude=./{x}" for x in excludes], "-cf", "-", "."]
            # Encrypted to the customer's backup key (from their passphrase, made in their browser) and
            # to this server's SSH key: either one opens it.
            to = [f"-R {RECIPIENT}"] if os.path.exists(RECIPIENT) else []
            to += [f"-r {r}" for r in recipients]
            enc = f"zstd -q -T0 -3 | age {' '.join(to)}" if to else "zstd -q -T0 -3"
            with open(tmp, "wb") as out:
                t = subprocess.Popen(tar, stdout=subprocess.PIPE)
                z = subprocess.run(["sh", "-c", enc], stdin=t.stdout, stdout=out, check=True)
                t.stdout.close()
                if t.wait() not in (0, 1) or z.returncode:   # tar 1 = a file changed while reading
                    raise RuntimeError("archiving failed")
        finally:
            start(ids)
        size = os.path.getsize(tmp)
        if size > 5 * 1024**3:
            raise RuntimeError(f"the backup is {size // 1024**3} GB; one upload can be at most 5 GB")
        save_state(step=f"Uploading {size // 1048576} MB", size=size)
        with open(tmp, "rb") as f:
            try:
                request("PUT", upload_url, data=f, headers={"Content-Length": str(size)}, timeout=600).read()
            except Exception as e:  # noqa: BLE001
                raise RuntimeError("upload refused: " + s3_error(e)) from None
        return f"Backup uploaded ({size // 1048576} MB)"
    finally:
        os.unlink(tmp)


def rewrite_address(root, old, new, skip):
    """Replace the old server address with the new one in every text file under root (not databases,
    which are binary, and not the folders in skip). Returns how many files changed."""
    old_b, new_b, n = old.encode(), new.encode(), 0
    for d, dirs, files in os.walk(root):
        rel = os.path.relpath(d, root)
        dirs[:] = [x for x in dirs if os.path.normpath(os.path.join(rel, x)) not in skip]
        for name in files:
            path = os.path.join(d, name)
            try:
                if os.path.islink(path) or os.path.getsize(path) > 4 * 1024 * 1024:
                    continue
                with open(path, "rb") as f:
                    data = f.read()
            except OSError:
                continue
            if old_b in data and b"\0" not in data[:8192]:
                st = os.stat(path)
                with open(path, "wb") as f:
                    f.write(data.replace(old_b, new_b))
                os.chown(path, st.st_uid, st.st_gid)
                n += 1
    return n


def do_restore(download_url, identities):
    c = conf()
    app, pack, excludes = c["APP"].rstrip("/"), c.get("PACK"), c.get("EXCLUDE", "").split()
    work = tempfile.mkdtemp(dir=WORK, prefix="setupvps-restore.")
    keydir = tempfile.mkdtemp(dir="/dev/shm" if os.path.isdir("/dev/shm") else WORK, prefix="setupvps-key.")
    staging = app + ".restoring"
    try:
        save_state(step="Downloading the backup")
        archive = os.path.join(work, "backup")
        try:
            with request("GET", download_url, timeout=600) as r, open(archive, "wb") as f:
                shutil.copyfileobj(r, f, 1024 * 1024)
        except Exception as e:  # noqa: BLE001
            raise RuntimeError("download refused: " + s3_error(e)) from None
        if shutil.disk_usage(os.path.dirname(app)).free < os.path.getsize(archive) * 4:
            raise RuntimeError("not enough free disk space to restore next to the current data")

        with open(archive, "rb") as f:
            encrypted = f.read(21) == b"age-encryption.org/v1"
        decrypt = "cat"
        if encrypted:
            if not identities:
                raise RuntimeError("this backup is encrypted: enter your backup passphrase")
            # Try each key the browser sent (backup passphrase key, the source server's SSH key).
            usable = []
            for i, ident in enumerate(identities):
                keyfile = os.path.join(keydir, f"key{i}")
                fd = os.open(keyfile, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
                with os.fdopen(fd, "w") as f:
                    f.write(ident.strip() + "\n")
                if not subprocess.run(["age", "-d", "-i", keyfile, "-o", "/dev/null", archive], capture_output=True).returncode:
                    usable.append(keyfile)
                    break
            if not usable:
                raise RuntimeError("the backup passphrase (or SSH key) doesn't open this backup")
            decrypt = f"age -d -i {usable[0]}"

        save_state(step="Unpacking")
        shutil.rmtree(staging, ignore_errors=True)
        os.makedirs(staging)
        subprocess.run(["sh", "-c", f'{decrypt} "$1" | zstd -q -d | tar -x -C "$2"', "sh", archive, staging],
                       check=True, capture_output=True)

        # Where the backup comes from: its manifest, or (older backups) its .env.
        old_env, new_env = read_env(os.path.join(staging, ".env")), read_env(os.path.join(app, ".env"))
        try:
            manifest = json.load(open(os.path.join(staging, MANIFEST)))
        except (OSError, ValueError):
            manifest = {}
        if manifest.get("pack") and pack and manifest["pack"] != pack:
            raise RuntimeError(f"this backup is of the {manifest['pack']} pack, but this server runs {pack}: "
                               f"set up {manifest['pack']} on it first")
        old_domain, new_domain = old_env.get("DOMAIN", ""), new_env.get("DOMAIN", "")
        old_ip, new_ip = old_env.get("PUBLIC_IP", ""), new_env.get("PUBLIC_IP", "")
        moved = bool(old_domain and new_domain and old_domain != new_domain)

        for rel in KEEP_FILES:   # this server's way of running the apps
            src = os.path.join(app, rel)
            if os.path.isfile(src):
                os.makedirs(os.path.dirname(os.path.join(staging, rel)), exist_ok=True)
                shutil.copy2(src, os.path.join(staging, rel))
        for rel in KEEP_DIRS:    # this server's HTTPS certificates
            src, dst = os.path.join(app, rel), os.path.join(staging, rel)
            if os.path.isdir(src):
                shutil.rmtree(dst, ignore_errors=True)
                shutil.copytree(src, dst, symlinks=True)
        changed = 0
        if moved:
            save_state(step=f"Moving the apps from {old_domain} to {new_domain}")
            changed = rewrite_address(staging, old_domain, new_domain, set(excludes) | set(KEEP_DIRS))
            envf = os.path.join(staging, ".env")
            if old_ip and new_ip and os.path.exists(envf):
                lines = open(envf).read().splitlines()
                open(envf, "w").write("\n".join(f"PUBLIC_IP={new_ip}" if l.startswith("PUBLIC_IP=") else l
                                                for l in lines) + "\n")

        save_state(step="Swapping in the restored data")
        ids = app_containers(app)
        kept = app + ".before-restore-" + dt.datetime.now().strftime("%Y%m%d-%H%M%S")
        stop(ids)
        try:
            for rel in excludes:  # left out of backups (media files, caches): keep this server's
                src, dst = os.path.join(app, rel), os.path.join(staging, rel)
                if os.path.exists(src) and not os.path.exists(dst):
                    os.makedirs(os.path.dirname(dst), exist_ok=True)
                    os.rename(src, dst)
            os.rename(app, kept)
            os.rename(staging, app)
        except Exception:
            start(ids)
            raise
        notes = []
        if shutil.which("docker"):
            save_state(step="Starting the apps with the restored settings")
            r = compose(app, "up", "-d", "--force-recreate", "--remove-orphans")
            if r.returncode:
                raise RuntimeError("the apps didn't start after the restore: " + (r.stderr or r.stdout)[-300:]
                                   + f" (the previous data is in {kept})")
            hook = f"/opt/setupvps/{pack}/after-restore.sh"
            if moved and pack and os.path.exists(hook):
                save_state(step="Updating the apps' address")
                h = subprocess.run(["bash", hook], cwd=app, capture_output=True, text=True, timeout=900,
                                   env={**os.environ, "APP": app, "OLD_DOMAIN": old_domain, "NEW_DOMAIN": new_domain,
                                        "OLD_IP": old_ip, "NEW_IP": new_ip})
                notes = [l[6:] for l in h.stdout.splitlines() if l.startswith("NOTE: ")]
                if h.returncode:
                    notes.append("Updating the address inside the apps failed: " + (h.stderr or h.stdout)[-200:])
        where = f" from {old_domain} to {new_domain}" if moved else ""
        return " ".join([f"Restored{where}. The data from before the restore is kept in {kept}.", *notes])
    finally:
        shutil.rmtree(staging, ignore_errors=True)
        shutil.rmtree(keydir, ignore_errors=True)
        shutil.rmtree(work, ignore_errors=True)


def do_list(list_url):
    """Backups under the signed listing link, and the other servers' folders next to them."""
    try:
        with request("GET", list_url, timeout=30) as r:
            root = ET.fromstring(r.read())
    except ET.ParseError:
        raise RuntimeError("the storage didn't return a bucket listing") from None
    except Exception as e:  # noqa: BLE001
        raise RuntimeError("listing refused: " + s3_error(e)) from None
    ns = {"s3": "http://s3.amazonaws.com/doc/2006-03-01/"}
    items = [{"key": c.findtext("s3:Key", "", ns), "size": int(c.findtext("s3:Size", "0", ns)),
              "modified": c.findtext("s3:LastModified", "", ns)} for c in root.findall("s3:Contents", ns)]
    folders = [p.findtext("s3:Prefix", "", ns) for p in root.findall("s3:CommonPrefixes", ns)]
    return sorted(items, key=lambda o: o["modified"], reverse=True), folders


def background(op, fn, *args):
    def work():
        try:
            save_state(state="done", message=fn(*args), finished=time.time(), step=None)
        except Exception as e:  # noqa: BLE001 - reported to the browser
            msg = e.stderr.strip()[-300:] if isinstance(e, subprocess.CalledProcessError) and e.stderr else str(e)
            save_state(state="failed", message=msg, finished=time.time(), step=None)
        finally:
            lock.release()
    save_state(op=op, state="running", started=time.time(), finished=None, message=None, step="Starting", size=None)
    threading.Thread(target=work, daemon=True).start()


# --------------------------------------------------------------------------- HTTP
class Handler(http.server.BaseHTTPRequestHandler):
    server_version = "setupvps-backup"

    def log_message(self, fmt, *args):  # no request logs: URLs carry signed links
        pass

    def cors(self):
        origin = self.headers.get("Origin", "")
        if origin in ORIGINS:
            self.send_header("Access-Control-Allow-Origin", origin)
            self.send_header("Vary", "Origin")
            self.send_header("Access-Control-Allow-Headers", "Authorization, Content-Type")
            self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
            self.send_header("Access-Control-Max-Age", "600")

    def reply(self, code, body):
        data = json.dumps(body).encode()
        self.send_response(code)
        self.cors()
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def authorized(self):
        auth = self.headers.get("Authorization", "")
        token = auth[7:].strip() if auth.lower().startswith("bearer ") else ""
        try:
            expected = open(TOKEN_HASH).read().strip()
        except OSError:
            return False
        return bool(token) and hmac.compare_digest(hashlib.sha256(token.encode()).hexdigest(), expected)

    def body(self):
        n = int(self.headers.get("Content-Length") or 0)
        if n > MAX_BODY:
            raise ValueError("request too large")
        return json.loads(self.rfile.read(n) or b"{}")

    def do_OPTIONS(self):
        self.send_response(204)
        self.cors()
        self.end_headers()

    def do_GET(self):
        if not self.authorized():
            return self.reply(401, {"error": "wrong or missing token"})
        if self.path != "/status":
            return self.reply(404, {"error": "not found"})
        c = conf()
        env = read_env(os.path.join(c.get("APP", ""), ".env"))
        self.reply(200, {**state, "app": c.get("APP"), "pack": c.get("PACK"), "domain": env.get("DOMAIN"),
                         "encrypted": os.path.exists(RECIPIENT),
                         "hostname": socket.gethostname()})

    def do_POST(self):
        if not self.authorized():
            return self.reply(401, {"error": "wrong or missing token"})
        try:
            b = self.body()
            if self.path == "/list":
                backups, folders = do_list(str(b["list_url"]))
                return self.reply(200, {"backups": backups, "folders": folders})
            if self.path not in ("/backup", "/restore"):
                return self.reply(404, {"error": "not found"})
            if not lock.acquire(blocking=False):
                return self.reply(409, {"error": "a backup or restore is already running"})
            if self.path == "/backup":
                recipients = b.get("recipients") or []
                if not isinstance(recipients, list) or not all(isinstance(r, str) and AGE_RECIPIENT.match(r) for r in recipients):
                    lock.release()
                    return self.reply(400, {"error": "bad request: invalid recipient"})
                background("backup", do_backup, str(b["upload_url"]), recipients[:4])
            else:
                ids = b.get("identities") or ([b["identity"]] if b.get("identity") else [])
                ids = [str(x) for x in ids if isinstance(x, str) and 0 < len(x) < 20000][:4]
                background("restore", do_restore, str(b["download_url"]), ids)
            self.reply(202, state)
        except (KeyError, ValueError, json.JSONDecodeError) as e:
            self.reply(400, {"error": f"bad request: {e}"})
        except RuntimeError as e:
            self.reply(502, {"error": str(e)})


class UnixServer(socketserver.ThreadingMixIn, socketserver.UnixStreamServer):
    daemon_threads = True

    def get_request(self):
        conn, _ = super().get_request()
        return conn, ("unix", 0)


class TCPServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True


def serve():
    try:
        state.update(json.load(open(STATE)))
        if state.get("state") == "running":
            state.update(state="failed", message="the agent restarted during the operation")
    except (OSError, ValueError):
        pass
    if TCP:
        host, port = TCP.rsplit(":", 1)
        srv = TCPServer((host, int(port)), Handler)
    else:
        os.makedirs(os.path.dirname(SOCKET), exist_ok=True)
        if os.path.exists(SOCKET):
            os.unlink(SOCKET)
        srv = UnixServer(SOCKET, Handler)
        os.chmod(SOCKET, 0o660)
    srv.serve_forever()


def new_token():
    token = secrets.token_urlsafe(32)
    fd = os.open(TOKEN_HASH + ".tmp", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(hashlib.sha256(token.encode()).hexdigest() + "\n")
    os.replace(TOKEN_HASH + ".tmp", TOKEN_HASH)
    print(token)


if __name__ == "__main__":
    cmd = (sys.argv[1:2] or [""])[0]
    if cmd == "serve":
        serve()
    elif cmd == "new-token":
        new_token()
    else:
        sys.exit(__doc__.split("Caddy serves it")[1])
