"""Preconfigure every Media Pack app through its own API.

Runs inside a throwaway python container on the Media Pack docker network (see install.sh),
with /opt/mediapack mounted. Idempotent: every step checks what already exists first.

Env: DOMAIN, ADMIN_PW, QBIT_TEMP_PW (qBittorrent first-run password, may be empty).
"""
import http.cookiejar
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

DOMAIN = os.environ["DOMAIN"]
ADMIN = "admin"
PW = os.environ["ADMIN_PW"]
QBIT_TEMP_PW = os.environ.get("QBIT_TEMP_PW", "")
APP = "/opt/mediapack"
TV, MOVIES = "/data/media/tv", "/data/media/movies"
# Torrents added by hand in qBittorrent (no category) land here, in Jellyfin's "Downloads" library.
# Sonarr/Radarr use the tv/movies categories (/data/torrents/...) and import into TV/MOVIES.
MANUAL = "/data/media/downloads"


def log(msg):
    print(f"  - {msg}", flush=True)


class Client:
    """Tiny JSON/form HTTP client with its own cookie jar."""

    def __init__(self, base, headers=None):
        self.base = base.rstrip("/")
        self.headers = headers or {}
        self.opener = urllib.request.build_opener(
            urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))

    def call(self, method, path, json_body=None, form=None, ok=(200, 201, 202, 204)):
        data, headers = None, dict(self.headers)
        if json_body is not None:
            data = json.dumps(json_body).encode()
            headers["Content-Type"] = "application/json"
        elif form is not None:
            data = urllib.parse.urlencode(form, doseq=True).encode()
            headers["Content-Type"] = "application/x-www-form-urlencoded"
        req = urllib.request.Request(self.base + path, data=data, headers=headers, method=method)
        try:
            with self.opener.open(req, timeout=60) as r:
                status, body = r.status, r.read()
        except urllib.error.HTTPError as e:
            status, body = e.code, e.read()
        text = body.decode(errors="replace")
        if ok and status not in ok:
            raise RuntimeError(f"{method} {self.base}{path} -> {status}: {text[:500]}")
        try:
            return status, json.loads(text) if text else None
        except ValueError:
            return status, text

    def get(self, path, **kw):
        return self.call("GET", path, **kw)[1]

    def post(self, path, body=None, **kw):
        return self.call("POST", path, json_body=body, **kw)[1]

    def put(self, path, body=None, **kw):
        return self.call("PUT", path, json_body=body, **kw)[1]


def wait_for(name, url, timeout=300):
    deadline = time.time() + timeout
    while True:
        try:
            with urllib.request.urlopen(url, timeout=10) as r:
                if r.status < 500:
                    return
        except urllib.error.HTTPError as e:
            if e.code < 500:
                return
        except Exception:
            pass
        if time.time() > deadline:
            raise RuntimeError(f"{name} did not come up at {url}")
        time.sleep(3)


def xml_api_key(service):
    with open(f"{APP}/config/{service}/config.xml") as f:
        return re.search(r"<ApiKey>([^<]+)</ApiKey>", f.read()).group(1)


def without(d, *keys):
    """Copy of d minus read-only fields an API returns but refuses on write."""
    return {k: v for k, v in d.items() if k not in keys}


def schema_item(schema, implementation, values, **extra):
    """Fill an *arr 'schema' template (download client, application, proxy) by field name."""
    item = next(s for s in schema if s["implementation"] == implementation)
    for field in item["fields"]:
        if field["name"] in values:
            field["value"] = values[field["name"]]
    item.update(extra)
    return item


