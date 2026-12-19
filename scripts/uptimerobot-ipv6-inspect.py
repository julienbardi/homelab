#!/usr/bin/env python3
"""Read-only UptimeRobot v2 IPv6 monitor inspection."""

import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

EXPECTED = {
    805093605: 22,
    805093629: 2222,
    805093638: 8006,
}

API_URL = "https://api.uptimerobot.com/v2/getMonitors"

# Diagnostic allowlist. Never print complete API records.
SAFE_FIELDS = (
    "id",
    "friendly_name",
    "type",
    "status",
    "url",
    "port",
    "interval",
    "sub_type",
    "keyword_type",
    "http_username",
    "create_datetime",
)

# Exclude http_username from actual output to minimize disclosure.
SAFE_FIELDS = tuple(
    field for field in SAFE_FIELDS if field != "http_username"
)


def fail(message):
    print(f"INCONCLUSIVE: {message}", file=sys.stderr)
    sys.exit(1)


def main():
    token = os.environ.get("UPTIMEROBOT_TOKEN", "")

    if not token:
        fail("missing read-only API secret")

    payload = urllib.parse.urlencode({
        "api_key": token,
        "format": "json",
        "monitors": "-".join(str(i) for i in EXPECTED),
    }).encode("ascii")

    request = urllib.request.Request(
        API_URL,
        data=payload,
        method="POST",
        headers={
            "Content-Type": "application/x-www-form-urlencoded",
            "Accept": "application/json",
        },
    )

    try:
        with urllib.request.urlopen(request, timeout=15) as response:
            if response.status != 200:
                fail(f"HTTP {response.status}")

            data = json.load(response)

    except urllib.error.HTTPError as exc:
        fail(f"HTTP {exc.code}")
    except (urllib.error.URLError, ValueError):
        fail("network or JSON parsing error")

    if not isinstance(data, dict):
        fail("unexpected response structure")

    print(
        "API response top-level fields:",
        sorted(str(key) for key in data.keys()),
        flush=True,
    )

    print(
        "API stat type:",
        type(data.get("stat")).__name__,
        flush=True,
    )

    if data.get("stat") != "ok":
        error = data.get("error")

        if isinstance(error, dict):
            code = error.get("code")
            if isinstance(code, (int, str)):
                code = str(code)
                if code.isdigit() and len(code) <= 6:
                    fail(f"API returned non-success status; error code {code}")

        fail("API returned non-success status; no safe error code")

    monitors = data.get("monitors")

    if not isinstance(monitors, list):
        fail("missing monitor list")

    found = {}

    for monitor in monitors:
        if not isinstance(monitor, dict):
            fail("unexpected monitor record")

        monitor_id = monitor.get("id")

        if monitor_id not in EXPECTED:
            fail("unexpected monitor ID")

        if monitor_id in found:
            fail(f"duplicate monitor {monitor_id}")

        found[monitor_id] = monitor

    if set(found) != set(EXPECTED):
        missing = sorted(set(EXPECTED) - set(found))
        fail(f"missing expected monitors: {missing}")

    for monitor_id, expected_port in EXPECTED.items():
        monitor = found[monitor_id]

        output = {
            key: monitor[key]
            for key in SAFE_FIELDS
            if key in monitor
        }

        print(
            f"Monitor {monitor_id}, expected TCP {expected_port}:",
            flush=True,
        )
        print(json.dumps(output, sort_keys=True), flush=True)

    print(
        "DIAGNOSTIC COMPLETE: "
        "three monitor records inspected; "
        "no security PASS asserted."
    )


if __name__ == "__main__":
    main()