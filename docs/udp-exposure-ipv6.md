# External UDP exposure monitoring

## Problem

GitHub-hosted runners have no IPv6 egress (confirmed: `errno=101`
when probing `2606:4700:4700::1111:443` in `ipv6-diagnostic` runs).
The IPv4 probe in `.github/workflows/udp-exposure.yml` therefore
cannot cover IPv6, and UptimeRobot's Port monitor type is TCP-only,
so its 3478 monitors do not prove UDP STUN reachability.

The probe itself (`scripts/udp-exposure-check.py`) is
family-agnostic: `--families ipv6` sends the same validated STUN
Binding request and DNS query over IPv6. Only the vantage point
differs.

## Production monitoring

Two independent GitHub Actions workflows, each reporting its own
status. Neither has a `pull_request` trigger for the IPv6 path, so a
WARP failure cannot block PRs; both support `workflow_dispatch` for
manual testing.

| Workflow | Vantage point | Schedule (UTC) | Probe |
|----------|---------------|----------------|-------|
| `.github/workflows/udp-exposure.yml` | `ubuntu-latest` (native IPv4) | `41 * * * *` (hourly) | `--families ipv4` |
| `.github/workflows/udp-exposure-ipv6-warp.yml` | `ubuntu-latest` + Cloudflare WARP | `11 * * * *` (hourly) | `--families ipv6` |

The IPv6 workflow installs WARP from `pkg.cloudflareclient.com`,
registers and connects non-interactively (`--accept-tos`, WireGuard
protocol), polls `warp-cli status` for the exact
`Status update: Connected` line (up to 24 × 5 s), then verifies
egress via `https://www.cloudflare.com/cdn-cgi/trace` (`warp=on`
and an IPv6 `ip=` address) before probing. A failed connection or
missing IPv6 egress fails the workflow explicitly — it is never
reported as PASS. WARP is disconnected in an `always()` step.

Proven by run `50714330481` (WireGuard): `warp=on` with IPv6 egress
`2a09:bac5:7493:2d2::48:ac`, validated STUN Binding response on
UDP 3478, no DNS response on UDP 53 within 5 s.

## What is checked

| Port | Protocol | Expected | PASS means |
|------|----------|----------|------------|
| 3478 | STUN | OPEN | Valid Binding success response echoing the transaction ID |
| 53 | DNS | Inaccessible | ICMP port-unreachable, or silence (filtered) |

A valid DNS response on UDP 53 is a FAIL. Silence on UDP 53 is a
PASS (filtered), explicitly not proof of closure. Exit-code
precedence is FAIL > INCONCLUSIVE > PASS. A missing IPv6 route or
failed WARP connection is a workflow failure, never a PASS.

## Limitations

- GitHub Actions cron is best-effort: scheduled runs may be delayed
  or skipped under load. A missing run is not evidence of exposure.
- WARP egress depends on Cloudflare's service; a WARP outage fails
  the IPv6 workflow without implying anything about `bardi.ch`.
- UDP 53 silence proves only that no service answered within the
  timeout, not that the port is closed.

## Alternative: external host with UptimeRobot heartbeat

On any IPv6-capable host (e.g. a small VPS), create a UptimeRobot
**Heartbeat** monitor, then run the wrapper on a schedule (cron):

```cron
*/15 * * * * UPTIMEROBOT_HEARTBEAT_URL="https://api.uptimerobot.com/v3/heartbeat/<ID>" \
  python3 /path/to/homelab/scripts/udp-exposure-heartbeat.py --families ipv6
```

The wrapper runs the probe and pings the heartbeat only on exit 0.
A failed probe sends no ping, so the heartbeat monitor goes DOWN and
alerts. The heartbeat URL is a secret: keep it in the host's
environment, never in Git.

## Verification

```bash
python3 -m unittest tests.test_udp_exposure_check
python3 scripts/udp-exposure-check.py --families ipv4 --timeout 5
python3 scripts/udp-exposure-check.py --families ipv6 --timeout 5
```