# --------------------------------------------------------------------------- qBittorrent
def qbittorrent():
    print("--> Configuring qBittorrent", flush=True)
    wait_for("qBittorrent", "http://qbittorrent:8080/")
    qb = Client("http://qbittorrent:8080")
    if qb.call("GET", "/api/v2/app/version", ok=None)[0] == 403:
        for pw in (PW, QBIT_TEMP_PW):
            if not pw:
                continue
            status, body = qb.call("POST", "/api/v2/auth/login",
                                   form={"username": ADMIN, "password": pw}, ok=None)
            if status == 204 or (status == 200 and body == "Ok."):  # 204 on qBittorrent 5.x
                break
        else:
            raise RuntimeError("qBittorrent: neither the admin nor the temporary password works")
    prefs = {
        "web_ui_username": ADMIN,
        "web_ui_password": PW,
        # Only Caddy (behind Authelia) and the other containers reach qBittorrent.
        "bypass_auth_subnet_whitelist_enabled": True,
        "bypass_auth_subnet_whitelist": "172.16.0.0/12",
        "save_path": MANUAL,
        "temp_path_enabled": False,
        "auto_tmm_enabled": True,
        "listen_port": 6881,
        "upnp": False,
    }
    qb.call("POST", "/api/v2/app/setPreferences", form={"json": json.dumps(prefs)})
    existing = qb.get("/api/v2/torrents/categories") or {}
    for cat, path in (("tv", "/data/torrents/tv"), ("movies", "/data/torrents/movies"),
                      ("prowlarr", "/data/torrents/prowlarr")):
        if cat not in existing:
            qb.call("POST", "/api/v2/torrents/createCategory", form={"category": cat, "savePath": path})
    log(f"admin password, manual downloads -> {MANUAL}, categories tv/movies/prowlarr")


# --------------------------------------------------------------------------- Jellyfin
JF_AUTH = 'MediaBrowser Client="mytvsurf", Device="installer", DeviceId="mytvsurf-installer", Version="1.0"'


def jellyfin():
    print("--> Configuring Jellyfin", flush=True)
    wait_for("Jellyfin", "http://jellyfin:8096/health")
    jf = Client("http://jellyfin:8096", {"Authorization": JF_AUTH})
    if not jf.get("/System/Info/Public")["StartupWizardCompleted"]:
        jf.post("/Startup/Configuration", {"ServerName": "Media Pack", "UICulture": "en-US",
                                           "MetadataCountryCode": "US", "PreferredMetadataLanguage": "en"})
        jf.get("/Startup/User")
        jf.post("/Startup/User", {"Name": ADMIN, "Password": PW})
        jf.post("/Startup/RemoteAccess", {"EnableRemoteAccess": True})
        jf.post("/Startup/Complete")
        log("setup wizard completed, admin user created")
    token = jf.post("/Users/AuthenticateByName", {"Username": ADMIN, "Pw": PW})["AccessToken"]
    jf.headers["Authorization"] = f'{JF_AUTH}, Token="{token}"'

    have = {f["Name"] for f in jf.get("/Library/VirtualFolders")}
    for name, ctype, path in (("Movies", "movies", MOVIES), ("Shows", "tvshows", TV), ("Downloads", "mixed", MANUAL)):
        if name not in have:
            q = urllib.parse.urlencode({"name": name, "collectionType": ctype, "paths": path,
                                        "refreshLibrary": "true"})
            jf.post(f"/Library/VirtualFolders?{q}", {"LibraryOptions": {"EnableRealtimeMonitor": True}})
            log(f"library {name} -> {path}")
    # New files must show up right away, not at the next 12-hourly scan.
    for f in jf.get("/Library/VirtualFolders"):
        opts = f["LibraryOptions"]
        if not opts.get("EnableRealtimeMonitor"):
            opts["EnableRealtimeMonitor"] = True
            jf.post("/Library/VirtualFolders/LibraryOptions", {"Id": f["ItemId"], "LibraryOptions": opts})
            log(f"library {f['Name']}: real-time monitoring on")

    keys = jf.get("/Auth/Keys")["Items"]
    key = next((k["AccessToken"] for k in keys if k["AppName"] == "mytvsurf"), None)
    if not key:
        jf.post("/Auth/Keys?app=mytvsurf")
        key = next(k["AccessToken"] for k in jf.get("/Auth/Keys")["Items"] if k["AppName"] == "mytvsurf")
        log("API key 'mytvsurf' created")
    return key


