#!/bin/bash
# Install/refresh the secure-share systemd units:
#   secure-share.service           start the stack at boot (+ apply the jail)
#   secure-share-fw.timer          every 10 min: keep the stack RUNNING and re-apply
#                                  the jail (docker flushes DOCKER-USER on restart)
#   secure-share-watchdog.timer    every 2 min: heal a half-stopped stack
#
# The unit files carry an @@SS_ROOT@@ placeholder that is replaced with this
# checkout's absolute path at install time. Needs root (run with sudo).
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")"
ROOT="$PWD"
SUDO=""; [ "$(id -u)" = "0" ] || SUDO="sudo"

UNITS="secure-share.service secure-share-fw.service secure-share-fw.timer \
secure-share-watchdog.service secure-share-watchdog.timer"

for u in $UNITS; do
  sed "s|@@SS_ROOT@@|$ROOT|g" "systemd/$u" | $SUDO tee "/etc/systemd/system/$u" >/dev/null
done
$SUDO systemctl daemon-reload
$SUDO systemctl enable secure-share.service secure-share-fw.timer secure-share-watchdog.timer
$SUDO systemctl start secure-share-fw.timer secure-share-watchdog.timer
$SUDO systemctl is-enabled secure-share.service secure-share-fw.timer secure-share-watchdog.timer
