# Navidrome (pack "navidrome", NixOS flavour): music.<domain> to listen, files.<domain> (File Browser)
# to upload music. Both admins are "admin" with the shared password, as in the Docker flavour.
{ config, lib, pkgs, setupvps, ... }:
let
  inherit (setupvps) d site adminPw;
  music = "/var/lib/music";
  fbDb = config.services.filebrowser.settings.database;
in
{
  config = lib.mkIf (setupvps.has "navidrome") {
    services.navidrome = { enable = true; settings = { Address = "127.0.0.1"; Port = 4533; MusicFolder = music; }; };
    # File Browser runs as navidrome, so what you upload is readable by Navidrome.
    services.filebrowser = {
      enable = true; user = "navidrome"; group = "navidrome";
      settings = { address = "127.0.0.1"; port = 8081; root = music; };
    };
    services.nginx.virtualHosts."music.${d}" = site "http://127.0.0.1:4533";
    services.nginx.virtualHosts."files.${d}" = site "http://127.0.0.1:8081" // { extraConfig = "client_max_body_size 2G;"; };
    # File Browser's admin, before its first start (otherwise it makes one with a random password).
    systemd.services.setupvps-filebrowser-admin = {
      wantedBy = [ "multi-user.target" ]; before = [ "filebrowser.service" ]; requiredBy = [ "filebrowser.service" ];
      after = [ "setupvps-secrets.service" ]; requires = [ "setupvps-secrets.service" ];
      serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
      path = [ pkgs.filebrowser pkgs.util-linux ];
      script = ''
        [ -s ${fbDb} ] && exit 0
        install -d -o navidrome -g navidrome ${dirOf fbDb}
        fb() { runuser -u navidrome -- filebrowser -d ${fbDb} "$@"; }
        fb config init >/dev/null
        fb users add admin "$(cat ${adminPw})" --perm.admin >/dev/null
      '';
    };
    systemd.services.setupvps-navidrome-admin = {
      wantedBy = [ "multi-user.target" ]; after = [ "navidrome.service" "setupvps-secrets.service" ];
      requires = [ "navidrome.service" "setupvps-secrets.service" ];
      serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
      path = [ pkgs.curl pkgs.jq ];
      script = ''
        for i in $(seq 1 60); do curl -fs http://127.0.0.1:4533/ping >/dev/null && break; sleep 3; done
        jq -n --arg p "$(cat ${adminPw})" '{username:"admin", password:$p}' \
          | curl -s -H 'Content-Type: application/json' -d @- http://127.0.0.1:4533/auth/createAdmin >/dev/null || true
      '';
    };
  };
}
