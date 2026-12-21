#!/usr/bin/env python3
"""Run the UDP exposure probe and ping a UptimeRobot heartbeat on success.

Intended for an external, IPv6-capable host (e.g. a small VPS) that is
not a GitHub runner. The probe itself is read-only; the only side
effect is the heartbeat ping, which is sent only when the probe exits
0. A failed probe sends no ping, so the UptimeRobot heartbeat monitor
goes DOWN and alerts -- the same semantics as a GitHub Actions failure,
without depending on a self-hosted runner.

Usage:
    UPTIMEROBOT_HEARTBEAT_URL="https://api.uptimerobot.com/v3/heartbeat/12345678" \
        python3 scripts/udp-exposure-heartbeat.py --families ipv6

Exit codes mirror scripts/udp-exposure-check.py: 0 = pass (heartbeat
sent), 1 = expectation violated, 2 = inconclusive or heartbeat error.
"""
import argparse
import os
import subprocess
import sys
import urllib.error
import urllib.request

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
PROBE = os.path.join(SCRIPT_DIR, "udp-exposure-check.py")


def ping_heartbeat(url):
    """Ping a UptimeRobot heartbeat URL; return (ok, detail)."""
    request = urllib.request.Request(url, method="GET")
    try:
        with urllib.request.urlopen(request, timeout=15) as response:
            if response.status == 200:
                return True, "heartbeat ping accepted"
            return False, f"unexpected HTTP status {response.status}"
    except urllib.error.HTTPError as exc:
        exc.close()
        return False, f"HTTP {exc.code}"
    except urllib.error.URLError:
        return False, "network error"
    except (ValueError, UnicodeError, OSError):
        return False, "I/O error"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--families", default="ipv6",
                        help="comma-separated subset of ipv4,ipv6")
    parser.add_argument("--timeout", type=float, default=5.0)
    parser.add_argument("--host", default=os.environ.get("TARGET_HOST", "bardi.ch"))
    args = parser.parse_args()

    heartbeat_url = os.environ.get("UPTIMEROBOT_HEARTBEAT_URL", "")
    if not heartbeat_url:
        print("INCONCLUSIVE: UPTIMEROBOT_HEARTBEAT_URL is not configured",
              file=sys.stderr)
        return 2

    result = subprocess.run(
        [sys.executable, PROBE,
         "--host", args.host,
         "--families", args.families,
         "--timeout", str(args.timeout)],
        check=False,
    )

    if result.returncode != 0:
        print(f"Probe failed (exit {result.returncode}); "
              "no heartbeat sent.", file=sys.stderr)
        return result.returncode

    ok, detail = ping_heartbeat(heartbeat_url)
    if not ok:
        print(f"INCONCLUSIVE: probe passed but heartbeat failed: {detail}",
              file=sys.stderr)
        return 2

    print(f"PASS: probe passed; {detail}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
