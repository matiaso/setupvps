# setupvps-install: runs on the installer ISO (see installer.nix).
#  1. the plan: a disk labelled SVPSPLAN with plan.json (tests), else $PLAN_URL (our site
#     answers with the plan the customer's browser stored for this server's IP)
#  2. the disk: the first real disk; GPT with BIOS boot + EFI + 2 GB swap + root (boots either way;
#     the swap lets the install fit in 1 GB of RAM)
#  3. nixos-install of the flake's "server" with that plan, offline from the ISO's nixpkgs copy
#  4. reports (if online) and powers off, so the ISO can be unmounted
set -euo pipefail
say() { echo "setupvps-install: $*"; }
report() {
  if [ -n "${PLAN_URL:-}" ]; then
    curl -fsS -m 20 -X POST -H 'Content-Type: application/json' -d "{\"state\":\"$1\",\"detail\":\"${2:-}\"}" "$PLAN_URL/progress" >/dev/null 2>&1 || true
  fi
}
trap 'say "FAILED (line $LINENO)"; report failed "line $LINENO"' ERR

# 1. plan
plan=/tmp/plan.json
if dev=$(blkid -L SVPSPLAN 2>/dev/null); then
  mkdir -p /tmp/plan-disk && mount -o ro "$dev" /tmp/plan-disk && cp /tmp/plan-disk/plan.json "$plan" && umount /tmp/plan-disk
  say "plan from the SVPSPLAN disk"; PLAN_URL=""
else
  for i in $(seq 1 60); do curl -fsS -m 20 "$PLAN_URL" -o "$plan" && break; say "waiting for network / plan ($i)"; sleep 10; done
fi
jq -e '.domain and (.services|type=="array") and (.ssh_keys|length>0)' "$plan" >/dev/null || { say "no valid plan"; exit 1; }
say "plan: $(jq -c '{domain, services}' "$plan")"; report installing "partitioning"

# 2. disk: the first disk that isn't the ISO or the plan disk
plandisk=$(lsblk -no PKNAME "$(blkid -L SVPSPLAN 2>/dev/null || echo /dev/null)" 2>/dev/null || true)
# (a real disk: not a floppy, CD, loop or the plan disk, and at least 4 GB)
disk=$(lsblk -dnpbo NAME,TYPE,RO,SIZE | awk -v p="/dev/${plandisk}" '$2=="disk" && $3=="0" && $4>=4000000000 && $1!=p && $1!~/^\/dev\/(fd|sr|loop|ram|zram)/ {print $1; exit}')
[ -b "$disk" ] || { say "no target disk"; exit 1; }
say "installing on $disk"
wipefs -af "$disk"; sgdisk -Z "$disk" >/dev/null
sgdisk -n1:1M:+1M -t1:EF02 -n2:0:+512M -t2:EF00 -n3:0:+2G -t3:8200 -n4:0:0 -t4:8300 "$disk" >/dev/null
udevadm settle
part() { local n; n=$(( ${1:?} + 1 )); lsblk -lnpo NAME "$disk" | sed -n "${n}p"; }
mkfs.vfat -F32 -n BOOT "$(part 2)" >/dev/null; mkswap -L swap "$(part 3)" >/dev/null; mkfs.ext4 -qF -L nixos "$(part 4)"
swapon "$(part 3)"
mount "$(part 4)" /mnt; mkdir -p /mnt/boot; mount -o umask=077 "$(part 2)" /mnt/boot

# 3. install
report installing "installing NixOS"
mkdir -p /mnt/etc/nixos
cp -rL /etc/setupvps/flake/. /mnt/etc/nixos/; chmod -R u+w /mnt/etc/nixos
cp "$plan" /mnt/etc/nixos/plan.json
nixos-generate-config --root /mnt --show-hardware-config > /mnt/etc/nixos/hw-generated.nix
cat > /mnt/etc/nixos/hardware-configuration.nix <<NIX
{ imports = [ ./hw-generated.nix ]; boot.loader.grub.device = "$disk"; swapDevices = [ { label = "swap"; } ]; }
NIX
nixos-install --flake /mnt/etc/nixos#server --override-input nixpkgs /etc/setupvps/nixpkgs \
  --no-root-passwd --no-channel-copy --option experimental-features 'nix-command flakes'

# 4. done
say "INSTALLED"; report installed ""
sync; umount -R /mnt; swapoff -a
sleep 5; systemctl poweroff
