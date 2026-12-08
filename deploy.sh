#!/bin/bash
# secure-share — deploy / redeploy the whole stack from source in this repo.
# Safe to re-run at any time.
set -euo pipefail
cd "$(dirname "$0")"

[ -f .env ] || { echo "no .env — copy .env.example to .env and fill it in" >&2; exit 1; }
set -a; . ./.env; set +a
: "${SS_HOST:?}" "${SS_DATA_DIR:?}" "${SS_LIBRARY_DIR:?}" "${SS_CONFIG_DIR:?}" "${SS_LIBRARY_PATH:?}"

APPDATA=$SS_CONFIG_DIR
DATA=$SS_DATA_DIR

echo "==> syncing runtime config to $APPDATA"
mkdir -p "$APPDATA/nginx"
# The public library lives behind a random path segment kept in .env, so the
# nginx config is rendered from a template rather than copied verbatim.
sed "s|__LIBRARY_TOKEN__|${SS_LIBRARY_PATH}|g" nginx/secure-share.conf.tmpl \
    > "$APPDATA/nginx/secure-share.conf"
mkdir -p "$APPDATA/ui" "$APPDATA/fbq"
cp ui/index.html "$APPDATA/ui/index.html"
# The manager's config is owned by this repo; its database is not.
cp manager/config.yaml "$APPDATA/fbq/config.yaml"

echo "==> ensuring data directory $DATA"
mkdir -p "$DATA"

echo "==> starting containers"
docker compose -f "$PWD/docker-compose.yml" up -d

# nginx does not notice that its mounted config changed, and compose only
# recreates a container when the COMPOSE file changes — so a config-only edit
# (e.g. rotating SS_LIBRARY_PATH) would silently keep serving the old rules.
# Validate, then reload, every time.
if docker ps --format '{{.Names}}' | grep -q '^secure-share-proxy$'; then
  echo "==> reloading nginx"
  if docker exec secure-share-proxy nginx -t >/dev/null 2>&1; then
    docker exec secure-share-proxy nginx -s reload >/dev/null 2>&1
    echo "    config valid, reloaded"
  else
    echo "    NGINX CONFIG INVALID — not reloading. Details:"
    docker exec secure-share-proxy nginx -t
    exit 1
  fi
fi

echo "==> applying network segregation"
./harden-network.sh >/dev/null
echo "    firewall rules applied"

echo "==> waiting for the app to become healthy"
for i in $(seq 1 60); do
  if curl -fs -m 3 http://127.0.0.1:8866/api/health >/dev/null 2>&1; then
    echo "    healthy after ${i}s"; break
  fi
  sleep 1
  [ "$i" = 60 ] && { echo "    TIMED OUT — check: docker logs secure-share-app"; exit 1; }
done

echo
echo "admin   (tailnet only): https://${SS_HOST}:8465/"
echo "shares  (funnel)      : https://${SS_HOST}/s/<share-id>"
echo "library (funnel)      : https://${SS_HOST}/library/<token>/   (./bin/secure-share status prints it)"
echo "manager (tailnet only): https://${SS_HOST}:8466/"
