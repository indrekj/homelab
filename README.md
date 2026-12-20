# Homelab

Docker Compose manifests for my TrueNAS Community Edition.

This is not meant for public consumption — everything is tuned for my hardware
and domain. I publish it as a backup and so others can crib from it.

## Services

| Service        | Image                              | Exposed on          |
|----------------|------------------------------------|---------------------|
| traefik        | `traefik`                          | `:80`, `:443` |
| home-assistant | `homeassistant/home-assistant`     | `homeassistant.urgas.eu` via Traefik, LAN `:5683/udp` (CoIoT) |
| mosquitto      | `eclipse-mosquitto`                | LAN `:1883` |
| plex           | `plexinc/pms-docker`               | `plex.urgas.eu` via Traefik, LAN `:32400` |
| postgresql     | `postgres`                         | internal only (`homelab` network) |
| gluetun        | `qmcgaw/gluetun`                   | none on the host. AirVPN forwards the peer port through the tunnel |
| qbittorrent    | `lscr.io/linuxserver/qbittorrent`  | `qbittorrent.urgas.eu` via Traefik, peers only through gluetun |
| whisper        | `rhasspy/wyoming-whisper`          | internal only — `whisper:10300` (Wyoming) |
| piper          | `rhasspy/wyoming-piper`            | internal only — `piper:10200` (Wyoming) |
| prowlarr       | `lscr.io/linuxserver/prowlarr`     | `prowlarr.urgas.eu` via Traefik |
| radarr         | `lscr.io/linuxserver/radarr`       | `radarr.urgas.eu` via Traefik |
| sonarr         | `lscr.io/linuxserver/sonarr`       | `sonarr.urgas.eu` via Traefik |
| bazarr         | `lscr.io/linuxserver/bazarr`       | `bazarr.urgas.eu` via Traefik |
| recyclarr      | `ghcr.io/recyclarr/recyclarr`      | none — daily cron sync, no UI |
| unpackerr      | `golift/unpackerr`                 | none — polls the *arr queues to extract RAR releases, no UI |
| cleanuparr     | `ghcr.io/cleanuparr/cleanuparr`    | `cleanuparr.urgas.eu` via Traefik |
| seerr          | `ghcr.io/seerr-team/seerr`         | `seerr.urgas.eu` via Traefik |
| tautulli       | `ghcr.io/tautulli/tautulli`        | `tautulli.urgas.eu` via Traefik |
| scrutiny       | `ghcr.io/analogj/scrutiny`         | `scrutiny.urgas.eu` via Traefik |
| homepage       | `ghcr.io/gethomepage/homepage`     | `homepage.urgas.eu`, `home.urgas.eu` via Traefik |

Tags are deliberately absent here. Every image is pinned to an exact tag in its
`services/<name>/docker-compose.yml`, and that file is the only place a version
is recorded — repeating it in this table just meant a second commit after every
Dependabot bump, and a table that was wrong whenever someone forgot. Two
service directories do not match their rows: `services/voice-assist/` defines
both whisper and piper, and `services/qbittorrent/` also defines gluetun.

Traefik handles TLS for everything under `urgas.eu` using a Let's Encrypt
wildcard cert obtained via the Cloudflare DNS-01 challenge.

Routing is declared centrally in `services/traefik/dynamic/routes.yml` (the
file provider) rather than through per-container `traefik.*` labels. The cost
is that adding a service means editing that file too; there is no
auto-discovery.

**No container in this stack mounts the Docker socket.** `:ro` on a socket
mount protects only the file, not the API, so any container holding it can
create privileged containers and take root on the host. Traefik gave it up by
moving to the file provider; Homepage gave it up by dropping its live
container-status tiles. Keep it that way — if something needs the Docker API,
put a `docker-socket-proxy` in front of it rather than mounting the socket.

**Every container runs with `cap_drop: ALL` and `no-new-privileges:true`**, and
adds back only what it demonstrably needs. New services should follow suit.
There are six shapes:

