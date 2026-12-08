#!/usr/bin/env bash
# convert.sh: turns a fresh Ubuntu/Debian server into NixOS, in place, with the customer's plan.
# Runs ON the server as root, from a folder holding this flake (flake.nix, flake.lock, server.nix)
# and plan.json. Works with any provider: it only needs the standard image and root SSH, which our
# setup already has. Same method as nixos-infect ("lustrate"):
#   1. installs Nix, describes this machine (disks, boot, network) for NixOS
#   2. builds the customer's NixOS (server.nix + plan.json) next to the running system
#   3. makes it the boot system and marks / for "lustration": on the next boot, NixOS moves the old
#      system's files to /old-root and starts clean (keeping /etc/nixos and /var/lib/setupvps)
#   4. reboots into NixOS. Only the customer's SSH key is in its config: our setup key is gone.
# Output convention as for packs: "==> step", "--> detail", "##result key value".
set -euo pipefail
SRC="$(cd "$(dirname "$0")" && pwd)"
log() { printf '\n==> %s\n' "$*"; }
detail() { printf -- '--> %s\n' "$*"; }
[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }
[ -f "$SRC/plan.json" ] || { echo "plan.json missing next to convert.sh" >&2; exit 1; }
. /etc/os-release
case "$ID" in ubuntu|debian) ;; *) echo "convert.sh needs Ubuntu or Debian (found $ID)" >&2; exit 1 ;; esac
export DEBIAN_FRONTEND=noninteractive

log "Preparing the server"
# A brand-new server runs its first-boot jobs and updates. Let them finish, then stop Ubuntu's
# automatic updates for good: an update of grub-pc during the conversion reinstalls Ubuntu's boot
# loader over NixOS's, and the server boots back into Ubuntu.
if command -v cloud-init >/dev/null; then detail "Waiting for the server's first boot to finish"; timeout 1800 cloud-init status --wait >/dev/null 2>&1 || true; fi
systemctl stop unattended-upgrades.service apt-daily.timer apt-daily-upgrade.timer apt-daily.service apt-daily-upgrade.service 2>/dev/null || true
systemctl mask unattended-upgrades.service apt-daily.service apt-daily-upgrade.service >/dev/null 2>&1 || true
for _ in $(seq 1 180); do   # and any apt/dpkg run still going
  if flock -n /var/lib/dpkg/lock-frontend true 2>/dev/null && flock -n /var/lib/dpkg/lock true 2>/dev/null; then break; fi
  detail "Waiting for the first-boot updates"; sleep 10
done
command -v curl >/dev/null && command -v xz >/dev/null || { apt-get update -qq && apt-get install -y -qq curl xz-utils ca-certificates >/dev/null; }
if [ "$(awk '/SwapTotal/ {print $2}' /proc/meminfo)" -lt 1000000 ]; then   # building NixOS needs more than 1 GB of RAM
  detail "Adding 2 GB of temporary swap"
  fallocate -l 2G /swapfile-setupvps && chmod 600 /swapfile-setupvps && mkswap -q /swapfile-setupvps && swapon /swapfile-setupvps
fi

log "Installing Nix"
if [ ! -x /nix/var/nix/profiles/default/bin/nix ]; then
  curl -fsSL https://nixos.org/nix/install -o /tmp/nix-install
  sh /tmp/nix-install --daemon --yes --no-channel-add >/tmp/nix-install.log 2>&1 || { tail -20 /tmp/nix-install.log; exit 1; }
fi
set +u; . /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh; set -u
nixc() { nix --extra-experimental-features 'nix-command flakes' "$@"; }

log "Describing this server for NixOS"
mkdir -p /etc/nixos && cp -r "$SRC"/. /etc/nixos/ && cd /etc/nixos
rm -f /etc/nixos/configuration.nix
nixc shell /etc/nixos#tools -c nixos-generate-config --show-hardware-config > hw-generated.nix
# Network: copy what works now (static), so NixOS comes back on the same address whatever the
# provider uses (DHCP, cloud-init, netplan...).
word() { awk -v k="$1" '{for (i = 1; i < NF; i++) if ($i == k) { print $(i + 1); exit }}'; }   # the word after "via"/"dev"
dev=$(ip -4 route show default | word dev)
gw4=$(ip -4 route show default | word via)
v4=$(ip -4 -o addr show dev "$dev" scope global | awk '{split($4,a,"/"); printf "{ address = \"%s\"; prefixLength = %s; } ", a[1], a[2]}')
v6=$(ip -6 -o addr show dev "$dev" scope global | awk '{split($4,a,"/"); printf "{ address = \"%s\"; prefixLength = %s; } ", a[1], a[2]}')
gw6=""; [ -z "$v6" ] || gw6=$(ip -6 route show default | word via)   # only with a public IPv6 address
dns=$( (resolvectl dns "$dev" 2>/dev/null | cut -d: -f2-; grep -h '^nameserver' /run/systemd/resolve/resolv.conf /etc/resolv.conf 2>/dev/null | awk '{print $2}') \
  | tr ' ' '\n' | grep -E '^[0-9a-f.:]+$' | grep -v '^127\.' | sort -u | awk '{printf "\"%s\" ", $1}')
