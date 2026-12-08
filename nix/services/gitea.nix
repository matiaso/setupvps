# Gitea (pack "gitea", NixOS flavour): git.<domain>, admin "gitadmin" (as in the Docker flavour).
{ config, lib, pkgs, setupvps, ... }:
let inherit (setupvps) d adminPw site; in
{
  config = lib.mkIf (setupvps.has "gitea") {
  services.gitea = {
    enable = true;
    settings = {
      server = { ROOT_URL = "https://git.${d}/"; HTTP_ADDR = "127.0.0.1"; HTTP_PORT = 3000; };
      service.DISABLE_REGISTRATION = true;
    };
  };
  services.nginx.virtualHosts."git.${d}" = site "http://127.0.0.1:3000";
  systemd.services.setupvps-gitea-admin = {
    wantedBy = [ "multi-user.target" ]; after = [ "gitea.service" "setupvps-secrets.service" ];
    requires = [ "gitea.service" "setupvps-secrets.service" ];
    serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
    path = [ config.services.gitea.package pkgs.util-linux ];
    script = ''
      cfg=${config.services.gitea.stateDir}/custom/conf/app.ini
      for i in $(seq 1 30); do [ -f "$cfg" ] && break; sleep 2; done
      g() { runuser -u gitea -- env GITEA_WORK_DIR=${config.services.gitea.stateDir} gitea --config "$cfg" "$@"; }
      g admin user list | grep -q ' gitadmin ' && exit 0
      g admin user create --admin --username gitadmin --email admin@${d} --password "$(cat ${adminPw})" --must-change-password=false
    '';
  };
};
}
