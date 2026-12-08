#!/usr/bin/env bash
# Run by the backup agent after a backup from another server was restored here (cwd = the pack
# folder). Odoo keeps its own address (web.base.url) in the database: point it at this server.
set -euo pipefail
dc() { docker compose -f caddy.yml -f compose.yml "$@"; }
dc stop odoo >/dev/null 2>&1
dc run --rm -T -e NEW_DOMAIN="$NEW_DOMAIN" odoo odoo shell -c /etc/odoo/odoo.conf -d odoo --no-http >/dev/null 2>&1 <<'PY'
import os
env['ir.config_parameter'].sudo().set_param('web.base.url', 'https://odoo.' + os.environ['NEW_DOMAIN'])
env.cr.commit()
PY
dc up -d odoo >/dev/null 2>&1
echo "NOTE: Users still sign in with their old email logins (for example admin@$OLD_DOMAIN)."