| Shape | Capabilities added | Services |
|-------|--------------------|----------|
| s6 init that drops to a service user (linuxserver, Plex) | `CHOWN`, `DAC_OVERRIDE`, `FOWNER`, `SETUID`, `SETGID`, `KILL` | plex, qbittorrent, radarr, sonarr, prowlarr, bazarr |
| s6 init that stays root | `CHOWN`, `DAC_OVERRIDE`, `FOWNER` | home-assistant |
| Starts as root, drops itself via setuid | `SETUID`, `SETGID` | mosquitto |
| Reads SMART data from raw drives, stays root | `SYS_RAWIO`, `SYS_ADMIN`, `SETUID`, `SETGID` | scrutiny |
| Creates a VPN tunnel and its firewall rules | `NET_ADMIN` | gluetun |
| Already starts as a non-root uid, or needs nothing | none | traefik, postgresql, seerr, tautulli, recyclarr, unpackerr, cleanuparr, homepage, whisper, piper |

The s6 capabilities are for the init, not the application. s6 chowns `/config`,
and in the linuxserver images and Plex it then drops to `PUID`/`PGID`, so the
app itself runs with none of them. `SETUID`/`SETGID` are for that drop, and
`KILL` lets the root supervisor signal its non-root children. Home Assistant's
s6 never changes uid (HA stays root), so it needs only the chown set.

`NET_BIND_SERVICE` is not needed to bind `:80` and `:443`. Docker sets
`net.ipv4.ip_unprivileged_port_start=0` inside every container network
namespace, so no port is privileged there and Traefik binds both with no
capabilities at all. Mosquitto's entrypoint chowns `/mosquitto/data`, but that
directory is not mounted, ships owned by `mosquitto`, and the chown is wrapped
in `|| true`, so it gets no chown capabilities either.

Scrutiny holds the strongest set and is the only container with `SYS_ADMIN`. smartctl needs `SYS_RAWIO` for SATA drives
and `SYS_ADMIN` for the NVMe health log, and Debian cron needs `SETUID` and
`SETGID` to start the scheduled collector, even as root. Running it as one
container instead of the hub/spoke split (privileged collector, unprivileged
web and InfluxDB) gives those capabilities to the web UI too. That was a
deliberate trade-off for a LAN-only dashboard. See the comment in
`services/scrutiny/docker-compose.yml`.

Plex is the one service that maps a host GPU device: `/dev/dri`, for hardware
transcoding on the Ryzen 5600G's iGPU. That needs no extra capability —
access to a device node is a file-mode check, not a capability check — but it
does need the host's `render` (107) and `video` (44) gids as supplementary
groups, because PMS runs as 568 and the nodes are mode 0660. See the comment
in `services/plex/docker-compose.yml`.

`NET_RAW` is deliberately absent everywhere. It is what ICMP `ping` monitors and
DHCP-based discovery want, and it also permits ARP spoofing against every other
container on the shared `homelab` bridge. Nothing here currently needs it — add
it back per-service, with a comment, if that changes.

**Resource limits** (`deploy.resources.limits`) are set only on the small
always-on services: home-assistant, mosquitto, homepage, tautulli,
scrutiny, whisper and piper. For those, hitting the cap means a bug, not load.
The media services (plex, gluetun, qbittorrent, the *arrs, unpackerr, cleanuparr,
seerr) and the infra (traefik, postgresql, recyclarr) are uncapped on purpose.
Their spikes, such as transcodes, hash rechecks and RAR extraction, are this
host's main job, and a wrong cap throttles exactly that work. Follow this split for new services.

**Logs are kept at warning and above.** Most services set this in their
compose file. Traefik, Home Assistant and PostgreSQL are already there by
default. Three settings live in app data instead, so a reset config silently
reverts them:

| Service | Setting | Where |
|---------|---------|-------|
| plex | `logDebug="0"` (on by default) | `Preferences.xml`, or Settings → General → Advanced |
| tautulli | `verbose_logs = 0` (on by default) | `config.ini` |
| cleanuparr | `log_level = 'warning'` | `general_configs` in `cleanuparr.db`, or Settings → General |

Plex, qBittorrent, Unpackerr, Bazarr, Tautulli, Whisper and Piper have no
warning level, so they run at their lowest one, info. Sonarr, Radarr and
Prowlarr send only warnings to stdout but keep their file logs at info,
because any higher level turns the file logs off completely. Recyclarr is
left at its default: its cron script passes `RECYCLARR_LOG_LEVEL` as one
`--log <level>` argument, which recyclarr rejects, so the daily sync fails.

## Layout

