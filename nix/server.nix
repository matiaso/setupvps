# A customer's NixOS server, built from their plan (plan.json): their domain, SSH key and the packs
# they picked. This file is the base (access, firewall, HTTPS, shared admin password); each pack's
# NixOS flavour is nix/services/<pack-id>.nix, all imported here and switched on by the plan.
{ config, lib, pkgs, plan, ... }:
let
  d = plan.domain;
  has = s: builtins.elem s plan.services;
  secrets = "/var/lib/setupvps";
  adminPw = "${secrets}/admin_password";
  site = upstream: { forceSSL = true; enableACME = true; locations."/" = { proxyPass = upstream; proxyWebsockets = true; }; };
in {
  imports = map (f: ./services + "/${f}") (builtins.attrNames (builtins.readDir ./services));
  _module.args.setupvps = { inherit d has secrets adminPw site; };

  system.stateVersion = "26.11";
  networking.hostName = plan.hostname or "setupvps";
  time.timeZone = plan.timezone or "UTC";

  # Boots on BIOS and UEFI machines (the installer makes both partitions).
  # (defaults for a disk the ISO installer partitioned; convert.sh overrides them for the existing disk)
  boot.loader.grub = { enable = true; efiSupport = lib.mkDefault true; efiInstallAsRemovable = lib.mkDefault true; };
  boot.loader.efi.efiSysMountPoint = lib.mkDefault "/boot";
  # Boot messages on the screen (provider's VNC console) and the serial port.
  boot.kernelParams = [ "console=ttyS0,115200" "console=tty0" ];
  boot.loader.grub.extraConfig = "serial --unit=0 --speed=115200; terminal_input serial console; terminal_output serial console";

  # Access: the customer's SSH key only.
  services.openssh = { enable = true; settings = { PasswordAuthentication = false; KbdInteractiveAuthentication = false; PermitRootLogin = "prohibit-password"; }; };
  users.users.root.openssh.authorizedKeys.keys = plan.ssh_keys;
  networking.firewall.allowedTCPPorts = [ 22 80 443 ];
  services.fail2ban.enable = true;

  # Small servers: compressed swap in RAM, plus the swap partition the installer made.
  zramSwap.enable = true;
  nix.settings.experimental-features = [ "nix-command" "flakes" ];
  nix.gc = { automatic = true; dates = "weekly"; options = "--delete-older-than 14d"; };
  system.autoUpgrade = { enable = false; };   # updates: rebuild from the pinned flake (later: from our side)

  # One admin password for every app, made on the server at first boot (never leaves it).
  systemd.services.setupvps-secrets = {
    wantedBy = [ "multi-user.target" ];
    before = [ "multi-user.target" ];
    serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
    script = ''
      install -d -m 0711 ${secrets}
      [ -s ${adminPw} ] || { printf '%sAa9_' "$(${pkgs.openssl}/bin/openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | head -c 20)" > ${adminPw}; chmod 0600 ${adminPw}; }
    '';
  };

  security.acme = {
    acceptTerms = true; defaults.email = plan.acme_email or "acme@setupvps.co";
    # test setups use Let's Encrypt's staging service (untrusted certificates, no rate limits)
    defaults.server = lib.mkIf (plan ? acme_server) plan.acme_server;
  };
  services.nginx = {
    enable = true;
    recommendedProxySettings = true; recommendedTlsSettings = true; recommendedGzipSettings = true;
  };

  # Extra software picked in a custom pack: top-level nixpkgs attributes (setupvps.co checks every
  # name against its index of this nixpkgs release before it gets here).
  environment.systemPackages = (with pkgs; [ curl htop ]) ++ map (name: pkgs.${name}) (plan.packages or [ ]);
  environment.etc."setupvps/plan.json".text = builtins.toJSON plan;
}
