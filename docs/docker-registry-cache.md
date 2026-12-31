# Docker pull-through cache (registry.bardi.ch)

A `registry:2` pull-through proxy on the PVE host, fronted by Caddy.
Local `docker pull` is a cache hit after the first fetch; the upstream
is Docker Hub (`https://registry-1.docker.io`).

## Layout

| Piece | Location |
| ----- | -------- |
| Compose | `registry/docker-compose.yml` (project `registry-cache`) |
| Make targets | `mk/85_registry.mk` |
| Blob store | `/tank/cache/registry` (bind-mounted `registry_data` volume) |
| ZFS dataset | `tank/registry-cache`, mounted at `/tank/cache/registry` |
| Daemon mirror | `mk/20_docker.mk` — `registry-mirrors: ["https://registry.bardi.ch"]` |
| Public entry | `config/caddy/Caddyfile` — `registry.bardi.ch` → `127.0.0.1:5000` |

## Exposure

- The registry binds **loopback only** (`127.0.0.1:5000:5000`). Port 5000
  is never published on any other interface.
- Caddy is the sole entry point. It proxies **GET/HEAD only** and
  answers 405 for everything else; the proxy itself never accepts
  pushes. The cache is therefore read-only by construction.
- Caddy rate-limits `registry.bardi.ch` to 60 requests/min per source
  IP (`registry_zone`).
- The wildcard ECC cert (`*.bardi.ch`) covers `registry.bardi.ch`; no
  per-host cert is needed.

## Blob storage: why not the stamp sharding

The registry's own blob store is already digest-sharded:

`repositories/<name>/_layers/sha256/<aa>/<bb..>/`. Do not apply the
homelab stamp layout to these immutable blobs.

## Storage capacity and cleanup

The blob store is on the large `tank` ZFS pool, in its own dataset with a
1 TB quota (1,000,000,000,000 bytes). This caps cache growth without
limiting other `/tank` data. `make registry-gc` removes only unreferenced
blobs; `make registry-prune` clears the entire cache, so the next pull
fetches its data again from Docker Hub.

On first setup, `registry-cache-dir` creates the dataset only if the
mountpoint is empty. If `/tank/cache/registry` already contains data but
the dataset does not exist, it refuses to cover that data; migrate it
before deploying.

## Reading the status check

`make registry-status` confirms three things: Docker reports the
container running and healthy, the registry answers on PVE's loopback
address, and the HTTPS hostname responds through Caddy. The storage line
identifies the ZFS-backed cache and its 1 TB limit.

A successful check means the service is reachable; it does **not** mean
a particular image is already cached. On a cache miss, the first pull
still fetches the needed image data from Docker Hub.

Use `make registry-cache-list` to list tag manifests recorded in the local
cache. This is not a list of all tags available upstream, and a recorded
manifest does not guarantee that all its layers are already stored locally;
the pull-through cache fetches any missing blobs from Docker Hub on demand.