```
.
├── docker-compose.yml           # aggregates all services via `include:`
├── .env                         # secrets (gitignored) — see .env.example
├── .github/dependabot.yml       # weekly PRs bumping pinned image tags
├── host/                        # scripts that TrueNAS cron jobs run on the host
└── services/
    ├── traefik/
    │   ├── docker-compose.yml
    │   └── dynamic/              # routing table for every service (file provider)
    ├── home-assistant/docker-compose.yml
    ├── mosquitto/
    │   ├── docker-compose.yml
    │   └── config/               # mosquitto.conf, acl
    ├── plex/docker-compose.yml
    ├── postgresql/docker-compose.yml
    ├── qbittorrent/docker-compose.yml
    ├── voice-assist/docker-compose.yml
    ├── prowlarr/docker-compose.yml
    ├── radarr/docker-compose.yml
    ├── sonarr/docker-compose.yml
    ├── bazarr/docker-compose.yml
    ├── recyclarr/
    │   ├── docker-compose.yml
    │   └── config/               # declarative TRaSH-Guides sync config (recyclarr.yml)
    ├── unpackerr/docker-compose.yml
    ├── cleanuparr/
    │   ├── docker-compose.yml
    │   └── allowlist/            # malware blocker allowlist: video, subtitles, RAR volumes
    ├── seerr/docker-compose.yml
    ├── tautulli/docker-compose.yml
    ├── scrutiny/docker-compose.yml
    └── homepage/
        ├── docker-compose.yml
        └── config/               # declarative dashboard config (settings, services, widgets)
```

Each `services/<name>/docker-compose.yml` starts on its own with `docker
compose up` from that directory. The root `docker-compose.yml` just `include:`s
all of them for convenience. Three things do not come along with a single
service, though:

1. **Secrets.** Compose reads `.env` from the directory it is invoked in, not
   from the repo root, so a per-directory run needs `--env-file ../../.env`.
   Required secrets use `${VAR:?}`, so without it the up fails with a named
   variable instead of starting misconfigured. traefik, postgresql, recyclarr,
   unpackerr, plex, qbittorrent and mosquitto all read variables.
2. **Relative bind mounts.** traefik (`./dynamic`), mosquitto (`./config`),
   homepage (`./config`), recyclarr (`./config`) and cleanuparr
   (`./allowlist`) mount paths relative to the checkout. Those five cannot be
   pasted into TrueNAS's "Install Custom App" UI as they are. The rest can.
   All of them are directory mounts on purpose: rsync deploys replace files
   via rename, and a running container keeps the old inode of a single-file
   mount.
3. **HTTP routing.** A service pasted on its own comes up reachable on the
   `homelab` network but unrouted until its router and service blocks are added
   to `services/traefik/dynamic/routes.yml`.

## Bootstrap

Secrets come first and are set up locally, not on the host: run
`cp .env.example .env` in the local checkout and fill it in. `.env` is
gitignored but not rsync-excluded, so the deploy rsync below is what ships it
to the server.

The TrueNAS web UI must be moved off ports 80 and 443 (System Settings →
General → GUI). Stock TrueNAS binds them on every interface, so Traefik's
`80:80`/`443:443` publish otherwise fails with "address already in use" and
no route comes up.

One-time setup on the TrueNAS host:

