{
  # setupvps.co on NixOS (experiment): one shared installer ISO + a server built from the customer's plan.
  #   convert.sh                         turns a fresh Ubuntu/Debian server into NixOS in place (main path)
  #   nix build .#iso                    the ISO (optional fast path where custom ISOs can be booted)
  #   nixosConfigurations.server         what the ISO installs, from plan.json + hardware-configuration.nix
  #   nixosConfigurations.server-example the same with plan.example.json, to check it evaluates and builds
  description = "setupvps.co NixOS servers";
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

  outputs = { self, nixpkgs }:
    let
      system = "x86_64-linux";
      server = plan: hardware: nixpkgs.lib.nixosSystem {
        inherit system;
        specialArgs = { inherit plan; };
        modules = [ hardware ./server.nix ];
      };
    in {
      nixosConfigurations = {
        installer = nixpkgs.lib.nixosSystem {
          inherit system;
          specialArgs = { inherit self nixpkgs; };
          modules = [ "${nixpkgs}/nixos/modules/installer/cd-dvd/installation-cd-minimal.nix" ./installer.nix ];
        };
        # Written by the installer next to this file on the target disk.
        server = server (builtins.fromJSON (builtins.readFile ./plan.json)) ./hardware-configuration.nix;
        server-example = server (builtins.fromJSON (builtins.readFile ./plan.example.json)) {
          boot.loader.grub.device = "/dev/vda";
          fileSystems."/" = { device = "/dev/disk/by-label/nixos"; fsType = "ext4"; };
        };
      };
      packages.${system} = {
        iso = self.nixosConfigurations.installer.config.system.build.isoImage;
        # nixos-generate-config & co, pinned like the rest, for convert.sh on Ubuntu/Debian
        tools = nixpkgs.legacyPackages.${system}.nixos-install-tools;
      };
    };
}
