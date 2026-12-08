#!/bin/bash
# Issue a brand-new public library link and kill the old one immediately.
# Use this if the link leaks, gets posted somewhere it shouldn't, or you just
# want to cut off everyone who has the current one.
set -euo pipefail
cd "$(dirname "$0")"

OLD=$(grep '^SS_LIBRARY_PATH=' .env | cut -d= -f2)
NEW=$(python3 -c "import secrets;print(secrets.token_urlsafe(18).replace('_','-'))")
sed -i "s|^SS_LIBRARY_PATH=.*|SS_LIBRARY_PATH=$NEW|" .env

./deploy.sh >/dev/null
set -a; . ./.env; set +a

echo
echo "  Old link is dead:  /library/$OLD/"
echo "  New link is live:  https://${SS_HOST}/library/$NEW/"
echo
echo "  Anyone holding the old one now gets a 404. Re-send the new one to the"
echo "  people who should still have access."
echo
