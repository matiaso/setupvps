# Packs

A pack is everything needed to turn a freshly wiped VPS into a working setup. Each folder here
with a `pack.json` and an `install.sh` is a pack. The app picks them up at startup, so adding a
folder and redeploying (`k8s/apply.sh`) is enough. setupvps.co lists every pack. mytv.surf lists
only the packs named in `SITES` in `app/server.py`.

## How a pack runs

1. The app wipes the server through the Servers Guru API with `os_image` and waits for it to boot.
2. `provision/bootstrap-ssh.sh` installs a per-server SSH key and turns off password login.
3. `provision/deploy.sh <pack-dir> <ip>` copies the pack folder (except `pack.json`) to
   `/opt/setupvps/<id>/` and runs `install.sh` there as root, with:
   - `DOMAIN`: `<ip-with-dashes>.sslip.io` (resolves to the server, so HTTPS certificates work)
   - `PUBLIC_IP`: the server's IPv4
   - `TZ`

`install.sh` must exit non-zero on failure. It should be safe to re-run, so `deploy.sh` can be
used again to update a server.

## Output convention

The loading screen is driven by what `install.sh` prints:

| Line | Effect |
|---|---|
| `==> Some step` | If `Some step` is a `marker` in `steps`, that step becomes active. The text, or its entry in `details`, is shown under the step. |
| `--> Any text` | Shown under the active step, e.g. `--> Configuring Jellyfin`. |
| `##result key value` | Saved on the job, and the value is hidden from the logs. Use the key named in `result.password_key` for the password shown on the success screen. |

Everything else is only written to the job log. Customers see its last 15 lines if setup fails.

## pack.json

```json
{
  "id": "my-pack",                       // must match the folder name
  "name": "My Pack",
  "tagline": "One sentence shown on the pack card.",
  "groups": {"Apps": ["A", "B"]},        // optional: what's included, by group
  "os_image": "ubuntu-26.04",            // Servers Guru image slug (GET /servers/vps/images)
  "min_ram_gb": 1,                       // servers below this can't be selected
  "recommended_ram_gb": 2,               // below this the server list shows a warning
  "suggested_server": ["2 vCPU", "4 GB RAM"],   // optional, shown on the landing pages
  "estimate": "15 to 25 minutes",        // optional, shown on the loading screen
  "steps": [                             // after the built-in wipe / boot / SSH steps
    {"key": "install", "label": "Installing My Pack", "marker": "Install"}
  ],
  "details": {"Install": "Installing packages"},  // optional: friendlier text for ==> lines
  "result": {"username": "admin", "password_key": "admin_password", "note": "Optional next steps."},
  "links": [{"name": "Dashboard", "sub": "home"}]  // shown as https://<sub>.<DOMAIN>
}
```

The first step in `steps` becomes active as soon as `install.sh` starts, so it doesn't need a
marker line of its own.

Fresh Servers Guru images run a full system upgrade on first boot. Wait for it before using
`apt` (see the `Packages` section of `media-pack/install.sh`).

Under `set -o pipefail`, don't pipe `get` into `grep -q`: grep exits on the first match, wget
dies of SIGPIPE and the whole condition becomes false. Capture the response in a variable first.

## Download sources

`prepare_server` (and media-pack's installer) pick fast sources for wherever the server is:

- **Ubuntu packages:** the server times a real download from its country's Ubuntu mirrors and
  `archive.ubuntu.com`, and apt switches to the fastest. If the first-boot upgrade is still
  downloading from the default mirror, it's stopped (only before dpkg starts installing) and
  rerun from the fast one.
- **Docker images:** Docker Hub pulls go through Google's mirror (`mirror.gcr.io`), with Docker
  falling back to Docker Hub by itself. **Prefer images published on Docker Hub.** ghcr.io and
  lscr.io downloads stall often (LinuxServer images are on Docker Hub as `linuxserver/<name>`).
  Use ghcr.io only when there's no Docker Hub copy (currently only wg-easy v15). Every pull is
  watched and resumed if it stalls.

## verify.sh (required to publish)

Every pack has an executable `verify.sh` that proves the install works from the outside. It runs
on the operator's machine (not the VPS) with `DOMAIN`, `PASSWORD` and `SERVER_IP` set, signs in
over public HTTPS with the generated admin credentials, checks the pack's main feature, and
exits 0 only if everything works. If the app ships a default login, it also checks that the
default is rejected. `ops/publish-pack.sh` refuses packs without `about`, `links` and
`getting_started`.

## Daily releases

`ops/daily-pack.sh` runs every day at 06:00 UTC from cron. It takes the next pack in
`packs/roadmap.json` that's still coming soon, fits the test server's RAM and isn't `blocked`,
and has Claude Code build it, test it with `ops/test-pack.sh` on the dedicated test VPS
(`ops/test-server.env`) and publish it with `ops/publish-pack.sh` only if the test passes.
Each run writes `ops/reports/<date>-<pack>.md` and logs to `ops/logs/<date>.log`. A pack that
was tried and not published is skipped on later days; delete its report to retry it.

By hand: `ops/test-pack.sh <id>`, `ops/publish-pack.sh <id>`, `ops/cleanup-pack.sh <id>|--all`.

## NixOS flavour and the Custom pack

A pack can also come as NixOS: `nix/services/<id>.nix`, switched on when the plan lists the pack,
with `"nixos": "available"` in pack.json once a real setup passed (`"testing"` before that). The
setup converts the server with `nix/convert.sh`. NixOS apps get their own subdomain and local port
and share PostgreSQL, nginx and one admin password, so they can live on one server.

The Custom pack (`/custom` on setupvps.co) uses that: the customer combines released NixOS apps
and adds nixpkgs packages from `nix/index/packages.json.gz` (rebuild it with
`ops/build-nix-index.py` after changing the nixpkgs pin). A new NixOS flavour shows up there by
itself once it's `"available"`. Keep its local port and subdomain distinct from the other modules,
and check combinations with `k8s/nix-lab-eval.yaml` (it evaluates all apps together).

## Search snippet

Released packs carry `software` (the name people search for), `seo_title` (60 characters at most,
software name first) and `seo_description` (130 characters at most; the page appends "Free setup,
servers from €X/month"). Categories have a `seo_title` too; the apps it names lead the category's
description. Coming-soon packs get "<software> on your own VPS (coming soon)" automatically.
