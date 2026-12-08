# secure-share

![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)
![Docker Compose](https://img.shields.io/badge/docker-compose-2496ED?logo=docker&logoColor=white)
![nginx](https://img.shields.io/badge/nginx-1.31-009639?logo=nginx&logoColor=white)
![Tailscale Funnel](https://img.shields.io/badge/Tailscale-Funnel%20%2B%20Serve-242424?logo=tailscale&logoColor=white)
![Pingvin Share](https://img.shields.io/badge/Pingvin%20Share-v1.13.0-6f42c1)
![iptables](https://img.shields.io/badge/firewall-iptables%20DOCKER--USER-critical)

A self-hosted, **defence-in-depth public file drop**. Hand a stranger a download
link from a home server without giving them a foothold on the host or the home
network: no port-forwarding, no login form on the internet, and every container
locked in its own iptables network jail.

Built on [Pingvin Share](https://github.com/stonith404/pingvin-share),
[FileBrowser Quantum](https://github.com/gtsteffaniak/filebrowser), nginx and
[Tailscale Funnel/Serve](https://tailscale.com/kb/1223/funnel). The threat model
and the reasoning behind every layer is in **[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)**.

## Features

- **Two-door nginx** — the same app is served through a *public* server block that
  hard-404s login, sign-up, admin and user APIs, and an *admin* block reachable only
  from the tailnet. There is no credential surface on the internet-facing side.
- **Zero inbound ports** — TLS terminates at Tailscale's edge (Funnel for the public
  door, tailnet-only Serve for admin). Host ports bind to `127.0.0.1` only.
- **Network jails** — each stack gets its own /24 and a dedicated `DOCKER-USER`
  chain that drops the LAN, the tailnet, every other Docker network, link-local,
  multicast, the host itself and (by default) the internet.
- **Split blast radius** — the read-only public proxy and the read-write manager
  sit on separate jailed networks and *cannot reach each other*.
- **Public library** — a static, bookmarkable browse page over a read-only folder,
  served by nginx `autoindex` behind a rotatable capability URL. Resumable (HTTP
  Range) downloads, plus a plain-HTML `_raw/` listing for `wget -r`.
- **Expiring one-off links** — per-share expiry, password and max-view limits, and
  reverse-share "upload to me" links, from the web UI or a CLI.
- **Self-healing** — systemd timers re-apply the jail (Docker flushes `DOCKER-USER`
  on restart) and restart a half-stopped stack, while respecting deliberate stops.
- **Hardened containers** — `no-new-privileges`, dropped capabilities, memory and
  PID limits, tmpfs scratch space, pinned image versions.

## Architecture

```mermaid
flowchart LR
    internet((Internet)) -->|Funnel :443| pub
    tailnet((Tailnet devices)) -->|Serve :8465| adm
    tailnet -->|Serve :8466| mgr_port

    subgraph host["Host (nothing exposed on LAN/WAN)"]
        pub["127.0.0.1:8865"]
        adm["127.0.0.1:8866"]
        mgr_port["127.0.0.1:8867"]

        subgraph jail1["Jail SECSHARE · 10.210.50.0/24"]
            nginx_pub["nginx :8080<br/>PUBLIC door<br/>auth/admin/users = 404"]
            nginx_adm["nginx :8081<br/>ADMIN door<br/>login rate-limited"]
            pingvin["Pingvin Share<br/>:3000"]
            lib_ro[("Library<br/>read-only")]
        end

        subgraph jail2["Jail SSADMIN · 10.210.51.0/24"]
            fbq["FileBrowser Quantum<br/>manager"]
            lib_rw[("Library<br/>read-write")]
        end

        pub --> nginx_pub
        adm --> nginx_adm
        mgr_port --> fbq
        nginx_pub --> pingvin
        nginx_adm --> pingvin
        nginx_pub --> lib_ro
        fbq --> lib_rw
    end

    jail1 -. "DROP: LAN, tailnet, other docker nets, host, internet" .-> lan[("LAN / tailnet / internet")]
    jail1 -. "no route between jails" .- jail2
```

| Door | URL | Who can reach it |
|---|---|---|
| **Share links** | `https://<node>.<tailnet>.ts.net/s/<id>` | anyone with that link (Funnel) |
| **Public library** | `https://<node>.<tailnet>.ts.net/library/<token>/` | anyone with that link (Funnel) |
| **Admin** (Pingvin) | `https://<node>.<tailnet>.ts.net:8465/` | tailnet only (Serve) |
| **Manager** (drag & drop) | `https://<node>.<tailnet>.ts.net:8466/` | tailnet only (Serve) |

A stranger who pokes at the root of the public URL gets a 404 — there is no login
form to attack.

## Quick start

Requirements: Linux host with Docker + Compose v2, Tailscale (with MagicDNS and
HTTPS certificates enabled), `iptables`, Python 3.

```bash
git clone https://github.com/DezusAZ/secure-share.git && cd secure-share
cp .env.example .env && chmod 600 .env
$EDITOR .env                      # set SS_HOST, the three dirs, PUID/PGID, secrets

./deploy.sh                       # render nginx config, start stack, apply jail, health-check

# Tailnet-only doors (admin + manager)
tailscale serve --bg --https=8465 http://127.0.0.1:8866
tailscale serve --bg --https=8466 http://127.0.0.1:8867

# Public door — needs one-time Funnel approval by the tailnet owner
./enable-funnel.sh                # prints the approval URL if still needed
./enable-funnel.sh off            # kill switch

sudo ./install-systemd.sh         # boot start, 10-min jail keeper, 2-min watchdog
```

Then open the admin URL, create the Pingvin admin account (matching
`SS_ADMIN_USERNAME`/`SS_ADMIN_PASSWORD`), and set the application settings listed
in [ARCHITECTURE.md](docs/ARCHITECTURE.md#application-level-settings)
(registration off, unauthenticated shares off, secure cookies on, …).

### Everyday use

```bash
./bin/secure-share send ./talk.mp4 --expires 7-days --password '<pw>' --max-views 5
./bin/secure-share inbox --max-uses 3     # an upload link to give someone else
./bin/secure-share list                   # what's live right now
./bin/secure-share rm <share-id>
./bin/secure-share status                 # URLs, Funnel state, storage, library link
./rotate-link.sh                          # new library token; old link 404s instantly
```

`--expires` takes `1-hour`, `1-day`, `7-days`, `1-month`, `never`. Directories are
zipped automatically. Recipients need no account. Sharing **copies** a file into
Pingvin's storage, so the original is never exposed and deleting a share never
touches it.

For very large publications, `make-archive.sh <dir>` builds a stored (no-deflate)
zip into the library atomically (dotfile + rename, invisible until complete),
`verify-archive.sh <dir>` checks it against the source (sizes, sampled CRC32,
full `testzip`), and `checksum-archive.sh <name>` publishes a SHA-256 beside it.

## Configuration

All settings live in `.env` (see [.env.example](.env.example)).

| Variable | Purpose |
|---|---|
| `SS_HOST` | Node's MagicDNS name, `<node>.<tailnet>.ts.net` |
| `SS_PUBLIC_URL` | Public base URL for share links (`https://$SS_HOST`) |
| `SS_ADMIN_URL` | Loopback URL of the admin nginx block, used by the CLI (`http://127.0.0.1:8866`) |
| `SS_DATA_DIR` | Pingvin's share storage — the **only** mount the app gets |
| `SS_LIBRARY_DIR` | Public library folder (read-only to the proxy, read-write to the manager) |
| `SS_CONFIG_DIR` | Rendered nginx config, browse-page UI, manager DB; `PAUSED` file here stops the keeper |
| `SS_WORK_DIR` | Optional staging dir for zipping folders in `secure-share send` |
| `SS_PUID` / `SS_PGID` | uid/gid the containers write files as |
| `SS_ADMIN_USERNAME` / `SS_ADMIN_PASSWORD` | Pingvin admin account for the CLI |
| `SS_LIBRARY_PATH` | Random capability token in the library URL (`./rotate-link.sh` rotates it) |
| `SS_MANAGER_USERNAME` / `SS_MANAGER_PASSWORD` | FileBrowser Quantum login (reference) |
| `ALLOW_INTERNET` | Env for `harden-network.sh`; `1` permits jail egress to the internet (e.g. SMTP) |

Fixed ports: `8865` public, `8866` admin, `8867` manager (all `127.0.0.1`);
subnets `10.210.50.0/24` and `10.210.51.0/24`.

## Verifying the jail

Print the live rules:

```bash
VERBOSE=1 ./harden-network.sh       # SECSHARE / SSADMIN chains, DOCKER-USER hooks, INPUT rules
```

Probe from inside each jailed network (a throwaway container on the same subnet
is subject to the same chain). Only the first probe should succeed:

```bash
docker run --rm --network secure-share-net alpine:3.22 sh -c '
  for t in 10.210.50.10:3000 10.210.51.10:80 192.168.1.1:80 100.100.100.100:53 1.1.1.1:443; do
    nc -zw3 ${t%:*} ${t#*:} && echo "OPEN    $t" || echo "blocked $t"; done'
```

Expected: `OPEN 10.210.50.10:3000` (nginx ↔ Pingvin), everything else blocked —
the manager network, the LAN, the tailnet and the internet. Repeat with
`--network secure-share-admin-net` to confirm the manager cannot reach the public
stack. Check the public door from outside the tailnet:

```bash
curl -s -o /dev/null -w '%{http_code}\n' https://<node>.<tailnet>.ts.net/            # 404
curl -s -o /dev/null -w '%{http_code}\n' -X POST https://<node>.<tailnet>.ts.net/api/auth/signIn   # 404
```

## Security considerations

Residual risks, stated plainly (more in [ARCHITECTURE.md](docs/ARCHITECTURE.md#residual-risks--worth-knowing)):

- **Links are bearer tokens.** A share link or the library URL works for whoever
  holds it. Use passwords, max-views and short expiries for anything sensitive;
  rotate the library token if it leaks.
- **The library is genuinely public.** Everything in `SS_LIBRARY_DIR` — including
  stray notes — is downloadable by anyone with the link. The random path stops
  scanners, not sharing.
- **Funnel publishes the node name.** `<node>.<tailnet>.ts.net` appears in public
  DNS and Certificate Transparency logs; only the public nginx block answers on it.
- **An app vulnerability exposes only what was shared.** A Pingvin compromise
  reaches `SS_DATA_DIR` and, via the jail, nothing else. The proxy has the library
  read-only.
- **The manager is the most sensitive component** (it can write to the public
  folder). It is tailnet-only and network-isolated, but anyone on the tailnet with
  its password can publish files. FileBrowser's own share links are disabled on
  purpose: they would point at the tailnet-only port.
- **The jail depends on timers.** Docker flushes `DOCKER-USER` on daemon restart;
  the keeper re-applies it within 10 minutes. Brief windows after a Docker restart
  are possible.
- **Root-equivalent helper.** On hosts without sudo, `harden-network.sh` falls back
  to a privileged `--net=host` container — anyone in the `docker` group is already
  root-equivalent, but be aware of it.
- **No auto-update.** `docker compose pull && ./deploy.sh` after bumping the pinned
  tags in `docker-compose.yml`.

## License

[MIT](LICENSE) © 2026 DezusAZ
