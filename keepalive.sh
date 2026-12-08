#!/bin/bash
# Make sure the share is actually RUNNING, then make sure it is jailed.
#
# Why this exists: twice the stack was stopped by something outside this
# project — an OS update / storage maintenance stopping the systemd unit. Its `ExecStop=docker compose stop` marks the containers *explicitly
# stopped*, so `restart: unless-stopped` correctly refuses to restart them, and
# nothing recovered it until someone noticed. The first outage lasted 11 days, the
# second 2. The old timer only re-applied iptables, so it faithfully maintained a
# firewall around containers that no longer existed.
#
# Called every 10 min by secure-share-fw.timer, so the worst-case outage is ~10 min.
#
# OFF SWITCH: create ${SS_CONFIG_DIR}/PAUSED and this does nothing, so the share
# can be deliberately taken down without a timer fighting you.
set -uo pipefail
cd "$(dirname "$(readlink -f "$0")")"
set -a; . ./.env; set +a

PAUSE="${SS_CONFIG_DIR:?}/PAUSED"
if [ -e "$PAUSE" ]; then
  echo "paused ($PAUSE exists) — not starting anything"
  exit 0
fi

DOCKER=/usr/bin/docker
COMPOSE="$PWD/docker-compose.yml"
running=$("$DOCKER" compose -f "$COMPOSE" ps --services --filter status=running 2>/dev/null | wc -l)
want=$("$DOCKER" compose -f "$COMPOSE" config --services 2>/dev/null | wc -l)

if [ "$running" -lt "$want" ]; then
  echo "$(date -Is) only $running/$want services running — starting"
  "$DOCKER" compose -f "$COMPOSE" up -d
  # nginx will not notice a config change across a recreate; validate and reload.
  if "$DOCKER" ps --format '{{.Names}}' | grep -q '^secure-share-proxy$'; then
    "$DOCKER" exec secure-share-proxy nginx -t >/dev/null 2>&1 \
      && "$DOCKER" exec secure-share-proxy nginx -s reload >/dev/null 2>&1
  fi
else
  echo "$(date -Is) $running/$want services running"
fi

# Always re-assert the jail: docker flushes DOCKER-USER on daemon restart.
./harden-network.sh
echo "jail applied"
