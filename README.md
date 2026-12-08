# setupvps

The open scripts behind **[setupvps.co](https://setupvps.co)**: everything that runs on your
server when you set up a pack.

setupvps.co installs self-hosted apps on a VPS you rent: a Jellyfin media server, WordPress,
Nextcloud, n8n, a WireGuard VPN, Vaultwarden and more. Setup is free, and the server stays
yours, with full root access.

This repository exists so you can read, before you click, exactly what will be installed on
your server and how.

## What happens to your server

1. **Your browser** reinstalls the server through your provider's API. Your API key stays in
   your browser and never reaches us.
2. **[`provision/bootstrap-ssh.sh`](provision/bootstrap-ssh.sh)** logs in once with the fresh
   root password, installs SSH keys (yours, made in your browser, and a temporary setup key)
   and turns password login off.
3. **[`provision/deploy.sh`](provision/deploy.sh)** copies the pack to `/opt/setupvps/<pack>/`
   and runs its `install.sh` as root.
4. **[`provision/lib/base.sh`](provision/lib/base.sh)** (used by every pack) updates the system,
   adds swap, installs Docker, turns on the firewall (only SSH, HTTP and HTTPS open) and
   Fail2ban, then starts the apps behind Caddy with automatic HTTPS.
5. Passwords are generated on the server. When setup ends, the temporary setup key is removed:
   **we keep no access to your server**.

Every released pack also has a `verify.sh`: the check it must pass on a real, freshly wiped
server (sign in over HTTPS, use the main feature, reject wrong passwords) before it's offered.

## Packs

26 packs are released:

| Pack | Category | What you get | Scripts |
|---|---|---|---|
| [Backup Server (restic)](https://setupvps.co/apps/backup-server) | File storage & backup | A private target for restic backups from all your machines. | [`packs/backup-server`](packs/backup-server) |
| [Ghost Blog](https://setupvps.co/apps/ghost) | Web hosting | A fast publishing platform for blogs and newsletters. | [`packs/ghost`](packs/ghost) |
| [Git Server (Gitea)](https://setupvps.co/apps/gitea) | Development & DevOps | Private Git hosting with issues, pull requests and CI. | [`packs/gitea`](packs/gitea) |
| [Invoicing (Invoice Ninja)](https://setupvps.co/apps/invoiceninja) | Business management | Quotes, invoices, payments and expenses for your business. | [`packs/invoiceninja`](packs/invoiceninja) |
| [MariaDB](https://setupvps.co/apps/mariadb) | Databases & analytics | MariaDB server with a web admin. | [`packs/mariadb`](packs/mariadb) |
| [Media Pack (Jellyfin)](https://setupvps.co/apps/media-pack) | Media & entertainment | Your own streaming service, with requests, automation and maintenance included. | [`packs/media-pack`](packs/media-pack) |
| [Music Server (Navidrome)](https://setupvps.co/apps/navidrome) | Media & entertainment | Stream your music collection to any device or Subsonic app. | [`packs/navidrome`](packs/navidrome) |
| [Nextcloud](https://setupvps.co/apps/nextcloud) | File storage & backup | Your own Dropbox and Google Drive: files, sharing, calendar and contacts. | [`packs/nextcloud`](packs/nextcloud) |
| [Node-RED](https://setupvps.co/apps/node-red) | Automation & AI | Flow-based automation for APIs, IoT and home automation. | [`packs/node-red`](packs/node-red) |
| [Odoo](https://setupvps.co/apps/odoo) | Business management | ERP with CRM, sales, inventory, accounting and more. | [`packs/odoo`](packs/odoo) |
| [Online Store (WooCommerce)](https://setupvps.co/apps/online-store) | Web hosting | Your own online shop with WooCommerce: products, cart, checkout and orders. | [`packs/online-store`](packs/online-store) |
| [Password Manager (Vaultwarden)](https://setupvps.co/apps/vaultwarden) | Networking & security | Your own Bitwarden-compatible password manager, on your server. | [`packs/vaultwarden`](packs/vaultwarden) |
| [Portainer](https://setupvps.co/apps/portainer) | Development & DevOps | A web dashboard to manage Docker containers. | [`packs/portainer`](packs/portainer) |
| [PostgreSQL](https://setupvps.co/apps/postgres) | Databases & analytics | A managed-feeling PostgreSQL server with a web admin. | [`packs/postgres`](packs/postgres) |
| [S3 Object Storage (RustFS)](https://setupvps.co/apps/object-storage) | File storage & backup | S3-compatible storage for apps and backups. | [`packs/object-storage`](packs/object-storage) |
| [Static Website](https://setupvps.co/apps/static-site) | Web hosting | Upload HTML files in the browser and they're live with HTTPS. | [`packs/static-site`](packs/static-site) |
| [Syncthing Node](https://setupvps.co/apps/syncthing) | File storage & backup | An always-on device that keeps your folders in sync. | [`packs/syncthing`](packs/syncthing) |
| [Team Chat (Mattermost)](https://setupvps.co/apps/mattermost) | Email & communication | Slack-style team messaging with channels, threads and file sharing. | [`packs/mattermost`](packs/mattermost) |
| [Valkey Cache](https://setupvps.co/apps/valkey) | Databases & analytics | Redis-compatible in-memory cache and queue. | [`packs/valkey`](packs/valkey) |
| [VPN with Ad Blocking (Pi-hole)](https://setupvps.co/apps/vpn-adblock) | Networking & security | WireGuard VPN that also blocks ads and trackers for every device. | [`packs/vpn-adblock`](packs/vpn-adblock) |
| [Website Analytics (Umami)](https://setupvps.co/apps/umami) | Databases & analytics | Privacy-friendly, cookie-free website analytics. | [`packs/umami`](packs/umami) |
| [Wiki (BookStack)](https://setupvps.co/apps/bookstack) | Productivity & collaboration | A simple, well-organised knowledge base: shelves, books and pages. | [`packs/bookstack`](packs/bookstack) |
| [WireGuard VPN](https://setupvps.co/apps/wireguard) | Networking & security | A private VPN with a web page to add devices by QR code. | [`packs/wireguard`](packs/wireguard) |
| [WordPress Site](https://setupvps.co/apps/wordpress) | Web hosting | A WordPress website or shop, ready to log in and publish. | [`packs/wordpress`](packs/wordpress) |
| [Workflow Automation (n8n)](https://setupvps.co/apps/n8n) | Automation & AI | Connect apps and automate workflows with a visual editor. | [`packs/n8n`](packs/n8n) |
| [Xray VPN](https://setupvps.co/apps/xray) | Networking & security | A VPN that looks like normal HTTPS traffic, built for networks that block ordinary VPNs. | [`packs/xray`](packs/xray) |

**Coming soon:** AFFiNE, Authentik SSO, Business Intelligence, Coolify, CRM, Customer Support, Dify, Dokploy, ERPNext, GitLab, Headscale, Mail Server, Matomo Analytics, Matrix Chat, Minecraft Server, Office Suite, Photo Library, Plex, Private AI Chat, Project Management, Team Docs, Video Meetings.

Packs marked "coming soon" are on the roadmap ([`packs/roadmap.json`](packs/roadmap.json)) and
are released once they pass their test on a real server.

## Get a server

Packs run on any VPS with a fresh **Ubuntu 26.04** and a public IPv4 address. Providers that
work well:

- **[Servers Guru](https://servers.guru/anonymous-unmetered-vps/?aff=1)** *(preferred, sponsored link)*: One-click: we list your servers and reinstall the one you pick for you.
- **[FlokiNET](https://flokinet.is/)**: Privacy-focused hosting in Iceland, Romania and Finland.
- **[Njalla](https://njal.la/)**: Privacy service with VPS hosted in Sweden.
- **[IncogNET](https://incognet.io/)**: Privacy-focused KVM VPS, with crypto payments processed in-house.
- **[AlexHost](https://alexhost.com/)**: Budget VPS in Moldova and other European locations.
- **[PrivateAlps](https://privatealps.net/)**: Privacy-focused VPS in Switzerland.
- Any other provider: reinstall the server with Ubuntu 26.04 yourself, then enter its IP and
  root password on setupvps.co (or use `deploy.sh` below).

Sponsored links are marked: we earn a commission when you buy a server through them, and you
pay the provider's regular price. It's how setupvps.co stays free.

## Run a pack yourself

You don't need the website. On a fresh **Ubuntu 26.04** server you can reach as root over SSH:

```sh
git clone https://github.com/matiaso/setupvps && cd setupvps
DEPLOY_KEY=~/.ssh/id_ed25519 provision/deploy.sh packs/wordpress 203.0.113.10
```

The apps come up at `https://<ip-with-dashes>.sslip.io` (pass your own domain as a third
argument, with its DNS pointing at the server). The admin password is printed at the end on a
`##result admin_password …` line. `packs/<pack>/verify.sh` checks the result: it reads
`DOMAIN`, `PASSWORD` and `SERVER_IP` from the environment.

**Warning:** packs expect a brand-new server and take it over (firewall, Docker, ports 80
and 443). Don't run them on a server that already hosts something.

## Layout

| Folder | What's in it |
|---|---|
| [`packs/`](packs) | One folder per pack: `install.sh`, `compose.yml`, `Caddyfile`, `verify.sh`, `pack.json`. See [`packs/README.md`](packs/README.md). |
| [`provision/`](provision) | First login (`bootstrap-ssh.sh`), copying and running a pack (`deploy.sh`), shared helpers and the optional encrypted backup agent (`lib/`). |
| [`nix/`](nix) | The NixOS flavour: converting the server to NixOS and one module per app, used by the Custom pack on setupvps.co. |

## Security

How keys, passwords and backups are handled: [setupvps.co/security](https://setupvps.co/security).
Found a problem? Please open an issue, or a private security advisory for anything sensitive.
