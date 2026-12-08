#!/usr/bin/env bash
# Run by the backup agent after a backup from another server was restored here.
echo "NOTE: The VPN server's address changed to $NEW_IP. Update the server address in each device's Xray app (or import its link again from the panel)."
