# First boot after convert.sh: move the replaced Ubuntu/Debian system out of the way.
# NixOS used to do this itself (/etc/NIXOS_LUSTRATE) in its scripted initrd, which 26.11 removed;
# this does the same in the systemd initrd. Everything in / except /nix and /boot goes to /old-root,
# then the paths listed in NIXOS_LUSTRATE (e.g. etc/nixos) are copied back. Runs once: afterwards
# there's no /etc/NIXOS_LUSTRATE any more.
{ pkgs, ... }:
let
  lustrate = pkgs.writeShellScript "setupvps-lustrate" ''
    set -u   # never stop halfway: a half-moved system is worse than a few leftovers
    PATH=${pkgs.coreutils}/bin
    root=/sysroot
    [ -f "$root/etc/NIXOS_LUSTRATE" ] || exit 0
    echo "setupvps: moving the old system to /old-root"
    old="$root/old-root"; mkdir -p "$old"
    rootdev=$(stat -c %d "$root")
    for f in "$root"/* "$root"/.[!.]*; do
      [ -e "$f" ] || [ -L "$f" ] || continue
      case "''${f##*/}" in nix|boot|old-root|lost+found) continue ;; esac
      # Skip mount points (the systemd initrd may already have /sysroot/run etc. mounted).
      if [ ! -L "$f" ] && [ "$(stat -c %d "$f")" != "$rootdev" ]; then echo "setupvps: keeping mount point $f"; continue; fi
      mv "$f" "$old/" || echo "setupvps: could not move $f"
    done
    while IFS= read -r p || [ -n "$p" ]; do
      [ -n "$p" ] && [ -e "$old/$p" ] || continue
      mkdir -p "$root/$(dirname "$p")"
      cp -a "$old/$p" "$root/$p"
    done < "$old/etc/NIXOS_LUSTRATE"
    echo "setupvps: old system moved to /old-root"
  '';
in {
  boot.initrd.systemd.storePaths = [ lustrate pkgs.coreutils ];
  boot.initrd.systemd.services.setupvps-lustrate = {
    description = "Move the replaced system to /old-root (first boot after the conversion)";
    wantedBy = [ "initrd.target" ];
    after = [ "sysroot.mount" ];
    requires = [ "sysroot.mount" ];
    before = [ "initrd-nixos-activation.service" "initrd-switch-root.target" "initrd-parse-etc.service" ];
    unitConfig = { DefaultDependencies = false; ConditionPathExists = "/sysroot/etc/NIXOS_LUSTRATE"; };
    serviceConfig = { Type = "oneshot"; ExecStart = "${lustrate}"; StandardOutput = "journal+console"; };
  };
}
