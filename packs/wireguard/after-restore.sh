#!/usr/bin/env bash
# Run by the backup agent after a backup from another server was restored here.
echo "NOTE: The VPN server's address changed to $NEW_IP. In the WireGuard admin page, set Host to $NEW_IP, then re-import each device's configuration (or edit its Endpoint)."
