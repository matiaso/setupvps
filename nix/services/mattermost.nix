# Mattermost (pack "mattermost", NixOS flavour): chat.<domain>, admin "admin" (system admin) with the
# shared password and a first team, like the Docker flavour.
{ config, lib, pkgs, setupvps, ... }:
let inherit (setupvps) d site adminPw; cfg = config.services.mattermost; in
{
  config = lib.mkIf (setupvps.has "mattermost") {
    services.mattermost = {
      enable = true; siteUrl = "https://chat.${d}"; siteName = "Mattermost";
      host = "127.0.0.1"; port = 8065; socket.enable = true; database.create = true;
    };
    services.nginx.virtualHosts."chat.${d}" = site "http://127.0.0.1:8065";
    systemd.services.setupvps-mattermost-admin = {
      wantedBy = [ "multi-user.target" ]; after = [ "mattermost.service" "setupvps-secrets.service" ];
      requires = [ "mattermost.service" "setupvps-secrets.service" ];
      serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
      path = [ pkgs.mmctl pkgs.util-linux ];
      script = ''
        for i in $(seq 1 100); do [ -S ${cfg.socket.path} ] && break; sleep 3; done
        mm() { runuser -u mattermost -- env MMCTL_LOCAL_SOCKET_PATH=${cfg.socket.path} mmctl --local "$@"; }
        for i in $(seq 1 30); do mm system status >/dev/null 2>&1 && break; sleep 3; done
        mm user list 2>/dev/null | grep -q '\badmin\b' && exit 0
        mm user create --email admin@${d} --username admin --password "$(cat ${adminPw})" --system-admin >/dev/null
        mm team create --name team --display-name "My Team" >/dev/null
        mm team users add team admin >/dev/null
      '';
    };
  };
}
