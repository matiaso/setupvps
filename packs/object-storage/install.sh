#!/usr/bin/env bash
# S3-compatible object storage (RustFS) with its web console, behind Caddy.
set -euo pipefail
. "$(dirname "$0")/../lib/base.sh"
APP=/opt/object-storage
HOME_URL="https://console.$DOMAIN"

prepare_server
mkdir -p "$APP/data" "$APP/logs" && chown 10001:10001 "$APP/data" "$APP/logs"   # RustFS runs as uid 10001
start_apps

log "Configuring"
# RustFS answers 503 ("Service not ready: waiting for ...") until storage and IAM are up, so
# wait_http (which accepts any status below 500) can't be used here.
rustfs_status() { dc exec -T caddy wget -S -O /dev/null -T 5 http://rustfs:9000/ 2>&1 || true; }
detail "Waiting for RustFS to start"
start=$SECONDS
until [[ "$(rustfs_status)" =~ HTTP/[0-9.]+\ [1-4][0-9][0-9] ]]; do
  if [ $((SECONDS - start)) -ge 900 ]; then
    echo "RustFS didn't become ready:" >&2; rustfs_status >&2
    dc logs --tail=30 rustfs >&2; tail -n 60 "$APP"/logs/* 2>/dev/null >&2; ls -la "$APP/data" >&2
    exit 1
  fi
  sleep 5
done
detail "RustFS answers: $(rustfs_status | grep -E 'HTTP/|x-rustfs' | tr -s ' ' | tr '\n' ' ')"
# The console pages are served on their own port (9001) under /rustfs/console/.
start=$SECONDS
until console="$(get http://rustfs:9001/rustfs/console/ 2>/dev/null)" && [[ "$console" == *"<html"* ]]; do
  if [ $((SECONDS - start)) -ge 300 ]; then
    echo "the RustFS console doesn't answer:" >&2
    dc exec -T caddy wget -S -O - -T 10 http://rustfs:9001/rustfs/console/ 2>&1 | head -c 1500 >&2 || true
    dc logs --tail=30 rustfs >&2; tail -n 60 "$APP"/logs/* 2>/dev/null >&2
    exit 1
  fi
  sleep 5
done
detail "Admin user: admin (the password from the setup screen)"
BACKUP_EXCLUDE="logs"
finish
