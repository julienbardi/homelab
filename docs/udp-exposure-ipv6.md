# External IPv6 UDP monitoring

## Problem

GitHub-hosted runners have no IPv6 egress (confirmed: `errno=101`
when probing `2606:4700:4700::1111:443` in `ipv6-diagnostic` runs).
The IPv4 probe in `.github/workflows/udp-exposure.yml` therefore
cannot cover IPv6, and UptimeRobot's Port monitor type is TCP-only,
so its 3478 monitors do not prove UDP STUN reachability.

The probe itself (`scripts/udp-exposure-check.py`) is
family-agnostic: `--families ipv6` sends the same validated STUN
Binding request and DNS query over IPv6. Only the vantage point is
missing. Two independent options are provided; either one closes the
gap.

## Option A: self-hosted GitHub runner (preferred)

Register a runner on any host with a public IPv6 address:

```bash
# On the IPv6-capable host, in a checkout of this repo:
./config.sh --url https://github.com/julienbardi/homelab \
            --token <REGISTRATION_TOKEN> --labels ipv6-probe
```

`.github/workflows/udp-exposure-ipv6.yml` runs only on runners with
the `ipv6-probe` label, on the same schedule as the IPv4 workflow.
Until a runner is registered the workflow is dormant — it never runs
on `ubuntu-latest` and never reports a false INCONCLUSIVE.

## Option B: external host with UptimeRobot heartbeat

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

## What is checked

| Port | Protocol | Expected | PASS means |
|------|----------|----------|------------|
| 3478 | STUN | OPEN | Valid Binding success response echoing the transaction ID |
| 53 | DNS | Inaccessible | ICMP port-unreachable, or silence (filtered) |

A valid DNS response on UDP 53 is a FAIL. Silence on UDP 53 is a
PASS (filtered), explicitly not proof of closure. Exit-code
precedence is FAIL > INCONCLUSIVE > PASS.

## Option C: GitHub Actions + Cloudflare WARP (experiment)

No VPS, no permanent runner: install WARP on an ephemeral
`ubuntu-latest` runner, connect, and run the same probe over IPv6.
This is currently an **experiment only**
(`.github/workflows/warp-ipv6-experiment.yml`, manual dispatch,
default protocol WireGuard). It must prove both `warp=on` with an
IPv6 egress address and a passing `--families ipv6` probe before any
production IPv6 monitoring is adopted on this basis. The
self-hosted workflow above has no `pull_request` trigger, so its
pending job cannot block PRs.

## Verification

```bash
python3 -m unittest tests.test_udp_exposure_check
python3 scripts/udp-exposure-check.py --families ipv6 --timeout 5
```