[ -n "$dns" ] || dns='"1.1.1.1" "9.9.9.9"'
predictable=true; case "$dev" in eth[0-9]*) predictable=false ;; esac
gw6line=""; [ -z "$gw6" ] || gw6line="networking.defaultGateway6 = { address = \"$gw6\"; interface = \"$dev\"; };"
detail "Network: $dev, $(ip -4 -o addr show dev "$dev" scope global | awk '{print $4}' | head -1) via $gw4"
cat > network.nix <<NIX
{ lib, ... }: {
  networking.useDHCP = false;
  networking.usePredictableInterfaceNames = lib.mkForce $predictable;
  networking.interfaces."$dev" = {
    useDHCP = false;
    ipv4.addresses = [ $v4];
    ipv4.routes = [ { address = "$gw4"; prefixLength = 32; } ];   # the gateway may be outside the subnet
    ipv6.addresses = [ $v6];
  };
  networking.defaultGateway = { address = "$gw4"; interface = "$dev"; };
  $gw6line
  networking.nameservers = [ $dns];
}
NIX
# Boot loader on the existing disk (BIOS or UEFI).
if [ -d /sys/firmware/efi ]; then
  esp=$(findmnt -no TARGET -t vfat | grep -m1 -E '^/boot' || echo /boot/efi)
  boot="boot.loader.grub = { device = lib.mkForce \"nodev\"; efiSupport = lib.mkForce true; efiInstallAsRemovable = lib.mkForce true; };
  boot.loader.efi.efiSysMountPoint = lib.mkForce \"$esp\";"
  detail "Boot: UEFI, $esp"
else
  disk="/dev/$(lsblk -no PKNAME "$(findmnt -no SOURCE /)" | head -1)"
  boot="boot.loader.grub = { device = lib.mkForce \"$disk\"; efiSupport = lib.mkForce false; efiInstallAsRemovable = lib.mkForce false; };"
  detail "Boot: BIOS, $disk"
fi
cat > hardware-configuration.nix <<NIX
{ lib, ... }: {
  imports = [ ./hw-generated.nix ./network.nix ./lustrate.nix ];   # lustrate: first boot moves Ubuntu to /old-root
  swapDevices = lib.mkForce [ ];   # the temporary swap file doesn't survive the switch; zram takes over

  $boot
}
NIX

log "Building NixOS"
detail "Downloading and building the system (this is the long part)"
nixc build /etc/nixos#nixosConfigurations.server.config.system.build.toplevel --profile /nix/var/nix/profiles/system 2>&1 \
  | grep -E '^(error|warning: )' || true
[ -e /nix/var/nix/profiles/system/bin/switch-to-configuration ] || { echo "the NixOS build failed" >&2; exit 1; }

# The apps' shared admin password: made here so setup can show it; NixOS keeps using it.
install -d -m 0711 /var/lib/setupvps
# (20 random characters + "Aa9_", like the Docker packs: meets every app's password rules)
[ -s /var/lib/setupvps/admin_password ] || { printf '%sAa9_' "$(head -c 48 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 20)" > /var/lib/setupvps/admin_password; chmod 600 /var/lib/setupvps/admin_password; }

log "Switching to NixOS"
touch /etc/NIXOS
printf 'etc/nixos\nvar/lib/setupvps\n' > /etc/NIXOS_LUSTRATE
NIXOS_INSTALL_BOOTLOADER=1 /nix/var/nix/profiles/system/bin/switch-to-configuration boot
if [ -d /sys/firmware/efi ]; then   # move the old loaders aside so the firmware falls back to NixOS's
  for d in "$esp"/EFI/ubuntu "$esp"/EFI/debian; do [ ! -d "$d" ] || mv "$d" "$d.before-nixos"; done
fi
echo "##result admin_password $(cat /var/lib/setupvps/admin_password)"
echo "##result os NixOS $(cat /nix/var/nix/profiles/system/nixos-version)"

log "Restarting into NixOS"
# --ignore-inhibitors: on a brand-new server, Ubuntu's first-boot updates block a normal reboot;
# that system is being replaced anyway.
systemd-run --on-active=3 --timer-property=AccuracySec=1s systemctl reboot --ignore-inhibitors >/dev/null
echo "Rebooting in 3 seconds"
