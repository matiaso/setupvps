# The shared installer ISO. Boots, finds the customer's plan, installs NixOS with it, powers off.
# It holds no secrets: everything specific to a customer comes from the plan at install time.
{ config, lib, pkgs, self, nixpkgs, ... }:
let
  install = pkgs.writeShellApplication {
    name = "setupvps-install";
    runtimeInputs = with pkgs; [ coreutils util-linux gptfdisk dosfstools e2fsprogs curl jq gnugrep gawk nixos-install-tools config.nix.package systemd ];
    text = builtins.readFile ./install.sh;
  };
in {
  image.baseName = lib.mkForce "setupvps-nixos-installer";
  isoImage.appendToMenuLabel = " (setupvps.co automatic install)";
  boot.kernelParams = [ "console=tty0" "console=ttyS0,115200" ];   # progress on the provider's console and serial
  nix.settings.experimental-features = [ "nix-command" "flakes" ];
  # The flake source and the pinned nixpkgs travel inside the ISO: the install needs no GitHub access.
  environment.etc."setupvps/flake".source = self;
  environment.etc."setupvps/nixpkgs".source = nixpkgs;
  environment.systemPackages = [ install ];

  systemd.services.setupvps-install = {
    description = "setupvps.co: install NixOS from the customer's plan";
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" ]; wants = [ "network-online.target" ];
    path = [ install ];
    environment = { PLAN_URL = "https://setupvps.co/api/nix/plan"; };
    serviceConfig = { Type = "oneshot"; StandardOutput = "journal+console"; StandardError = "journal+console"; };
    script = "setupvps-install";
  };
}
