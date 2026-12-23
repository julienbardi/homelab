# Updating pinned dependencies

`make deps-updates` only reports hints. It never edits a pin.
Updating is a deliberate, one-dependency-at-a-time change.

## Procedure

1. Run `make deps-updates` and pick one `⬆️` line.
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
| age, sops, checkmake | `mk/20_deps.mk` | none — `go install` tools, version only |
| caddy | `mk/40_nas-caddy.mk` | none — `xcaddy build`, version only |
| acme.sh | `mk/05_bootstrap_acme.mk` | none — git checkout, version only |
| rclone | `mk/86_kopia.mk` | none — version only |
| authentik | `authentik/docker-compose.yml` | none — image tag |
| crowdsec | `netbird/docker-compose.yml` | none — image tag |
| immich | `immich/.env.in` | none — major only (`v3` → `v4`) |

## Manual updates (updater refuses)

- **pandoc** — upstream publishes no checksum file. Download
  `pandoc-<v>-1-amd64.deb`, run `sha256sum` on it, then edit
  `PANDOC_VERSION` and `PANDOC_SHA256` in `mk/20_deps.mk`.
- **yq** — upstream `checksums` is a multi-hash blob, not a
  parseable `<sha256>  <filename>` list. Download `yq_linux_amd64`,
  run `sha256sum` on it, then edit `YQ_VERSION` and `YQ_SHA256`
  in `mk/config.mk`.
- **openssh** — no published checksum, and `OPENSSH9_SHA256` is a
  `CHANGE_ME` placeholder until set by hand. Download the tarball
  from `cdn.openbsd.org`, run `sha256sum` on it, then edit
  `OPENSSH9_VERSION` and `OPENSSH9_SHA256` in
  `mk/80_openssh9_pi.mk`.
- **jellyfin** — image is `:latest` (unpinned). Pin
  `jellyfin/docker-compose.yml.in` deliberately if a fixed
  version is wanted.

## Not checked

Floating / apt-managed / digest-pinned dependencies have no pin
to update: librespeed, netbird dashboard/server, open-webui,
pangolin site-agent, xcaddy, Node.js, python `qrcode`,
dnsdist, unbound, prometheus, tailscale, knot-dnsutils,
immich postgres/valkey. See the inventory header in
`mk/96_deps_updates.mk`.