# --------------------------------------------------------------------------- Sonarr / Radarr
def arr(name, port, root, category_field, category):
    print(f"--> Configuring {name.capitalize()}", flush=True)
    wait_for(name, f"http://{name}:{port}/ping")
    key = xml_api_key(name)
    c = Client(f"http://{name}:{port}/api/v3", {"X-Api-Key": key})

    if not any(r["path"].rstrip("/") == root for r in c.get("/rootfolder")):
        c.post("/rootfolder", {"path": root})
        log(f"root folder {root}")

    if not any(d["implementation"] == "QBittorrent" for d in c.get("/downloadclient")):
        c.post("/downloadclient", schema_item(
            c.get("/downloadclient/schema"), "QBittorrent",
            {"host": "qbittorrent", "port": 8080, "useSsl": False, "username": ADMIN,
             "password": PW, category_field: category},
            name="qBittorrent", enable=True, priority=1,
            removeCompletedDownloads=True, removeFailedDownloads=True))
        log(f"download client qBittorrent (category {category})")

    naming = c.get("/config/naming")
    flag = "renameEpisodes" if name == "sonarr" else "renameMovies"
    if not naming.get(flag):
        naming[flag] = True
        c.put(f"/config/naming/{naming['id']}", naming)
        log("file renaming on")

    profiles = c.get("/qualityprofile")
    profile = next((p for p in profiles if p["name"] in ("HD-1080p", "HD - 720p/1080p")), profiles[0])
    return {"key": key, "profile": profile}


# --------------------------------------------------------------------------- Prowlarr
def prowlarr(sonarr_key, radarr_key):
    print("--> Configuring Prowlarr", flush=True)
    wait_for("prowlarr", "http://prowlarr:9696/ping")
    key = xml_api_key("prowlarr")
    c = Client("http://prowlarr:9696/api/v1", {"X-Api-Key": key})

    tags = {t["label"]: t["id"] for t in c.get("/tag")}
    if "flaresolverr" not in tags:
        tags["flaresolverr"] = c.post("/tag", {"label": "flaresolverr"})["id"]
    if not any(p["implementation"] == "FlareSolverr" for p in c.get("/indexerProxy")):
        c.post("/indexerProxy", schema_item(
            c.get("/indexerProxy/schema"), "FlareSolverr",
            {"host": "http://flaresolverr:8191/", "requestTimeout": 60},
            name="FlareSolverr", tags=[tags["flaresolverr"]]))
        log("FlareSolverr proxy (applies to indexers tagged 'flaresolverr')")

    apps = {a["implementation"] for a in c.get("/applications")}
    schema = c.get("/applications/schema")
    for impl, host, port, akey in (("Sonarr", "sonarr", 8989, sonarr_key), ("Radarr", "radarr", 7878, radarr_key)):
        if impl not in apps:
            c.post("/applications", schema_item(
                schema, impl,
                {"prowlarrUrl": "http://prowlarr:9696", "baseUrl": f"http://{host}:{port}", "apiKey": akey},
                name=impl, syncLevel="fullSync"))
            log(f"app sync -> {impl}")

    if not any(d["implementation"] == "QBittorrent" for d in c.get("/downloadclient")):
        c.post("/downloadclient", schema_item(
            c.get("/downloadclient/schema"), "QBittorrent",
            {"host": "qbittorrent", "port": 8080, "useSsl": False, "username": ADMIN,
             "password": PW, "category": "prowlarr"},
            name="qBittorrent", enable=True, priority=1))
        log("download client qBittorrent")
    return key


# --------------------------------------------------------------------------- Bazarr
def bazarr(sonarr_key, radarr_key):
    print("--> Configuring Bazarr", flush=True)
    wait_for("bazarr", "http://bazarr:6767/")
    with open(f"{APP}/config/bazarr/config/config.yaml") as f:
        key = re.search(r"^auth:\n(?:  .*\n)*?  apikey: '?([0-9a-f]+)", f.read(), re.M).group(1)
    c = Client("http://bazarr:6767", {"X-API-KEY": key})
    profile = [{"profileId": 1, "name": "English", "cutoff": None, "originalFormat": False,
                "mustContain": [], "mustNotContain": [], "tag": None,
                "items": [{"id": 1, "language": "en", "audio_exclude": "False", "audio_only_include": "False",
                           "hi": "False", "forced": "False"}]}]
    form = {
        "settings-general-use_sonarr": "true", "settings-sonarr-ip": "sonarr", "settings-sonarr-port": "8989",
        "settings-sonarr-base_url": "/", "settings-sonarr-ssl": "false", "settings-sonarr-apikey": sonarr_key,
        "settings-general-use_radarr": "true", "settings-radarr-ip": "radarr", "settings-radarr-port": "7878",
        "settings-radarr-base_url": "/", "settings-radarr-ssl": "false", "settings-radarr-apikey": radarr_key,
        "languages-enabled": ["en"],
        "languages-profiles": json.dumps(profile),
        "settings-general-serie_default_enabled": "true", "settings-general-serie_default_profile": "1",
        "settings-general-movie_default_enabled": "true", "settings-general-movie_default_profile": "1",
        "settings-general-enabled_providers": ["podnapisi", "gestdown", "yifysubtitles"],
    }
    c.call("POST", "/api/system/settings", form=form)
    log("Sonarr + Radarr connected, English profile as default, providers podnapisi/gestdown/yifysubtitles")
    return key