```sh
# Shared network that all services attach to
docker network create homelab

# App data dataset. The apps make small writes into large files (Postgres 8K
# pages, SQLite 4K pages, logs), and ZFS rewrites a whole record for each
# change, so at the 128K default an 8K page write cost 128K. Records below 16K
# gain little: each changed record also rewrites its 32K indirect block, about
# 12K after compression. recordsize applies only to newly written files, so
# changing it later needs a file-level copy (rsync). zfs send keeps old sizes.
# The move from 128K cut each SSD's writes by about a third.
zfs create -o recordsize=16K ssd-storage/homelab

# Close a ZFS transaction group (txg) every 15 s instead of 5 s. Each txg has
# a fixed cost of about 360 KB per SSD, whatever the apps wrote, so this cut
# each SSD's writes from 103 KB/s to 57 KB/s. A power cut can now lose up to
# 15 s of writes that apps did not fsync. Postgres fsyncs its commits, so they
# survive. 30 s would save only about 20% more. The setting is global and a
# reboot resets it, so a TrueNAS post-init script sets it.
midclt call initshutdownscript.create '{"type": "COMMAND", "command": "echo 15 > /sys/module/zfs/parameters/zfs_txg_timeout", "when": "POSTINIT"}'

# Remove old images every Saturday, or they pile up with each version bump:
# 65 unused images held about 19 GB on 2026-11-06. It also removes images with
# no container yet, and Docker pulls those again on the next deploy. It runs
# just before the weekly SSD trim at 04:00, so the trim covers the freed blocks.
midclt call cronjob.create '{"user": "root", "description": "Prune unused Docker images (weekly)", "command": "docker image prune -af", "schedule": {"minute": "30", "hour": "3", "dom": "*", "month": "*", "dow": "6"}}'

# Report unhealthy and stopped containers to Home Assistant. See "Container
# health alerts" below.
midclt call cronjob.create '{"user": "root", "description": "Report container health to Home Assistant", "command": "/mnt/ssd-storage/homelab-repo/host/container-health.sh", "schedule": {"minute": "*/5", "hour": "*", "dom": "*", "month": "*", "dow": "*"}}'

# Persistent directories (bind mounts)
mkdir -p /mnt/ssd-storage/homelab/{traefik,home-assistant/config,plex/config,postgresql/pgdata,gluetun,qbittorrent/config,prowlarr/config,radarr/config,sonarr/config,bazarr/config,recyclarr/config,cleanuparr/config,seerr/config,tautulli/config,scrutiny/config,scrutiny/influxdb,voice-assist/whisper,voice-assist/piper}

# unpackerr bind-mounts downloads/ directly. If it does not exist yet Docker
# creates it root-owned, and qBittorrent (568) can no longer write downloads.
# The *arrs and qBittorrent mount the whole dataset, so nothing else needs
# pre-creating.
#
# downloads/, movies/ and series/ must stay plain directories inside the one
# hdd-storage/media ZFS dataset. Hardlinks cannot cross datasets, so a child
# dataset per directory makes every *arr import a silent full copy.
install -d -o 568 -g 568 /mnt/hdd-storage/media/downloads

# postgresql, seerr, tautulli, recyclarr and cleanuparr run as `apps` (568)
# with `cap_drop: ALL`, so they can write only what they already own, and none
# of them chowns for itself. The s6 images (plex, the *arrs, qbittorrent) do
# their own chown and are not listed here.
chown -R 568:568 /mnt/ssd-storage/homelab/{postgresql/pgdata,seerr/config,tautulli/config,recyclarr/config,cleanuparr/config}

# Scrutiny stays root inside the container, and `cap_drop: ALL` takes away
# DAC_OVERRIDE, so root can only write files it actually owns. A stray file
# owned by anyone else fails with a permission error.
chown -R 0:0 /mnt/ssd-storage/homelab/scrutiny/{config,influxdb}

# acme.json must be mode 600 or Traefik refuses to use it. Guarded because
# `install` replaces an existing file: re-running it would wipe the issued
# certificates, and a running Traefik would keep writing to the old inode.
[ -e /mnt/ssd-storage/homelab/traefik/acme.json ] || install -m 600 /dev/null /mnt/ssd-storage/homelab/traefik/acme.json
```

### Home Assistant behind Traefik

HA's own configuration lives in the untracked config bind mount, and one
setting there is required for routing to work at all: HA rejects proxied
requests with a 400 unless the proxy is trusted. On a fresh install add this
to `configuration.yaml` (the range covers the `homelab` docker network,
172.16.1.0/24, and matches what the live host runs today):

```yaml
http:
  use_x_forwarded_for: true
  trusted_proxies:
    - 172.16.0.0/16
```

### qBittorrent WebUI host whitelist

qBittorrent's own settings live in its config directory, not in compose, so
they are not captured by this repo and a recreated config silently reverts to
the insecure default. One matters for security: **Web UI → "Server domains"**
must not be left at `*`. That wildcard disables host-header validation, which
is the check that stops a hostile web page from DNS-rebinding a browser on the
LAN onto the WebUI. Set it to the hostnames that actually reach it:

```
qbittorrent.urgas.eu;qbittorrent
```

