#!/bin/bash
# secure-share — network segregation.
#
# Two subnets, jailed independently:
#   10.210.50.0/24  public stack  (nginx + pingvin)   — internet-facing
#   10.210.51.0/24  manager stack (filebrowser)       — tailnet-only, WRITES to the library
#
# Each may talk only to itself. Neither may reach the LAN (192.168/16), the
# tailnet (100.64/10), any other docker network (10/8, 172.16/12), link-local,
# multicast, the host, or — by default — the internet. Because each chain drops
# 10.0.0.0/8 except its own /24, the two stacks also cannot reach EACH OTHER:
# a compromised public proxy has no route to the one container that can write.
#
# Set ALLOW_INTERNET=1 if you ever enable SMTP/OAuth in Pingvin.
# Idempotent. Docker wipes DOCKER-USER on daemon restart, so
# secure-share-fw.timer re-runs this every 10 minutes.
#
# Runs as root directly (systemd). As a non-root user it uses sudo if available,
# otherwise it borrows root through the docker group (a privileged --net=host
# container) — useful on appliance-style hosts with no sudo.
set -euo pipefail

JAILS="SECSHARE:10.210.50.0/24 SSADMIN:10.210.51.0/24"
ALLOW_INTERNET="${ALLOW_INTERNET:-0}"
[ "$ALLOW_INTERNET" = "1" ] && TAIL_RULE="RETURN" || TAIL_RULE="DROP"

read -r -d '' SCRIPT <<EOF || true
set -e
export PATH=/usr/sbin:/sbin:/usr/bin:/bin:\$PATH

for jail in $JAILS; do
  chain=\${jail%%:*}
  subnet=\${jail##*:}

  # --- egress jail for forwarded traffic (container -> anywhere) ------------
  iptables -N \$chain 2>/dev/null || true
  iptables -F \$chain
  iptables -A \$chain -d \$subnet -j RETURN
  for net in 192.168.0.0/16 10.0.0.0/8 172.16.0.0/12 100.64.0.0/10 169.254.0.0/16 127.0.0.0/8 224.0.0.0/4 198.18.0.0/15; do
    iptables -A \$chain -d \$net -j DROP
  done
  iptables -A \$chain -j $TAIL_RULE

  iptables -C DOCKER-USER -s \$subnet -j \$chain 2>/dev/null || iptables -I DOCKER-USER 1 -s \$subnet -j \$chain

  # --- the host itself (container -> host services) -------------------------
  # Replies to connections the host opened stay allowed; the container may never
  # initiate anything towards the host.
  while iptables -D INPUT -s \$subnet -j DROP 2>/dev/null; do :; done
  while iptables -D INPUT -s \$subnet -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT 2>/dev/null; do :; done
  iptables -I INPUT 1 -s \$subnet -j DROP
  iptables -I INPUT 1 -s \$subnet -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT

  if [ "\${VERBOSE:-0}" = "1" ]; then echo "--- \$chain (\$subnet) ---"; iptables -S \$chain; fi
done

if [ "\${VERBOSE:-0}" = "1" ]; then
  echo "--- DOCKER-USER ---"; iptables -S DOCKER-USER
  echo "--- INPUT ---";       iptables -S INPUT | grep 10.210.5 || true
fi
EOF

if [ "$(id -u)" = "0" ]; then
  VERBOSE="${VERBOSE:-0}" sh -c "$SCRIPT"
elif command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
  sudo VERBOSE="${VERBOSE:-0}" sh -c "$SCRIPT"
else
  docker run --rm --privileged --net=host -v /:/host -e VERBOSE="${VERBOSE:-0}" \
    alpine:3.22 chroot /host sh -c "$SCRIPT"
fi
