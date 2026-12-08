# Nextcloud (pack "nextcloud", NixOS flavour): cloud.<domain>, PostgreSQL, Redis, admin "admin".
{ config, lib, pkgs, setupvps, ... }:
let
  inherit (setupvps) d adminPw;
  # The newest Nextcloud this nixpkgs ships (NixOS makes you pick a major version explicitly).
  names = builtins.filter (n: builtins.match "nextcloud[0-9]+" n != null) (builtins.attrNames pkgs);
  newest = lib.last (lib.sort (a: b: lib.toInt (lib.removePrefix "nextcloud" a) < lib.toInt (lib.removePrefix "nextcloud" b)) names);
in {
  config = lib.mkIf (setupvps.has "nextcloud") {
  services.nextcloud = {
    enable = true; package = pkgs.${newest}; hostName = "cloud.${d}"; https = true;
    database.createLocally = true; configureRedis = true; maxUploadSize = "10G";
    config.dbtype = "pgsql";
  };
  services.nginx.virtualHosts."cloud.${d}" = { forceSSL = true; enableACME = true; };
  # NixOS no longer creates the admin itself: add "admin" with the shared password once installed.
  systemd.services.setupvps-nextcloud-admin = {
    wantedBy = [ "multi-user.target" ]; after = [ "nextcloud-setup.service" "setupvps-secrets.service" ];
    requires = [ "nextcloud-setup.service" "setupvps-secrets.service" ];
    serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
    script = ''
      occ=${config.services.nextcloud.occ}/bin/nextcloud-occ
      $occ user:info admin >/dev/null 2>&1 && exit 0
      OC_PASS="$(cat ${adminPw})" $occ user:add --password-from-env --group admin admin
    '';
  };
};
}