# --------------------------------------------------------------------------- Seerr
def seerr(sonarr, radarr):
    print("--> Configuring Seerr", flush=True)
    wait_for("seerr", "http://seerr:5055/api/v1/status")
    c = Client("http://seerr:5055/api/v1")
    initialized = c.get("/settings/public")["initialized"]
    body = {"username": ADMIN, "password": PW, "email": f"{ADMIN}@{DOMAIN}"}
    status, _ = c.call("POST", "/auth/jellyfin", json_body=body, ok=None)
    if status != 200:  # first run: Jellyfin connection not configured yet
        c.post("/auth/jellyfin", dict(body, hostname="jellyfin", port=8096, useSsl=False,
                                      urlBase="", serverType=2))
        log("signed in with the Jellyfin admin (becomes Seerr owner)")

    jf = c.get("/settings/jellyfin")
    if jf.get("externalHostname") != f"https://jellyfin.{DOMAIN}":
        jf["externalHostname"] = f"https://jellyfin.{DOMAIN}"
        c.post("/settings/jellyfin", without(jf, "name", "libraries", "serverID"))
    c.post("/settings/jellyfin/library/sync")
    for lib in c.get("/settings/jellyfin/library"):
        if not lib.get("enabled"):
            c.put(f"/settings/jellyfin/library/{lib['id']}", {"enabled": True})
            log(f"library {lib['name']} enabled")

    common = {"useSsl": False, "baseUrl": "", "is4k": False, "isDefault": True,
              "syncEnabled": True, "preventSearch": False}
    if not c.get("/settings/sonarr"):
        c.post("/settings/sonarr", dict(common, name="Sonarr", hostname="sonarr", port=8989,
                                        apiKey=sonarr["key"], activeProfileId=sonarr["profile"]["id"],
                                        activeProfileName=sonarr["profile"]["name"], activeDirectory=TV,
                                        activeAnimeProfileId=sonarr["profile"]["id"],
                                        activeAnimeProfileName=sonarr["profile"]["name"],
                                        activeAnimeDirectory=TV, enableSeasonFolders=True,
                                        seriesType="standard", animeSeriesType="anime",
                                        externalUrl=f"https://sonarr.{DOMAIN}"))
        log("Sonarr connected")
    if not c.get("/settings/radarr"):
        c.post("/settings/radarr", dict(common, name="Radarr", hostname="radarr", port=7878,
                                        apiKey=radarr["key"], activeProfileId=radarr["profile"]["id"],
                                        activeProfileName=radarr["profile"]["name"], activeDirectory=MOVIES,
                                        minimumAvailability="released",
                                        externalUrl=f"https://radarr.{DOMAIN}"))
        log("Radarr connected")

    main = c.get("/settings/main")
    if main.get("applicationUrl") != f"https://requests.{DOMAIN}":
        main["applicationUrl"] = f"https://requests.{DOMAIN}"
        c.post("/settings/main", without(main, "apiKey"))
    if not initialized:
        c.post("/settings/initialize")
        log("setup completed")
    return main["apiKey"]


