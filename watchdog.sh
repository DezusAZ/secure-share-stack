#!/bin/bash
# secure-share — auto-heal watchdog.
#
# Why this exists: once, secure-share.service's ExecStop was interrupted
# mid-run (SIGINT). It stopped 2 of the 3 containers and left the third up, so
# the public library 502'd for 14 hours before anyone noticed. `restart:
# unless-stopped` does NOT rescue that — an explicit `docker compose stop` marks
# containers as deliberately stopped, so Docker leaves them down on purpose.
#
# This checks the things that actually matter and repairs them, WITHOUT fighting
# a deliberate shutdown:
#   * if .watchdog-paused exists            -> do nothing
#   * if secure-share.service is 'inactive' -> the user stopped it on purpose, do nothing
#   * otherwise any container not 'running', or the proxy not answering -> heal
#
# Healing = `docker compose up -d` (restarts stopped containers, no-op if fine)
# followed by re-applying the network jail. Silent when healthy, so the journal
# only ever shows real events.
set -uo pipefail

PROJ="$(dirname "$(readlink -f "$0")")"
COMPOSE="$PROJ/docker-compose.yml"
PAUSE_FILE="$PROJ/.watchdog-paused"
EXPECT=(secure-share-app secure-share-proxy secure-share-manager)
PROXY_URL=http://127.0.0.1:8865/

log() { echo "[secure-share-watchdog] $*"; }

if [ -e "$PAUSE_FILE" ]; then
  log "paused ($PAUSE_FILE present) — not intervening"; exit 0
fi

# Respect a deliberate stop. 'failed' still means it SHOULD be up (that is the
# exact state that incident left behind), so only 'inactive' opts out.
state="$(systemctl is-active secure-share.service 2>/dev/null || true)"
case "$state" in
  inactive|deactivating)
    log "secure-share.service is '$state' — deliberately stopped, not intervening"; exit 0 ;;
esac

problems=()
for c in "${EXPECT[@]}"; do
  s="$(docker inspect -f '{{.State.Status}}' "$c" 2>/dev/null)" || s=missing
  [ "$s" = "running" ] || problems+=("$c=$s")
done

# Token-agnostic liveness: ANY HTTP response means nginx is alive. Don't probe the
# library path — rotate-link.sh can change that token, and a hardcoded one here
# would turn a link rotation into a fake outage.
code="$(curl -s -o /dev/null -m 5 -w '%{http_code}' "$PROXY_URL" 2>/dev/null)" || code=000
[ "$code" = "000" ] && problems+=("proxy-http=unreachable")

if [ "${#problems[@]}" -eq 0 ]; then
  exit 0   # healthy — stay silent
fi

log "UNHEALTHY: ${problems[*]} — healing"
if docker compose -f "$COMPOSE" up -d 2>&1 | sed 's/^/[secure-share-watchdog]   /'; then
  log "compose up -d completed"
else
  log "WARN: compose up -d returned non-zero"
fi

if "$PROJ/harden-network.sh" >/dev/null 2>&1; then
  log "network jail re-applied"
else
  log "WARN: harden-network.sh failed — CHECK THE JAIL MANUALLY"
fi

sleep 5
still=()
for c in "${EXPECT[@]}"; do
  s="$(docker inspect -f '{{.State.Status}}' "$c" 2>/dev/null)" || s=missing
  [ "$s" = "running" ] || still+=("$c=$s")
done
code="$(curl -s -o /dev/null -m 5 -w '%{http_code}' "$PROXY_URL" 2>/dev/null)" || code=000

if [ "${#still[@]}" -eq 0 ] && [ "$code" != "000" ]; then
  log "RECOVERED — all containers running, proxy answering (HTTP $code)"
  exit 0
fi
log "STILL UNHEALTHY after heal: containers=[${still[*]-none}] proxy=$code"
exit 1
