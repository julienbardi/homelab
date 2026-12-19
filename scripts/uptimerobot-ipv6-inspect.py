#!/usr/bin/env python3
"""Read-only UptimeRobot API v3 diagnostic."""

import json
import os
import re
import sys
import urllib.error
import urllib.request


API_URL = "https://api.uptimerobot.com/v3"

MONITORS = {
    805093605: 22,
    805093629: 2222,
    805093638: 8006,
}

FIELDS = (
    "id",
    "friendlyName",
    "type",
    "status",
    "url",
    "port",
    "interval",
    "portAlertCondition",
)

CONFIG_FIELDS = ("ipVersion",)

ERROR_CODE = re.compile(r"[0-9]{3}-[0-9]{3}")


def fail(message):
    print(f"INCONCLUSIVE: {message}", file=sys.stderr, flush=True)
    sys.exit(1)


def inspect_error(exc, monitor_id):
    print(
        f"Monitor {monitor_id}: HTTP {exc.code}",
        flush=True,
    )

    try:
        response = json.load(exc)
    except (ValueError, UnicodeError):
        fail("HTTP error response is not valid JSON")

    if not isinstance(response, dict):
        fail("Unexpected API error structure")

    code = response.get("code")

    if isinstance(code, str) and ERROR_CODE.fullmatch(code):
        print(f"API error code: {code}", flush=True)
    else:
        print("API error code: unavailable", flush=True)

    fail(f"monitor {monitor_id}: request rejected")


def fetch_monitor(token, monitor_id):
    endpoint = f"/monitors/{monitor_id}"

    print(f"Request: GET {endpoint}", flush=True)

    request = urllib.request.Request(
        API_URL + endpoint,
        headers={
            "Authorization": f"Bearer {token}",
            "Accept": "application/json",
        },
        method="GET",
    )

    try:
        with urllib.request.urlopen(request, timeout=15) as response:
            print(
                f"HTTP status: {response.status}",
                flush=True,
            )

            return json.load(response)

    except urllib.error.HTTPError as exc:
        inspect_error(exc, monitor_id)

    except urllib.error.URLError:
        fail(f"monitor {monitor_id}: network error")

    except (ValueError, UnicodeError):
        fail(f"monitor {monitor_id}: invalid JSON response")


def inspect_monitor(monitor_id, expected_port, record):
    if not isinstance(record, dict):
        fail(f"monitor {monitor_id}: unexpected response structure")

    print(f"Monitor ID requested: {monitor_id}", flush=True)
    print(f"Expected TCP port: {expected_port}", flush=True)

    output = {
        field: record[field]
        for field in FIELDS
        if field in record
        and isinstance(record[field], (str, int, float, bool, type(None)))
    }

    config = record.get("config")

    if isinstance(config, dict):
        output["config"] = {
            field: config[field]
            for field in CONFIG_FIELDS
            if field in config
            and isinstance(config[field], (str, int, float, bool, type(None)))
        }

    print(
        "Documented monitor fields:",
        json.dumps(output, sort_keys=True),
        flush=True,
    )

    print(
        "Returned field names:",
        sorted(record.keys()),
        flush=True,
    )

    if record.get("id") != monitor_id:
        fail(f"monitor {monitor_id}: returned ID mismatch")

    print(
        f"Monitor {monitor_id}: ID verified",
        flush=True,
    )


def main():
    token = os.environ.get("UPTIMEROBOT_TOKEN", "")

    if not token:
        fail("missing API credential")

    print("UptimeRobot API v3 diagnostic", flush=True)
    print("Authentication: Bearer token configured", flush=True)
    print("Credential contents: not displayed", flush=True)
    print(f"Requested monitors: {len(MONITORS)}", flush=True)

    for monitor_id, expected_port in MONITORS.items():
        print(f"\nInspecting monitor {monitor_id}", flush=True)

        record = fetch_monitor(token, monitor_id)

        inspect_monitor(
            monitor_id,
            expected_port,
            record,
        )

    print(
        "\nDIAGNOSTIC COMPLETE: "
        "monitor responses retrieved; "
        "no security PASS asserted.",
        flush=True,
    )


if __name__ == "__main__":
    main()
