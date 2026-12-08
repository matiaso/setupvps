#!/usr/bin/env bash
# Odoo 19 (Community) with PostgreSQL, behind Caddy. Creates the "odoo" database with your admin
# login during install and hides the database manager, so nobody else can create or drop databases.
set -euo pipefail
. "$(dirname "$0")/../lib/base.sh"
APP=/opt/odoo
HOME_URL="https://odoo.$DOMAIN"
DB=odoo

prepare_server
mkdir -p "$APP/data" "$APP/addons"
docker pull -q odoo:19 >/dev/null
OU="$(docker run --rm --entrypoint id odoo:19 -u odoo)" OG="$(docker run --rm --entrypoint id odoo:19 -g odoo)"
chown -R "$OU:$OG" "$APP/data" "$APP/addons"   # Odoo runs as its "odoo" user
# odoo.conf holds the database and master passwords: readable by root and the odoo user only.
cat > "$APP/odoo.conf" <<CONF
[options]
db_host = db
db_port = 5432
db_user = odoo
db_password = $(secret DB_PASSWORD)
admin_passwd = $(secret MASTER_PASSWORD)
dbfilter = ^$DB\$
list_db = False
proxy_mode = True
addons_path = /mnt/extra-addons
data_dir = /var/lib/odoo
workers = 0
limit_time_real = 600
CONF
chown "root:$OG" "$APP/odoo.conf"; chmod 640 "$APP/odoo.conf"
start_apps

log "Configuring"
detail "Waiting for PostgreSQL to start"
for _ in $(seq 1 60); do dc exec -T db pg_isready -qU odoo && break; sleep 3; done
# The database is made here, with Odoo stopped (odoo.conf names no database, so Odoo never starts
# creating one by itself). A database left half-made by an interrupted run is made again.
initialized() { dc exec -T db psql -qtAU odoo -d "$DB" -c "SELECT 1 FROM ir_module_module WHERE name = 'base' AND state = 'installed'" 2>/dev/null | grep -q 1; }
if ! initialized; then
  detail "Creating the database (a few minutes on a small server)"
  dc stop odoo >/dev/null 2>&1
  dc exec -T db dropdb -U odoo --if-exists "$DB"
  dc run --rm -T odoo odoo -c /etc/odoo/odoo.conf -d "$DB" -i base --without-demo=True --stop-after-init --no-http > "$APP/init.log" 2>&1 || true
  initialized || { echo "creating the Odoo database failed:" >&2; tail -20 "$APP/init.log" >&2; exit 1; }
fi
detail "Setting up the admin account"
# Replaces the well-known admin/admin login with admin@<domain> and the generated password.
dc stop odoo >/dev/null 2>&1
dc run --rm -T -e ADMIN_PW="$ADMIN_PW" -e DOMAIN="$DOMAIN" odoo odoo shell -c /etc/odoo/odoo.conf -d "$DB" --no-http > "$APP/admin.log" 2>&1 <<'PY' || true
import os
u = env.ref('base.user_admin')
u.write({'login': 'admin@' + os.environ['DOMAIN'], 'email': 'admin@' + os.environ['DOMAIN'], 'password': os.environ['ADMIN_PW']})
icp = env['ir.config_parameter'].sudo()
icp.set_param('web.base.url', 'https://odoo.' + os.environ['DOMAIN'])
icp.set_param('web.base.url.freeze', 'True')
env.cr.commit()
print('admin-ok')
PY
grep -q 'admin-ok' "$APP/admin.log" || { echo "could not set the Odoo admin:" >&2; tail -20 "$APP/admin.log" >&2; exit 1; }
rm -f "$APP/admin.log"
dc up -d odoo >/dev/null 2>&1
wait_http http://odoo:8069/web/login 600
finish