Both entries are required — the first is what Traefik forwards, the second is
what Radarr and Sonarr use to reach the API directly over the `homelab`
network. Editing `qBittorrent.conf` by hand instead of via the UI needs the
value **quoted**, or Qt reads the `;` as an INI comment and drops everything
after it, locking out the *arrs with a 401. Stop the container before editing;
qBittorrent rewrites the file on exit.

The compose file carries a healthcheck that greps the live config for this
setting, and for the "Enable Host header validation" toggle being switched off
(`HostHeaderValidation=false` in `[WebUI]`), which bypasses the whitelist entirely. A
reverted whitelist or a disabled check shows up as `unhealthy` in `docker ps`
instead of passing silently.

### qBittorrent VPN

qBittorrent shares the network of the `gluetun` container, which keeps a
WireGuard tunnel to AirVPN. Peers and trackers see the AirVPN exit IP, not the
home IP. The gluetun firewall drops qBittorrent's internet traffic while the
tunnel is down, so a failed tunnel stops torrents and does not leak. Prowlarr
and the *arrs stay on the home IP.

The `qbittorrent` hostname is a network alias on gluetun, so Traefik and the
*arrs still use `http://qbittorrent:8080`.

The peer port is `AIRVPN_PORT` in `.env`. Reserve it under Client Area -> Ports
for TCP and UDP, and leave its local port empty. qBittorrent must listen on the
same number as the public port, because it announces its listen port to
trackers. The router forwards no port for this service.

