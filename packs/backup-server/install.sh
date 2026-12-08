#!/usr/bin/env bash
# restic REST server (append-only, one private folder per user), behind Caddy.
set -euo pipefail
. "$(dirname "$0")/../lib/base.sh"
APP=/opt/backup-server
HOME_URL="https://restic.$DOMAIN"   # backup.<domain> is taken by the setupvps backup agent
BACKUP_EXCLUDE="repos"              # the customer's restic repositories aren't backed up again

prepare_server
mkdir -p "$APP/repos" "$APP/users"
start_apps

log "Configuring"
wait_http http://rest-server:8000/healthz   # 401 without a login counts as up
# The image starts with an empty password file (nobody can sign in). Add or update "admin".
detail "Setting up the admin account"
printf '%s' "$ADMIN_PW" | dc exec -T rest-server htpasswd -B -i /users/htpasswd admin >/dev/null 2>&1 \
  || { echo "could not set the admin password" >&2; exit 1; }
printf '%s' "$ADMIN_PW" | dc exec -T rest-server htpasswd -v -i /users/htpasswd admin >/dev/null 2>&1 \
  || { echo "the admin password was not stored" >&2; exit 1; }
# rest-server rereads the file at most every 30 s, and only when a request comes in; SIGHUP
# makes it reload now, so the login works the moment setup is done.
dc kill -s HUP rest-server >/dev/null 2>&1
finish
