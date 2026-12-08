# Vaultwarden (pack "vaultwarden", NixOS only): vault.<domain>, a Bitwarden-compatible password
# manager. Sign-ups are closed: the admin page (vault.<domain>/admin, shared admin password) invites
# people, and an invited address can then create its account (no email server needed).
{ config, lib, pkgs, setupvps, ... }:
let inherit (setupvps) d site; in
{
  config = lib.mkIf (setupvps.has "vaultwarden") {
  services.vaultwarden = {
    enable = true;
    config = { DOMAIN = "https://vault.${d}"; ROCKET_ADDRESS = "127.0.0.1"; ROCKET_PORT = 8222; SIGNUPS_ALLOWED = false; INVITATIONS_ALLOWED = true; };
    environmentFile = "${setupvps.secrets}/vaultwarden.env";   # ADMIN_TOKEN = the shared admin password
  };
  services.nginx.virtualHosts."vault.${d}" = site "http://127.0.0.1:8222";
  systemd.services.setupvps-vaultwarden-env = {
    wantedBy = [ "multi-user.target" ]; before = [ "vaultwarden.service" ]; requiredBy = [ "vaultwarden.service" ];
    after = [ "setupvps-secrets.service" ]; requires = [ "setupvps-secrets.service" ];
    serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
    script = ''
      f=${setupvps.secrets}/vaultwarden.env
      printf 'ADMIN_TOKEN=%s\n' "$(cat ${setupvps.adminPw})" > $f.tmp && chmod 600 $f.tmp && mv $f.tmp $f
    '';
  };
};
}