gluetun picks a Latvian server. Tallinn has one AirVPN server, and it was over
100% load when this was set up (2026-11-06). Riga had four servers at 27-65%.
That choice can go stale, so check [AirVPN's status page](https://airvpn.org/status/)
if speeds drop.

gluetun connects only to servers in its own list. The list built into the
image goes stale: AirVPN replaced all four Riga servers by 2026-11-30, and
the tunnel stayed down for 20 days. `UPDATER_PERIOD` refreshes the list
through the tunnel, so it cannot help once every known server is gone. The
symptom is `unhealthy` in `docker ps` and `0 B received` from
`nsenter -t $(docker inspect gluetun --format '{{.State.Pid}}') -n wg show`.
Fetch the list over the home IP, then restart:

```sh
docker run --rm --cap-drop ALL -v /mnt/ssd-storage/homelab/gluetun:/gluetun \
  qmcgaw/gluetun:v3.41.3 update -enduser -providers airvpn
docker compose up -d --force-recreate gluetun && docker compose up -d
```

qBittorrent is bound to `tun0` (Options -> Advanced -> Network interface). This
setting lives in `qBittorrent.conf` as `Session\Interface=tun0` and
`Session\InterfaceName=tun0`, so a reset config loses it. The healthcheck then
shows `unhealthy`. It is required. gluetun repairs a dropped tunnel in seconds by creating a new `tun0`. Without
the binding, qBittorrent never listens on the new interface and stalls until it
restarts, with nothing wrong in `docker ps`. With it, qBittorrent listened again
within seconds in three forced reconnects, with no restart.

Known weakness: if the gluetun container itself is restarted or replaced,
qBittorrent keeps its old, dead network. Plain `docker compose up -d` detects
this and recreates qBittorrent. `docker compose up -d gluetun` on its own does
not. After a crash, run `docker compose up -d`. Nothing leaks in that state.

## Deployment

Sync files to the target server:

```sh
rsync -avz --delete \
  --exclude '.git' --exclude '.claude' \
  --filter 'P /.env*' \
  ./ root@192.168.1.55:/mnt/ssd-storage/homelab-repo
```

`--delete` keeps the server copy equal to the local tree, so files removed
from the repo do not linger on the server. The one kind of server-side file
that is not in the local tree, and is protected from it, is `.env` backups
(`P /.env*`). `.env` itself does ship with the rsync. That is how secrets
reach the server. `.claude` is excluded because rsync knows nothing of
gitignore and would otherwise ship local scratch state, such as Claude Code
worktrees. No container writes into the checkout: every relative bind mount
in it is read-only.

Update services on the remote server:

```sh
ssh root@192.168.1.55 "cd /mnt/ssd-storage/homelab-repo && docker compose pull && docker compose up -d"
```

## Running

```sh
docker compose up -d                          # start everything
docker compose down                           # stop everything
docker compose pull && docker compose up -d   # update images
```

## Image updates

Every image here is pinned, and `.github/dependabot.yml` opens one grouped PR a
week against `master` covering all of `services/*/docker-compose.yml`. Grouped
because one PR per service file for a homelab is noise. `directories: ["/services/*"]`
picks up new services automatically. Adding one needs no change there, only
an entry in the majors ignore list described below.

Two things it deliberately does not do. It carries no vulnerability data for
container images: the `docker-compose` ecosystem does version updates only, so
a PR means "a newer tag exists", never "the tag you are on has a CVE". And
merging deploys nothing: the stack is deployed by the manual rsync above, so a
merged PR is only a change of intent until that runs.

Majors are ignored in `dependabot.yml`, because the grouped PR is meant to be
merged on sight and must not quietly carry a breaking change. Postgres majors
mean a dump and restore of the recorder, traefik majors rename static-config
flags, and the *arrs migrate their databases one-way. Majors are done by hand
as their own change. Minor and patch bumps still come through. The trade-off
is that no PR announces a new major exists.

The ignore is listed per image rather than as `*`, with Home Assistant left
out. HA uses calendar versions, so its January release (2026.12 to 2027.1)
parses as a major, and a blanket ignore would silently stop its updates for
the year. Dependabot has no exemption syntax, so a new service with a
breaking-major policy needs its own entry in that list.

## Secrets

Secrets live in a gitignored `.env` file at the repo root. See `.env.example`
for the full list. Compose picks it up automatically only when it is invoked
from the repo root. Running a single service from its own directory needs
`--env-file ../../.env`. Required secrets are referenced as `${VAR:?}`, so a
missing or misnamed one fails the up instead of expanding to an empty string.
The one optional variable is `PLEX_CLAIM`, read once at first start.

## Home Assistant

### Shelly Devices

Gen1 Shellies report to Home Assistant over **CoIoT**. Set their peer address
to `192.168.1.55:5683`.

Gen2 and newer Shellies need no setup on the device. Home Assistant's Shelly
integration connects to them over HTTP. Leave their MQTT off: the broker does
not accept anonymous clients, and nothing reads Shelly topics. Their outbound
WebSocket option does not work with this stack: it needs
`ws://<HA>:8123/api/shelly/ws`, and port 8123 is not published (HA is only
reachable through Traefik on 443).

### MQTT logins

Home Assistant (user `homeassistant`) and EMS-ESP (user `ems-esp`) log in to
Mosquitto. Their passwords come from `.env`, and the container builds its
password file from them at every start. The broker refuses anonymous clients,
so nothing else on the LAN can send commands to the boiler. The passwords
travel in cleartext, because port 1883 has no TLS. A new MQTT client needs its
own user: a `.env` variable, a line in the compose `command`, and a section in
`services/mosquitto/config/acl`.

### Container health alerts

Docker marks a failing container `unhealthy` and tells no one. gluetun stayed
unhealthy for 20 days before anyone noticed. Now a phone push goes out when a
container stays unhealthy, restarting, exited, dead or never started for 10
minutes. A second push replaces it once all containers have been fine for 10
minutes.

`host/container-health.sh` runs every 5 minutes from a TrueNAS cron job (see
Bootstrap). It posts the problem list to a Home Assistant webhook. The
`HA_HEALTH_WEBHOOK_ID` variable in `.env` names the webhook. The ID works as a
password, and this repo is public.

The Home Assistant side lives in its untracked config, not in this repo:

- Helper `input_text.container_problems` (max 255) holds the latest list.
- Automation "Container health report" has the webhook trigger (POST, local
  only) and copies the list into the helper.
- Automation "Container health alert" pushes the list to
  `notify.mobile_app_pixel_9_pro` once the helper has held the same non-empty
  value for 10 minutes. The wait keeps deploys and VPN reconnects quiet.
- Automation "Container health recovered" pushes "healthy again" once the
  helper has been empty for 10 minutes, and only after an alert. Both pushes
  share the tag `container-health`, so the second replaces the first on the
  phone.

Limits: only 8 of the 20 containers define a healthcheck, so the rest alert
only when they stop or crash-loop. A container stopped on purpose alerts too.
Home Assistant runs on the same host, so a dead host or a dead Home Assistant
sends nothing.
