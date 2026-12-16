# NAS firewall hardening — staged default-deny plan

> Status: **Tier 1 deployed (telemetry only). Tiers 2–3 are proposals pending
> telemetry data. Owner: Julien. Related review item: NAS nftables `policy accept`.
>
> 🔒 Policy decision (2026-12-16, Julien): telemetry-only. Nothing is denied
> automatically — not now, not after any collection window. Tier 2 default-deny
> does NOT proceed without Julien's explicit approval; until then this plan is
> parked and the input/forward/output policies stay `accept`.**

## Scope: which machine this covers

The ruleset `scripts/homelab.nft` runs on the **pve host** (Proxmox,
`10.89.12.4` / `fd89:7a3b:42c0::4`) — the machine that also hosts Caddy,
unbound/dnsdist, docker, NetBird, Headscale, the iSCSI portal, and the NAS-side
WireGuard interfaces. It is deployed via the `homelab-nft` systemd service and
`homelab-nft-apply.sh`.

It does **not** cover the Synology DiskStation (`10.89.12.2`), the QNAP
(`10.89.12.3`), or the ASUS router (that one has its own fail-closed WireGuard
firewall in `router/jffs/scripts/wg-firewall.sh`). "NAS" in this repo's naming
refers to the pve host itself.

## Background

`scripts/homelab.nft` installs the `inet homelab_filter` table at priority 100,
*i.e. after* NetBird's and Docker's tables. Base chains currently use
`policy accept`, so any packet that matches no explicit rule is accepted. The
WireGuard bit-model in `forward` is explicit and fail-closed (that lives in the
router ruleset); the residual exposure is the NAS **host** input chain, where
sources not enumerated below (Docker bridges, NetBird, future interfaces) can
reach every listening port.

## Tier 1 — Telemetry (deployed)

A regular chain `nas_telemetry` is jumped to at the **end** of `input`
(after every explicit accept, before policy-accept):

- Counts packets that matched **no** explicit rule.
- Rate-limited kernel log (`nas-unmatched-input:`, ≤10 msg/s) for klog/journal
  ingestion without flooding.

Nothing is blocked. Runtime telemetry:

```bash
sudo nft list chain inet homelab_filter nas_telemetry   # counter
journalctl -k --grep nas-unmatched-input                 # samples
```

Collect ≥2 weeks across typical usage (Docker builds, NetBird mesh, VM backups,
DSM/QNAP admin, WG roaming clients).

**Lesson learned (day one, 2026-12-16):** the telemetry initially sat at the end
of the *output* chain and caught the mismatch only after PR #81. Real ingress
arrives on **vmbr0** (PVE bridge), not `eth0` — input rules scoped only to
`eth0` never matched live traffic. Any Tier-2 work must first verify that rule
interface selectors match actual ingress interfaces (`sudo nft list chain inet
homelab_filter input` vs `ip -br link`), otherwise the allowlist is fiction.

## Tier 2 — Input default-deny (proposed, PARKED — requires Julien's explicit approval)

> ⛔ **Do not implement without Julien's explicit sign-off.** The 2-week data
> window is a *prerequisite*, never a trigger. Approval can only be given in a
> dedicated discussion of the final allowlist — absence of a request to proceed
> is not approval.

**Acceptance procedure — all steps required before enforcement:**

1. **Collection window:** ≥2 weeks of Tier-1 data spanning representative
   activity (Docker builds, NetBird mesh, VM backups, DSM/QNAP admin, WG
   roaming clients).
2. **Inventory reconciliation:** every logged unmatched flow classified as
   *expected* (add explicit allow), *noise* (e.g. broadcast/multicast — decide
   drop), or *unknown* (investigate before proceeding; unresolved items block).
3. **Gap check — rare legitimate flows:** the log window cannot prove
   completeness. Explicitly enumerate low-frequency paths from the service
   inventory, not from logs: DR/restore access, admin ports used quarterly,
   Proxmox backup/restore traffic, hypervisor↔guest plumbing. Each either
   covered by an existing allow or added deliberately.
4. **Dry-run:** proposed drop policy validated with `nft -c`, then staged with
   the existing rollback window armed (`homelab-nft-rollback.timer`); rollback
   triggers reviewed in `journalctl -k --grep nas-unmatched-input`.
5. **Sign-off:** Julien reviews the final allowlist + this checklist; approval
   recorded in the Tier-2 PR before merge.

**Risk asymmetry (acknowledged):** a missing allow causes a silent outage of a
legitimate service (worst case); an extra allow is marginal exposure. Tier 2
therefore biases toward explicit allows backed by either log evidence or a
documented service-inventory reason — never guessed.

Allowlist skeleton (must be reconciled with Tier-1 logs and step 3):

- `iifname lo`, `ct state established,related`, ICMP(v6) incl. PMTUD
- `vmbr0` (actual ingress) **and** `eth0` from `10.89.12.0/24`, `fe80::/10`,
  `fd89:7a3b:42c0::/48`
- `wg+` per-subnet accepts (already enumerated), `tailscale0` from
  `100.64.0.0/10` / `fd7a:115c:a1e0::/48`
- Service ports already enumerated: tcp 22/443/2222/9443/9999/445/3142,
  udp 53/1900/3702/15335, WG handshake range 51420-51435, tailscale 41641,
  WS-Discovery 3702
- **Everything Tier-1 logs reveal** (Docker↔host plane, NetBird stub, DHCP renew,
  mDNS/SSDP, bacula/proxmox backup traffic, etc.)

`forward` and `output` policies **stay `accept`**:
- forward is dominated by Docker bridge and NetBird flows that other tables
  already govern; a drop policy here breaks bridges without adding security
  (router enforces the fail-closed WG model, host is not an internet transit).
- output allowlisting risks DNS/DNSSEC/bootstrap breakage for marginal gain.

## Tier 3 — Forward default-deny per-bridge (deferred)

Only after a per-Docker-network and per-bridge traffic inventory
(`docker network ls`, bridge mapping, published-port audit). Explicitly out of
scope until Tier 2 has been stable ≥1 month.

## Safety rails (existing)

- `nft -c` validation + `validate-nft.sh` before every apply
- Atomic reload (homelab tables deleted then re-applied; NetBird/Docker untouched)
- `homelab-nft-rollback.timer` auto-revert + `make nft-confirm` confirmation gate