# --------------------------------------------------------------------------- Homepage
def homepage(keys):
    print("--> Configuring Homepage", flush=True)

    def svc(name, sub, desc, widget=None):
        lines = [f"    - {name}:", f"        href: https://{sub}.{DOMAIN}", f"        description: {desc}"]
        if widget:
            lines.append("        widget:")
            lines += [f"          {k}: {json.dumps(v)}" for k, v in widget.items()]
        return "\n".join(lines)

    groups = {
        "Media": [
            svc("Jellyfin", "jellyfin", "Watch", {"type": "jellyfin", "url": "http://jellyfin:8096",
                                                  "key": keys["jellyfin"], "enableBlocks": True,
                                                  "version": 2}),  # v2 API: Jellyfin 10.11+ dropped /emby
            svc("Requests", "requests", "Request movies and shows",
                {"type": "jellyseerr", "url": "http://seerr:5055", "key": keys["seerr"]}),
        ],
        "Automation": [
            svc("Sonarr", "sonarr", "TV series", {"type": "sonarr", "url": "http://sonarr:8989", "key": keys["sonarr"]}),
            svc("Radarr", "radarr", "Movies", {"type": "radarr", "url": "http://radarr:7878", "key": keys["radarr"]}),
            svc("Prowlarr", "prowlarr", "Indexers", {"type": "prowlarr", "url": "http://prowlarr:9696", "key": keys["prowlarr"]}),
            svc("Bazarr", "bazarr", "Subtitles", {"type": "bazarr", "url": "http://bazarr:6767", "key": keys["bazarr"]}),
            svc("qBittorrent", "qbit", "Downloads", {"type": "qbittorrent", "url": "http://qbittorrent:8080",
                                                     "username": ADMIN, "password": PW}),
        ],
        "Maintenance": [
            svc("Uptime Kuma", "status", "Monitoring"),
            svc("File Browser", "files", "Files"),
        ],
    }
    out = "\n\n".join(f"- {g}:\n" + "\n".join(items) for g, items in groups.items()) + "\n"
    files = {
        "services.yaml": out,
        "settings.yaml": "title: Media Pack\ntheme: dark\ncolor: slate\nheaderStyle: clean\n"
                         "layout:\n  Media: {style: row, columns: 2}\n  Automation: {style: row, columns: 3}\n"
                         "  Maintenance: {style: row, columns: 2}\n",
    }
    for name, text in files.items():
        path = f"{APP}/config/homepage/{name}"
        with open(path, "w") as f:
            f.write(text)
        os.chmod(path, 0o600)
        os.chown(path, 1000, 1000)
    log("dashboard tiles with live widgets")


# --------------------------------------------------------------------------- Uptime Kuma
def uptime_kuma():
    print("--> Configuring Uptime Kuma", flush=True)
    from uptime_kuma_api import MonitorType, UptimeKumaApi

    wait_for("uptime-kuma", "http://uptime-kuma:3001/")
    api = UptimeKumaApi("http://uptime-kuma:3001", timeout=60)
    try:
        if api.need_setup():
            api.setup(ADMIN, PW)
            log("admin account created")
        api.login(ADMIN, PW)
        checks = {
            "Jellyfin": "http://jellyfin:8096/health",
            "Seerr": "http://seerr:5055/api/v1/status",
            "Sonarr": "http://sonarr:8989/ping",
            "Radarr": "http://radarr:7878/ping",
            "Prowlarr": "http://prowlarr:9696/ping",
            "Bazarr": "http://bazarr:6767/",
            "qBittorrent": "http://qbittorrent:8080/",
            "FlareSolverr": "http://flaresolverr:8191/health",
            "Authelia": "http://authelia:9091/api/health",
            "Homepage": "http://homepage:3000/api/healthcheck",
            "File Browser": "http://filebrowser:80/health",
            "Public HTTPS (Jellyfin)": f"https://jellyfin.{DOMAIN}/health",
        }
        have = {m["name"] for m in api.get_monitors()}
        for name, url in checks.items():
            if name not in have:
                api.add_monitor(type=MonitorType.HTTP, name=name, url=url, interval=60, maxretries=2)
        log(f"{len(checks)} HTTP monitors")
        if not api.get_settings().get("disableAuth"):
            api.set_settings(password=PW, disableAuth=True, trustProxy=True,
                             primaryBaseURL=f"https://status.{DOMAIN}")
            log("own login off (Authelia protects it), base URL set")
    finally:
        api.disconnect()


def main():
    qbittorrent()
    keys = {"jellyfin": jellyfin()}
    son = arr("sonarr", 8989, TV, "tvCategory", "tv")
    rad = arr("radarr", 7878, MOVIES, "movieCategory", "movies")
    keys.update(sonarr=son["key"], radarr=rad["key"])
    keys["prowlarr"] = prowlarr(son["key"], rad["key"])
    keys["bazarr"] = bazarr(son["key"], rad["key"])
    keys["seerr"] = seerr(son, rad)
    homepage(keys)
    uptime_kuma()
    print("All services preconfigured.", flush=True)


if __name__ == "__main__":
    try:
        main()
    except Exception as e:  # keep the traceback short and readable in install output
        print(f"configure.py failed: {e}", file=sys.stderr)
        raise
