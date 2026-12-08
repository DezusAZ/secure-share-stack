# secure-share — how the segregation actually works

The goal: hand a stranger a download link without giving them a foothold on the
host or the home network. Four independent layers, each of which would have
to fail for that to happen.

## 1. Nothing is exposed by port-forwarding

There is no router change, no open WAN port, no dynamic DNS. Tailscale's edge
terminates TLS with a real Let's Encrypt certificate and forwards **one** path to
**one** local port:

```
internet ──► Tailscale Funnel (:443)  ──► 127.0.0.1:8865 ──► nginx :8080 (PUBLIC)
tailnet  ──► Tailscale Serve  (:8465) ──► 127.0.0.1:8866 ──► nginx :8081 (ADMIN)
                                                             │
                                                             └─► pingvin 10.210.50.10:3000
```

Both host ports are bound to `127.0.0.1`. Nothing on the LAN can connect to them
even from inside the house. Turning the public door off is one command:
`tailscale funnel --https=443 off`.

## 2. The public door is not the admin door

The same application is served through two nginx server blocks. The public one
returns 404 for:

- `/api/auth/*` — sign in, sign up, TOTP, token refresh
- `/api/users*` — user management, `/me`
- `/api/configs/admin*` — instance configuration
- `/api/shares/all`, `/api/reverseShares` (create)
- `/admin*`, `/account*`, `/auth/*`, and `/` itself

What remains is exactly what a recipient needs: `/s/<id>` → `/share/<id>`, the
share-token exchange, file and zip downloads, and `/upload/<token>` for reverse
shares. Credential stuffing has nothing to stuff — there is no login endpoint on
the internet-facing side at all. Login attempts on the tailnet side are rate
limited to 10/minute per IP.

## 3. The container is in a network jail

`harden-network.sh` gives the stack its own subnet (`10.210.50.0/24`) and a
dedicated iptables chain hooked into `DOCKER-USER`:

| destination | verdict |
|---|---|
| its own subnet (nginx ↔ pingvin) | allow |
| `192.168.0.0/16` (the LAN) | drop |
| `100.64.0.0/10` (the tailnet, every machine on it) | drop |
| `10.0.0.0/8`, `172.16.0.0/12` (every other docker network) | drop |
| `169.254.0.0/16`, `224.0.0.0/4`, `198.18.0.0/15` | drop |
| the internet | drop (`ALLOW_INTERNET=1` to relax if SMTP is ever enabled) |

Plus two `INPUT` rules so the container can never *initiate* anything toward the
host itself — replies to connections the host opened stay allowed, nothing else.

Verified from inside the container: the app port is reachable, and the host, the
LAN router, other tailnet machines, other docker networks and the open internet
are all unreachable.

Docker flushes `DOCKER-USER` when the daemon restarts, so
`secure-share-fw.timer` re-applies the jail every 10 minutes and at boot.

## 4. The container can only see the share storage

The only bind mount is `${SS_DATA_DIR}`. The rest of the host filesystem, the
docker socket, and the private archive the files originally came from are not
mounted. The app drops to an unprivileged user (`SS_PUID` / `SS_PGID`), runs with
`no-new-privileges`, and the proxy runs with all capabilities dropped except the
four nginx needs to drop privileges. Memory and PID limits are set on both.

## The public library

Separate from Pingvin, and deliberately simpler: `${SS_LIBRARY_DIR}`
is bind-mounted **read-only** into the proxy and served by nginx `autoindex` under
a random base path. No application, no database, no auth code — the only verbs
that exist are GET and HEAD on a read-only mount, so there is no upload path, no
injection surface and no session to steal. Range requests work, so a 4 GB video
resumes instead of restarting.

Two properties worth being explicit about:

- **It is genuinely public.** Anyone with the link, forever, until you rotate
  `SS_LIBRARY_PATH` or delete the location block. It is a capability URL, not a
  password — treat forwarding the link as equivalent to handing over the files.
- **The random path is anti-scanning, not anti-sharing.** It stops a bot walking
  the hostname from finding ~100 GB to leech. It does nothing once the link is
  posted somewhere.

The private archive the public files are published from lives on a different
disk and is not mounted into any container in this stack — verified from inside
the proxy.

## The manager, and why it is on its own network

The GUI that can **write** to the public folder is the most dangerous component
here, so it is kept as far from the internet as the design allows:

- It is on a **separate docker network** (`10.210.51.0/24`). Because each jail
  chain drops `10.0.0.0/8` except its own `/24`, the internet-facing proxy and
  the manager **cannot reach each other** — verified in both directions. A
  compromised public proxy has no route to the one container that can modify files.
- It is published on `127.0.0.1:8867` and fronted by **Tailscale Serve only**
  (`:8466`). It is never added to Funnel. There is no public path to it at all.
- It runs as `SS_PUID:SS_PGID`, so files it writes stay user-owned rather
  than landing as root or as a container-local uid.
- It is **FileBrowser Quantum**, not `filebrowser/filebrowser` — the original is
  archived as of 2026-09-01 with known unfixed security advisories, which is not
  something to run over a folder that feeds a public endpoint.

Note the asymmetry that makes the whole thing hold together: the public proxy
mounts the library **read-only**, the manager mounts it **read-write**, and the
two cannot talk. Publishing and editing are separate blast radii.

## Application-level settings

Applied at deploy time and visible under Administration → Configuration:

| setting | value | why |
|---|---|---|
| `share.allowRegistration` | `false` | nobody can create an account |
| `share.allowUnauthenticatedShares` | `false` | only signed-in users create shares |
| `share.shareIdLength` | `12` | link ids are not guessable |
| `general.showHomePage` | `false` | no public landing page |
| `general.secureCookies` | `true` | session cookies only travel over HTTPS |
| `general.sessionDuration` | `7 days` | shorter than the 3-month default |
| `share.maxSize` | 50 GB | per-share ceiling |

Per-share controls, set when you create a link: expiry, password, and a maximum
view count.

## Residual risks — worth knowing

- **A share link is a bearer token.** Anyone it is forwarded to can download the
  files until it expires. Use `--password` and `--max-views` for anything
  sensitive, and prefer short expiries.
- **Funnel makes the node name public.** `<node>.<tailnet>.ts.net` already
  resolves in public DNS (and lands in Certificate Transparency logs); Funnel
  means port 443 on it now answers. Only the
  public nginx block is behind it.
- **A Pingvin vulnerability would expose the share storage** — the files you
  chose to share, and nothing else. That is the whole point of copying files into
  a separate space instead of mounting the archive.
- **Keep it patched.** `docker compose pull && ./deploy.sh` picks up new Pingvin
  releases; there is no auto-update.
