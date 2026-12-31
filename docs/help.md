# Homelab Make Targets

> Canonical entrypoints: `make bootstrap` (zero state → functional identity),
> `make homelab-all` / `make all` (steady-state convergence), `make help` (this file).
>
> Contracts honored throughout:
> - Failures always print an actionable recovery (`Fix:` / `Recovery:` line).
> - `verify-*` / `status-*` / `*-check` targets are strictly read-only.
> - Converge targets are idempotent; destructive targets are never implicit.
> - `FORCE=1` is required only where runtime drift reconciliation mutates state.

## Inspect / compile / deploy / verify workflows

Four distinct phases. Keep them separate: an inspect or verify target
must never regenerate, install, or restart anything — it reports drift
and fails loudly with a `Fix:` line naming the converge target to run.
This is enforced by `make check-read-only` (in `lint-fast` / `lint-ci`):
every `status-*` / `verify-*` / `check-*` / `assert-*` / `*-health`
target is classified in `scripts/check-read-only.py`, and the gate
fails if a read-only target's recipe or prerequisite closure mutates
state. Two documented write-probe exceptions exist
(`verify-root-rw`, `verify-var-log-rw` — they create and remove a
single test file to prove writability).

| Phase | Meaning | Examples |
| ----- | ------- | -------- |
| **Inspect** | Read-only observation of live state. No writes, no installs, no service actions. | `make status`, `make status-kernel`, `make help`, `make sysctl-inspect`, `make deps-updates` |
| **Compile** | Render artifacts from repo intent (TSVs, templates) into generated output. No install, no service action. | `make wg-generate`, `make jellyfin-compose-render`, `make ssh-config` |
| **Deploy** | Install compiled artifacts and converge services. Idempotent; may restart/reload. | `make wg-install-router`, `make deploy-unbound`, `make dnsdist-converge`, `make dns-suite-converge`, `make help-docs-install` |
| **Verify** | Read-only assertion that deployed state matches intent. Fails loudly with a `Fix:` line; never remediates. | `make verify-internal-dns`, `make verify-ipv6-invariants`, `make dns-health`, `make check-age-key` |

Rules of thumb:

- Run **inspect** freely, any time, including during incidents.
- Run **verify** after a deploy (or as part of `homelab-all` /
  `service-phase`, which order deploy before verify). A verify failure
  is a report, not a repair — run the named `Fix:` target yourself.
- Run **compile** before **deploy** when the artifact is generated
  (e.g. `make wg-generate && make wg-install-router`).
- Umbrellas that both converge and inspect (e.g. `homelab-all`,
  `dns-suite`, `router-health`) are deploy-phase entrypoints, not
  inspect targets — do not use them as diagnostics.

## 📑 Table of Contents

