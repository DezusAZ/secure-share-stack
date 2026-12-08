#!/bin/bash
# Turn the public library + share links ON for the whole internet.
#
# Tailscale will not let a machine publish to the public internet until the
# tailnet OWNER approves it once, in a browser. That approval is the only manual
# step; this script does everything after it, and is safe to re-run.
#
#   ./enable-funnel.sh          turn public access ON
#   ./enable-funnel.sh off      turn it back OFF (instant, everything else keeps working)
set -uo pipefail
cd "$(dirname "$0")"
set -a; . ./.env; set +a
: "${SS_HOST:?set SS_HOST in .env}" "${SS_LIBRARY_PATH:?}"

LIB="https://${SS_HOST}/library/${SS_LIBRARY_PATH}/"

if [ "${1:-on}" = "off" ]; then
  tailscale funnel --https=443 off >/dev/null 2>&1
  echo "Public access is OFF. The link is dead to the outside world."
  echo "Your tailnet-only tools (Share Drop, Pingvin admin) are unaffected."
  exit 0
fi

OUT=$(timeout 25 tailscale funnel --bg --https=443 http://127.0.0.1:8865 </dev/null 2>&1)

if echo "$OUT" | grep -q "not enabled on your tailnet"; then
  URL=$(echo "$OUT" | grep -oE 'https://login\.tailscale\.com/f/funnel\?node=[A-Za-z0-9]+')
  echo
  echo "  NOT DONE YET — one click is needed, and only you can make it."
  echo
  echo "  1. Open this in a browser, signed in as the owner of your tailnet:"
  echo
  echo "       $URL"
  echo
  echo "  2. Approve it (the page has a single button)."
  echo "  3. Run this script again:  ./enable-funnel.sh"
  echo
  exit 1
fi

# The daemon takes a moment to publish; poll rather than guess. Both the command
# output and `funnel status` are accepted as proof it came up.
ok=0
for _ in $(seq 1 10); do
  if echo "$OUT" | grep -q "Available on the internet" || \
     tailscale funnel status 2>/dev/null | grep -q "Funnel on"; then ok=1; break; fi
  sleep 2
done
if [ "$ok" = "1" ]; then
  echo
  echo "  PUBLIC ACCESS IS ON. Share this link with anyone:"
  echo
  echo "      $LIB"
  echo
  echo "  Anything you drop in Share Drop shows up there straight away."
  echo "  Turn it off any time with:  ./enable-funnel.sh off"
  echo
else
  echo "  Funnel did not come up. Raw output was:"
  echo "$OUT"
  exit 1
fi
