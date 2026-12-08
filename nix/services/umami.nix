# Umami (pack "umami", NixOS flavour): analytics.<domain>, admin "admin" with the shared password.
{ config, lib, pkgs, setupvps, ... }:
let inherit (setupvps) d site adminPw secrets; in
{
  config = lib.mkIf (setupvps.has "umami") {
    services.umami = {
      enable = true; createPostgresqlDatabase = true;
      settings = { APP_SECRET_FILE = "${secrets}/umami-app-secret"; HOSTNAME = "127.0.0.1"; PORT = 3001; DISABLE_TELEMETRY = true; };
    };
    services.nginx.virtualHosts."analytics.${d}" = site "http://127.0.0.1:3001";
    systemd.services.setupvps-umami-secret = {
      wantedBy = [ "multi-user.target" ]; before = [ "umami.service" ]; requiredBy = [ "umami.service" ];
      serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
      script = ''
        install -d -m 0711 ${secrets}
        [ -s ${secrets}/umami-app-secret ] || { ${pkgs.openssl}/bin/openssl rand -hex 32 > ${secrets}/umami-app-secret; chmod 600 ${secrets}/umami-app-secret; }
      '';
    };
    # Umami starts with admin / "umami": replace that well-known password with the shared one.
    systemd.services.setupvps-umami-admin = {
      wantedBy = [ "multi-user.target" ]; after = [ "umami.service" "setupvps-secrets.service" ];
      requires = [ "umami.service" "setupvps-secrets.service" ];
      serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
      path = [ pkgs.curl pkgs.jq ];
      script = ''
        u=http://127.0.0.1:3001
        for i in $(seq 1 60); do curl -fs $u/api/heartbeat >/dev/null && break; sleep 3; done
        token=$(curl -fs -H 'Content-Type: application/json' -d '{"username":"admin","password":"umami"}' $u/api/auth/login | jq -r '.token // empty') || true
        [ -n "$token" ] || exit 0   # already changed
        jq -n --arg p "$(cat ${adminPw})" '{currentPassword:"umami", newPassword:$p}' \
          | curl -fs -H "Authorization: Bearer $token" -H 'Content-Type: application/json' -d @- $u/api/me/password >/dev/null
      '';
    };
  };
}