- [Inspect / compile / deploy / verify workflows](#inspect--compile--deploy--verify-workflows)
- [Core orchestration](#core-orchestration)
- [Host sanity & recovery (HC-001…HC-004)](#host-sanity--recovery-hc-001hc-004)
- [Prerequisites & dependencies](#prerequisites--dependencies)
- [Security & auditing](#security--auditing)
- [Linux fleet updates & maintenance](#linux-fleet-updates--maintenance)
  - [Stamp system](#stamp-system)
- [APT cache proxy (apt-cacher-ng)](#apt-cache-proxy-apt-cacher-ng)
- [System tuning & IPv6 identity](#system-tuning--ipv6-identity)
- [NAS firewall (nftables)](#nas-firewall-nftables)
- [Certificates — internal CA, ACME, router, NAS](#certificates--internal-ca-acme-router-nas)
- [Router (RT-AX86U Pro / Merlin)](#router-rt-ax86u-pro--merlin)
- [WireGuard](#wireguard)
- [Tailnet (Headscale + tailscaled)](#tailnet-headscale--tailscaled)
- [Netbird (server on PVE)](#netbird-server-on-pve)
- [DNS — Unbound, dnsdist, dns-warm](#dns--unbound-dnsdist-dns-warm)
- [Web services — Caddy, websites](#web-services--caddy-websites)
- [Media & apps — Immich, Jellyfin, iSCSI](#media--apps--immich-jellyfin-iscsi)
- [Docker pull-through cache (registry.bardi.ch)](#docker-pull-through-cache-registrybardi-ch)

- [Monitoring & code-server](#monitoring--code-server)
- [Status & observability](#status--observability)
- [Local developer tools & lint](#local-developer-tools--lint)
- [Maintenance & cleanup](#maintenance--cleanup)
- [Notes](#notes)

## Core orchestration

| Target | Purpose |
| ------ | ------- |
- `make help` | Render this documentation (read-only; renders the installed `$DOCS_DIR/help.md`) |
- `make help-docs-install` | Converge: install `docs/help.md` into `$DOCS_DIR` (run once before `make help`) |
| `make bootstrap` | Zero-state → functional identity: sanity, time, security, ACME dirs, apt-proxy, sops, known hosts, secrets |
| `make homelab-all` / `make all` | Full steady-state converge: lint → host-sanity → router-health → IPv6 invariants → apt-proxy → docker prune |
| `make sanity` | Validate DAG variables and core invariants (maps to `assert-sanity`) |
| `make status` | Read-only full system health (kernel, firewall, WG, headscale, monitoring) |
| `make doctor-gh` | Verify GitHub CLI is installed and authenticated |

## Host sanity & recovery (HC-001…HC-006)

Health-check invariants, all wired into `host-sanity` and thus `homelab-all`:

| Check | What it guards |
| ----- | -------------- |
| `verify-root-rw` (HC-001) | `/` writable — P1 guard; RO-root is an incident |
| `verify-boot-rw` (HC-003) | Kernel cmdline contains explicit `rw` (predicts RO-root boots) |
| `verify-e2scrub` (HC-004) | `e2scrub_all.timer` enabled + active (online ext4 scrubbing) |
| `verify-var-log-rw` | `/var/log` (bind-mounted from `tank`) writable |
| `verify-journald-persistent` | Persistent journald configured, active, files exist (256 MB cap) |
| `verify-pmxcfs` | `/etc/pve` accessible, PVE API responds |
| `verify-pve-certs` | pveproxy serves the expected pinned certificate |
| `verify-containerd` / `verify-docker` | Container runtime active |
| `verify-local-dns` | Local zone (`auth.bardi.ch`) resolves via 127.0.0.1 |
| `verify-critical-units` | PVE core units not in failed state |
| `verify-lvm-headroom` (HC-006) | `pve` VG has ≥2 GB free (fail) / ≥4 GB (warn) so e2scrub snapshots can be created |
| `verify-root-space` | Root FS usage < 80% (warn) / < 90% (fail) |

- `make host-sanity` — run all checks (read-only except the two documented write-probe exceptions `verify-root-rw` / `verify-var-log-rw`)
- `make repair-host-after-ro-root` — Recovery for RO-root: remount rw + restart pve-cluster/pvestatd/pveproxy/containerd/docker
- `make e2scrub-configure` — Converge `e2scrub_all.timer` (needs ~2 GB free extents in `pve` VG for snapshot checks)
  - e2scrub snapshot creation silently no-ops when the VG is fully allocated (VFree=0). If `verify-lvm-headroom` fails: the stock `pve/data` thin pool usually over-allocates the VG. With zero thin volumes (`lvs -a pve` shows no `vm-*` disks), reclaim via `sudo lvremove -y pve/data && sudo lvcreate --thin -L 16G --poolmetadatasize 512M -Zn -c 64k --thinpool data pve`. Thin pools cannot be shrunk in place.
- `make journald-persistent-configure` — Converge persistent journald config
- `make pre-reboot-check` — Pre-reboot safety sweep

## Prerequisites & dependencies

- `make prereqs-run` / `make prereqs-ok` — Install + verify system prerequisites (packages, nft, helpers); stamped
- `make reset-prereqs` — Invalidate the prereqs stamp (forces re-run)
- `make deps` / `make deps-ok` — Build/runtime dependencies (pinned, checksum-verified)
- `make install-pkg-sops` — Install SOPS from pinned release
- `make install-pkg-go` — Install the pinned Go toolchain
- `make tailscale-repo` — Ensure the Tailscale apt repo + keyring

## Security & auditing

- `make security-bootstrap` — Age identity, permissions, base hardening
- `make gitleaks` — Scan working tree for leaked secrets
- `make gitleaks-history` — Scan full git history for leaked secrets
- `make audit-historical-credentials` — Audit historical credential exposure (JSON report in `/tmp`)
- `make wireguard-exposed-keys-verify` — Verify WG keys vs exposed-fingerprint inventory
- `make wireguard-exposed-fingerprints-verify` — CI-safe structural check of the fingerprint inventory
- `make enforce-groups` — Enforce admin group membership
- `make enforce-homelab-perms` — Enforce repo directory permissions
- `make enforce-wireguard-input` — Enforce WG input dir/file permissions (0600 keys)
- `make enforce-known-hosts` — Ensure SSH trust anchors

## Linux fleet updates & maintenance

### Supported upgrades

- `make upgrade-plan` — Read-only ordered overview of supported system and service updates
- `make upgrade` — Require a clean worktree, then update the Linux fleet and supported service images sequentially; never reboots automatically
- `make repo-update` — Fast-forward a clean `main` worktree from `origin/main`
- `make update` — Disabled because it was ambiguous; use `upgrade` or `repo-update`
- The systemd fleet-update service remains OS-only; `make upgrade` also refreshes NetBird, Immich, Open WebUI, and LibreSpeed images.

### Stamp system

Convergence stamps live under `.state/stamps/` addressed by a SHA-256 sharded
path derived from a logical key (`<h[0:2]>/<h[2:5]>/<full-hash>.stamp`), each
holding a unified 6-field record (`version`, `sha256`, `owner`, `group`,
`perm`, `type`). Probes use a fast-path that skips work when every field
matches the artifact on disk.

- `make stamps-doctor` — Validate all stamp files (6-field unified format)
- `make stamps-migrate` — One-time legacy → sharded migration (idempotent; rewrites legacy-content stamps in place)
- `make stamps-reset` — ⚠️ Delete all stamps; every stamped target reconverges

- `make update-pve` — apt full-upgrade on the PVE host (+ reboot-required notice)
- `make update-ct224` / `update-ct225` / `update-ct226` / `update-ct227` — Upgrade the Jellyfin, Immich, Open WebUI, and NetBird exit-node CTs; CT 220 is absent on this PVE and excluded from fleet updates
- `make update-vm106` — Upgrade debian VM via SSH
- `make update-linux-guests` — All guests sequentially
- `make update-linux-fleet` — Guests → PVE host. Fleet-only entrypoint; `make upgrade` is the overall supported-upgrade entrypoint.
- `make housekeeping` — Docker image prune (all) + vscode-server prune

## APT cache proxy (apt-cacher-ng)

- `make apt-proxy-auto-enable` — Converge the full stack: apt-cacher-ng storage on `/tank`, unit files, toggle script, timer, `01proxy`
- `make apt-proxy-auto-status` — Read-only: timer state + effective `01proxy` config
- `make apt-proxy-auto-uninstall` — Remove the toggle/units (also removable manually; `homelab-all` re-heals it)
- `make apt-cacher-ng-setup` — Storage relocation + AppArmor + TasksMax handling
- `make apt-cacher-ng-enable-https` — Restart cacher with storage/permissions converged

Design notes: on the cacher host itself the toggle pins `http://127.0.0.1:3142`;
clients use `http://10.89.12.4:3142` (explicit IPv4 — apt-cacher-ng rejects IPv6).
Backend reachability is probed on the internal IP only; the public hostname is
never exposed. HTTPS apt sources bypass the cache (`DIRECT`) by design.
Validation: `apt-cacher.log` rows `|I|`/`|O|` pairs, or `acng-report.html`.

## System tuning & IPv6 identity

- `make install-homelab-sysctl` — Converge sysctl drop-ins
- `make sysctl-inspect` — Read-only audit of IPv6 IIDs and live kernel state
- `make install-homelab-sysctl` — Reconcile rendered sysctl config with repo source (diffing, validation, idempotent)
- `make rotate-ipv6-secrets` — ⚠️ Destructive: rotates RFC 7217 IIDs, reboots after 5 s countdown
- `make net-tunnel-preflight` — NIC offload settings for UDP tunnels
- `make verify-ipv6-invariants` — Assert ULA/GUA identities independent of RA (part of `homelab-all`)

## NAS firewall (nftables)

- `make nft-install` / `nft-apply` / `nft-confirm` — Three-phase firewall apply (confirm gates activation)
- `make nft-verify` — Read-only: ruleset on disk, hash matches applied state
- `make firewall-nas` — Trusted-tunnel → NAS service exposure invariant
- `make network-status` — Dump forwarding sysctls + nft tables
- `make converge-forwarding` — Heal kernel forwarding flags if drifted
- `make check-forwarding` — Read-only forwarding check

## Certificates — internal CA, ACME, router, NAS

Internal CA:
- `make certs-create` / `certs-ensure` / `certs-status` / `certs-expiry`
- `make gen-client-cert CN=...` — Issue client cert

ACME (Infomaniak DNS-01):
- `make acme-bootstrap` — Directories, acme.sh, token plumbing
- `make acme-issue` / `acme-renew` / `renew` — Issue/renew lineage certs
- `make acme-validate-*` — Paths, scripts, units, systemd, timer, home, token, lineages (read-only)
- `make acme-selftest` — End-to-end ACME dry-run
- `make acme-migrate-and-deploy` — Migrate lineage → deploy everywhere

Deployment:
- `make deploy-router` — ECC cert → RT-AX86U Pro (auto self-signed fallback on stock firmware)
- `make deploy-ac86u` — ECC cert → AC86U (firmware may not support uploads; expect warning)
- `make router-certs-prepare` / `router-certs-deploy` / `router-certs-validate` — Prepare/validate cycle
- `make validate-caddy` / `validate-proxmox` / `validate-headscale` / `validate-qnap` / `validate-diskstation` — Per-host cert validation
- `make deploy-nas-caddyfile` — Push + validate Caddy config on NAS

## Router (RT-AX86U Pro / Merlin)

The router is runtime-only; all config generation happens on the NAS/PVE host.

- `make router-ssh-check` — Non-interactive SSH access (port 2222)
- `make router-health` — Converge+inspect umbrella (not pure inspect): bootstraps router primitives, then probes WAN HTTPS blocked, wgs1, UDP 51819, per-peer fail-closed forwarding, **Caddy retired**, IPv6 per-peer model
- `make router-health-strict` — Hard security invariants
- `make router-bootstrap` — Minimal control plane (SSH, helpers, DDNS, firewall hooks) — never exposes services
- `make router-firewall` / `router-firewall-install` / `router-firewall-started` / `router-firewall-hardened` / `router-firewall-audit`
- `make router-all` — Converge router baseline (DDNS, dnsmasq, firewall)
- `make router-ddns` — Executes the no-op DDNS stub on the router (records are maintained by PVE; see `homelab-infomaniak-ddns.timer`); idempotent
- `make router-logs` — Tail router-side apply logs

> The router-side Caddy module is **retired** (commit 8c03a66). All reverse
> proxying is centralized on the NAS Caddy. Router health asserts Caddy absence.

## WireGuard

Architecture: NAS = control plane (TSVs, keys, generation), router = runtime node.
Authoritative input: `wireguard/input/*.tsv`. See `docs/wireguard/`.

Generation & deployment:
- `make wg-generate` — Regenerate all configs/QR from TSVs
- `make wg-list-peers` — List enrolled peers from clients.tsv
- `sudo scripts/wg-menu.sh` — Interactive amtm-style menu for the WireGuard peer lifecycle (read-only browsing in-script; mutating actions `exec make` and replace the process — never make-under-make)
- `make wg-install-router` — Push router config + ensure kernel module
- `make wg-install-nas` — Install NAS configs + firewall script

Peer lifecycle:
- `make wg-add-peer NAME=<peer> [OS=windows] [IFACE=wg7] [MODE=full|split] [LAN=1]` — Enroll peer (server-generated keypair + PSK in SOPS)
- `make wg-add-peer-pubkey NAME=<peer> PUBKEY=<base64 pub> [OS=windows] [IFACE=wg7] [MODE=full|split] [LAN=1]` — Enroll BYOK peer (client keeps its private key; server stores pubkey + PSK in SOPS, emits a `.byok.md` import guide instead of a client `.conf`). Refuses revoked or duplicate public keys.
- `make wg-revoke-peer NAME=<peer> [REASON=<text>]` — Revoke: fingerprints the peer's public key into `security/revoked-pubkeys.txt`, removes the TSV row, shreds key material, drops the PSK from SOPS. The revoked key can never be re-enrolled (checked at enrollment and at every `wg-generate`).
- `make wg-rotate-peer NAME=<peer> [PUBKEY=<base64 pub>] [REASON=<text>]` — Rotate in place: fingerprints the old public key into `security/revoked-pubkeys.txt`, provisions a fresh keypair + PSK, and preserves the `clients.tsv` row (same iface/mode/lan, same hash-derived tunnel IP). BYOK peers rotate by supplying the client's new `PUBKEY`. Next: `make wg-generate && deploy`, then import the new client config.
- `make wg-revoke-list` — Show revoked public keys
- `make wg-drift-verify` — Read-only: compare live `wg show all dump` against compiled intent (`output/peer-map.tsv` joined with `input/clients.tsv`/`input/wg-interfaces.tsv`). Reports missing/extra peers, wrong interface, AllowedIPs mismatch, and revoked keys still live; exits 1 with a remediation command, 2 if verification itself cannot run. Never mutates state.
- `make file-drift-verify` — Read-only: verify owner/group/mode of WireGuard generated artifacts (`output/{server,router,clients}/*`, `peer-map.tsv`, `wg-firewall.sh`) against the `install_content()` contract in `scripts/wg-generate-configs.sh`, with the manifest derived from `input/wg-interfaces.tsv`/`input/clients.tsv`. Reports each dimension independently (missing, owner/group/mode drift); exits 1 with a remediation command, 2 if verification itself cannot run. Never mutates state. The underlying `scripts/file-drift-verify.sh MANIFEST` also checks content (sha256) for repo-stored files when the manifest supplies a hash instead of `-`.

Bring-up & converge:
- `make wg-up` — Canonical full converge: generate → install → router up → NAS up
- `make wg-up-router` / `make wg-up-nas` — Individual bring-up
- `make wg-down` / `wg-down-nas` / `wg-down-router` — Ordered teardown (NAS first)
- `make wg-converge-runtime` — Drift detection only; mutates with `FORCE=1` after review

Verification:
- `make router-wg-health-strict` / `router-wg-audit` — Router WG health/audit
- `make router-ensure-wg-module` — Kernel module availability (no script mutation)

## Tailnet (Headscale + tailscaled)

- `make headscale-stack` — Headscale + users + ACLs
- `make tailscaled` — Full orchestration (headscale → LAN roles → enable → start → status)
- `make headscale-users` / `headscale-acls` — Sub-converges
- At `VERBOSE=1`, status includes `sudo systemctl status headscale` and `sudo journalctl -u headscale -n 200` pointers.

## Netbird (server on PVE)

- `make netbird-deploy` — Converge compose + config on PVE (server + dashboard, loopback-only)
- `make netbird-up` / `netbird-down` / `netbird-restart`
- `make netbird-logs` / `netbird-upgrade` / `netbird-reset`
- `make netbird-rotate-token` — ⚠️ Rotate setup key
- `make netbird-pve-install` / `netbird-pve-enroll` — Optional PVE peer install/enrollment (interactive SSO)
- `make netbird-pve-exitnode` — Enable IPv4/IPv6 forwarding on PVE only; advertising that peer as an exit node remains a manual dashboard action. The dedicated exit-node host is CT 227.
- `make netbird-exitnode-ct-create` — Create dedicated exit-node LXC CT 227 (`10.89.12.20`, 2 cores / 4 GiB, onboot)
- `make netbird-exitnode-install` — Install NetBird client in CT 227 + persistent IP forwarding
- `make netbird-exitnode-setup` — Run create → install → enroll in order (interactive SSO). The recipe prints the dashboard action that must still be done manually.
- `make netbird-exitnode-enroll` — Enroll CT 227 (interactive SSO); afterward create the exit-node route manually: Peers → netbird-exit → Network Routes → **Set Up Exit Node**, assign a distribution group containing the phone, and **disable Auto Apply** so peers can opt in themselves — no CLI toggle in 0.85.2. Then select the exit node in the phone app. Verify on the peer's Network Routes tab (`Exit Node` in the Network column). The Overview tab has no exit-node toggle.
- `make netbird-exitnode-status` — `netbird status` inside CT 227; exit-node advertisement is configured manually in the dashboard.
- Exit node lives in CT 227, not on PVE: an exit-node peer installs a fwmark rule that hijacks the host's own outbound traffic. Peers opt in per-peer in the dashboard. Bulk transfers (Samba) should go peer-to-peer via the NetBird IP, not through the exit node.
- `make netbird-backup` — Backup config
- `make netbird-nuke` — ⚠️ Destructive removal
- Backups land in `/tank/backups/netbird/netbird-<stamp>.tar.gz.age` (root-only). Nightly 03:15 via `homelab-kopia-snapshot.timer`; off-site push to Jottacloud by Kopia (`make kopia-status`). Restore runbook: [netbird-restore-drill.md](netbird-restore-drill.md)

## Samba (pve)

- `make deploy-samba` — Validate + install `/etc/samba/smb.conf` from `config/smb.conf`, reload smbd
- `make deploy-mdns` — Install avahi-daemon + advertise the host via mDNS `_smb._tcp` (lowercase hostname in Windows Network view; NetBIOS uppercases names on the wire)
- `make samba-status` — List configured shares + usershares
- Shares: `[homes]` (julie, leona), `[share]` (read-write `/tank/share`, `valid users = julie leona`, group `sambashare`), `[backup-netbird]` (read-only `/tank/backups/netbird`, for Kopia off-site)
- Access: `\\pve\share` or `\\10.89.12.4\share` — LAN/WG/NetBird only (nft guard on 445: accept on `lo`/`eth0`/`vmbr0`/`wg+`/`wt+`, reject from all other interfaces; smbd binds `0.0.0.0:445` because Samba skips non-broadcast `wt0`/`wg*` interfaces)
- Remote family access: enroll the PVE NetBird client (`make netbird-pve-enroll`), then map `\\<netbird-ip>\share` from a NetBird peer. Prefer direct peer-to-peer over exit-node hairpin for bulk transfers; SMB3 encryption + signing stay mandatory. WireGuard (`wg+`) is the alternative tunnel.

## Kopia (off-site backups)

- `make kopia-install` — Install kopia + rclone (pinned static binaries, not apt)
- `make kopia-secret-check` — Verify SOPS keys `kopia_repo_password`, `jottacloud_login_token`
- `make kopia-repo-init` — One-time connect to existing repo `jottacloud:KOPIA01` + default policy
- `make kopia-snapshot` — Fresh netbird-backup, then Kopia upload of `/tank/backups`
- `make kopia-install-units` — Install + enable nightly 03:15 timer
- `make kopia-status` — Timer + last snapshots

## DNS — Unbound, dnsdist, dns-warm

Unbound (recursive resolver on PVE/NAS):
- `make enable-unbound` / `deploy-unbound` / `deploy-unbound-config` / `deploy-unbound-local-internal`
- `make unbound-health` / `verify-internal-dns`
- `make dns-health` — Read-only DNS validation suite (runs the installed `dns-suite.sh` only)
- `make dns-suite` — Converge+verify umbrella: `deploy-unbound` → `dnsdist-converge` → `dns-health`
- `make install-dns-health`

dnsdist (DoH frontend): `make dnsdist` / `dnsdist-install` / `dnsdist-enable` / `dnsdist-validate` / `deploy-dnsdist-certs` (`dnsdist-converge` installs kdig, enables, then asserts + checks)

dns-warm (prefetch subsystem):
- `dns-warm-install` / `dns-warm-enable` / `dns-warm-disable` / `dns-warm-start` / `dns-warm-stop` / `dns-warm-status` / `dns-warm-health` / `dns-warm-uninstall` / `dns-warm-now`

## Web services — Caddy, websites

- `make nas-caddy` — Converge NAS Caddy (build via xcaddy, install, config, service)
- `make websites` — All site deployments
- `make bardi-web` / `bardi-web-lint` / `bardi-web-assets` / `bardi-web-sitemap`
- `make melina-web` / `melina-web-lint` / `melina-web-assets` / `melina-web-show`
- `make dohspeedtest-web` / `dohspeedtest-web-lint` — DoHSpeedTest static site (`https://dnsspeedtest.bardi.ch`, vendored from BrainicHQ/DoHSpeedTest; browser-side DoH speed tests, CDN deps)
- `make librespeed-deploy` / `librespeed-up` / `librespeed-down` / `librespeed-restart` / `librespeed-logs` / `librespeed-upgrade` / `librespeed-status` — LibreSpeed speed test (`https://fast.bardi.ch`)
- Pangolin: `mk/72_pangolin.mk` / `mk/73_pangolin_selfhost.mk` are kept but not included in `mk/graph.mk` (services inactive, binary absent) — do not use until re-wired

## Media & apps — Immich, Jellyfin, iSCSI

Immich (CT225):
- `immich-deploy` / `immich-verify` / `immich-status` / `immich-upgrade`
- `immich-logs` / `immich-follow` / `immich-gpu-verify` / `immich-rotate-db-password` (⚠️ rotates DB secret)

Jellyfin (CT224):
- `jellyfin-bootstrap` / `jellyfin-ct-create` / `jellyfin-ct-configure`
- `jellyfin-deploy` / `jellyfin-verify` / `jellyfin-status` — deploy includes the QSV chain ending in `jellyfin-transcode-verify` (real h264/hevc_qsv encode smoke test via jellyfin-ffmpeg)
- `jellyfin-compose-up` / `jellyfin-compose-render`
- `jellyfin-gpu-configure` / `jellyfin-gpu-verify` — Intel QSV scaffold
- `jellyfin-media-acl-configure` / `jellyfin-media-acl-verify` / `jellyfin-media-acl-converge`

Open WebUI (CT226, `https://llm.bardi.ch` — chat UI for the LM Studio instance on the Windows host):
- `open-webui-ct-create` / `open-webui-docker-install` / `deploy-open-webui-config`
- `open-webui-deploy` / `open-webui-verify` / `open-webui-status` / `open-webui-upgrade`
- `open-webui-logs` / `open-webui-follow`
- Access via Caddy `:443` gated by authentik forward-auth. Provision with `make authentik-open-webui` (needs `authentik_api_token` secret + `llm` group), then `make deploy-nas-caddyfile deploy-unbound open-webui-deploy`. Requires `open_webui_secret_key` in SOPS (`make secrets-edit`).

iSCSI:
- `iscsi-game-drive` — Converge target (ZVOL, backstore, portal, ACL)
- `iscsi-check` / `iscsi-status` / `iscsi-remove` (⚠️ destructive)

## Docker pull-through cache (registry.bardi.ch)

`registry:2` pull-through proxy on loopback `127.0.0.1:5000`, fronted by
Caddy as `https://registry.bardi.ch` (GET/HEAD only, rate-limited 60/min
per source IP). The Docker daemon mirror (`mk/20_docker.mk`) points at
it, so local `docker pull` is a cache hit after the first fetch. Blobs
are stored by the registry's own digest-sharded layout
(`repositories/<name>/_layers/sha256/<aa>/<bb..>/`) on
`/tank/cache/registry` — the homelab stamp sharding is for convergence
stamps only and is not reused for blobs.

- `make registry-deploy` / `registry-up` — Converge: ensure 1 TB ZFS dataset, deploy, and verify health through Caddy
- `make registry-status` — Read-only: compose status + local and Caddy `/v2/` probes
- `make registry-cache-list` — Read-only: list locally cached image tag manifests (some layers may still be fetched on pull)
- `make registry-logs` / `registry-restart` / `registry-down`
- `make registry-gc` — Stop, garbage-collect unreferenced blobs, restart
- `make registry-prune` — ⚠️ Destructive: clear the whole cache (next pull re-fetches from Docker Hub)

## Monitoring & code-server

- `make monitoring` — Prometheus stack ready (UI at `http://10.89.12.4:9090`, metrics `:9091`)
- `make install-systemd` / `enable-systemd` / `verify-systemd` / `uninstall-systemd`
- `make install-router-prefix-watchdog` / `install-nas-prefix-watchdog` — Prefix-change watchdogs (systemd)
- `make code-server-update` / `code-server-install` / `code-server-enable` / `code-server-ensure-running`
- code-server is loopback-only (`127.0.0.1:18080`, `auth: none`); access via `https://code.bardi.ch` (Caddy `:443`, wildcard ECC cert) gated by authentik forward-auth and membership in the `code-server` group. Provision with `make authentik-code-server` (needs `authentik_api_token` secret + `code-server` group), then `make deploy-nas-caddyfile deploy-unbound code-server-ensure-running`. Do not re-expose `:18080`.

## Status & observability

- `make status` — All: kernel, firewall, wireguard, headscale, monitoring
- `make status-kernel` / `status-firewall` / `status-wireguard` / `status-headscale` / `status-monitoring`
- `make deps-updates` — Read-only latest-version hints for all pinned dependencies (go, age, sops, kopia, checkmake, pandoc, yq, gitleaks, caddy, headscale, acme.sh, rclone, openssh, authentik, immich, crowdsec, jellyfin) vs pinned; unpinned/apt-managed deps are listed in `mk/96_deps_updates.mk` but not checked
- `make deps-update DEP=<dep>` — Update one pinned dependency (dry-run by default; apply with `DEPS_UPDATE_APPLY=1 DEPS_UPDATE_CONFIRM=<dep>`); see `docs/deps-updates.md`
- `make test` — run_as_root harness self-test

## Local developer tools & lint

- `make lint` — checkmake on all mk files (part of `homelab-all`)
- `make lint-fast` / `lint-all` / `lint-scripts` / `lint-scripts-partial`
- `make lint-semantic` / `lint-semantic-strict` — Commit message policy
- `make tools` — Install local dev tooling (node24, awk)
- `make spellcheck` / `spellcheck-comments`
- `make debug-vars` / `debug-targets` — Introspection
- `make ssh-config` — Render platform-specific `~/.ssh/config`

## Maintenance & cleanup

- `make clean` — Clean build artifacts
- `make update-linux-fleet` — See [fleet updates](#linux-fleet-updates--maintenance)

## Notes

- **`VERBOSE` is binary**: `0` (default) prints verdicts only; `1` adds
  progress/detail. Values above `1` are clamped to `1`; empty or
  non-numeric values fail fast at parse time (`make VERBOSE=abc …` exits 2).
  Gates use only `-ge 1` / `-lt 1`; enforced by `make check-verbose`
  (part of `lint-ci`).
- **Progress echoes use `$(VLOG)`**: decided once at parse time — `echo`
  when `VERBOSE=1`, the POSIX no-op `:` when `VERBOSE=0`. Recipes write
  `$(VLOG) "msg"` instead of runtime `[ "$(VERBOSE)" -ge 1 ]` tests.
  Final verdict echoes (`✅`/`❌`/`⚠️`) stay plain `echo` and always
  print; intermediate/step-level `✅` results are progress and may use
  `$(VLOG)`.
- **Shell scripts use `vlog()`**: the shell-side equivalent of `$(VLOG)`.
  Defined in `scripts/common.sh` (gated `log`) and locally in standalone
  scripts (gated `printf`/`echo`); progress output calls `vlog "msg"`
  instead of a raw `[ "${VERBOSE:-0}" -ge 1 ]` gate. Final verdicts stay
  on unconditional `log()`/`echo` and always print; intermediate/step-level
  `✅` results are progress and use `vlog()`. Enforced by
  `make check-verbose`.
- **Router targets** split deploy vs execute; aggregates compose explicitly.
- **State is intent-driven** from TSV input; validation never mutates deployed state.
- **Scripts are never executed from the repository** — installed first, run from `/usr/local`.
- **Destructive targets** are explicit and never run implicitly.
- **Runtime reconciliation is gated**: use `FORCE=1` only after reviewing drift output.
- `make router-verify` must pass after firmware updates or reboots.
- Verify APT cache: `tail /var/log/apt-cacher-ng/apt-cacher.log` (`|I|` in / `|O|` out; a small
  out-size after a big in-size = cache HIT) or open `http://127.0.0.1:3142/acng-report.html`.
