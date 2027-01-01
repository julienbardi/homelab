# Updating pinned dependencies

`make deps-updates` only reports hints. It never edits a pin.
Updating is a deliberate, one-dependency-at-a-time change.

## Procedure


1. Run `make deps-updates` and pick one `⬆️` line. The `⬆️`
   lines are `$(VLOG)`-gated, so with `VERBOSE=0` (default) only
   the `NOTE:` line shows — run `VERBOSE=1 make deps-updates` to
   see the `⬆️` lines with the current → latest versions.
2. Dry-run the update (shows the planned edits, writes nothing):

   ```sh
   make deps-update DEP=go
   ```

3. Apply it (both gates required):

   ```sh
   make deps-update DEP=go DEPS_UPDATE_APPLY=1 DEPS_UPDATE_CONFIRM=go
   ```

4. Review `git diff`. The updater refuses to touch a file with
   uncommitted changes, refuses when already up to date, and
   refuses when the latest version or checksum cannot be fetched
   or validated — no partial writes.
5. Run the dependency's install target (e.g. `make install-pkg-go`)
   and verify it converges.
6. Commit via the PR workflow
   (`docs/GitHub PR Workflow and Cleanup Guide.md`).

One dependency per PR. Never run the updater for several deps in
one go: a bad upstream release should be bisectable.

## What the updater does

| Dep | Pin file | Checksum |
|---|---|---|
| go | `mk/20_deps.mk` | fetched from `go.dev/dl/?mode=json` |
| kopia | `mk/20_deps.mk` | fetched from upstream `checksums.txt` |
| headscale | `mk/81_headscale.mk` | fetched from upstream `checksums.txt` (stable releases only; `-beta`/`-rc` skipped) |
| gitleaks | `mk/config.mk` | fetched from upstream `*_checksums.txt` |
| pandoc | `mk/20_deps.mk` | computed by downloading the `.deb` (upstream publishes no checksum file) |
| yq | `mk/config.mk` | computed by downloading the binary (upstream `checksums` is a multi-hash blob) |
| openssh | `mk/80_openssh9_pi.mk` | computed by downloading the tarball (no published checksum) |
| age, sops, checkmake | `mk/20_deps.mk` | none — `go install` tools, version only |
| caddy | `mk/40_nas-caddy.mk` | none — `xcaddy build`, version only |
| acme.sh | `mk/05_bootstrap_acme.mk` | none — git checkout, version only |
| rclone | `mk/86_kopia.mk` | none — version only |
| authentik | `authentik/docker-compose.yml` | none — image tag |
| crowdsec | `netbird/docker-compose.yml` | none — image tag |
| immich | `immich/.env.in` | none — major only (`v3` → `v4`) |
| jellyfin | `mk/85_jellyfin.mk` | none — image tag (Docker Hub tag verified to exist before editing; stable releases only) |

## Manual updates (updater refuses)

None currently — every checked dependency has a supported
`deps-update` plan.

Note: pandoc, yq, and openssh hashes are computed from a
TLS download rather than verified against an upstream-published
checksum. The installers then verify the pin against the same
upstream asset, so a corrupted download fails at install time
rather than silently pinning a bad hash.

## Not checked

Floating / apt-managed / digest-pinned dependencies have no pin
to update: librespeed, netbird dashboard/server, open-webui,
pangolin site-agent, xcaddy, Node.js, python `qrcode`,
dnsdist, unbound, prometheus, tailscale, knot-dnsutils,
immich postgres/valkey. See the inventory header in
`mk/96_deps_updates.mk`.
