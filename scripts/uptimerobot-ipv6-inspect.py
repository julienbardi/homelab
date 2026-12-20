#!/usr/bin/env python3
"""Read-only strict UptimeRobot API v3 monitor validation."""

import json
import os
import re
import sys
import urllib.error
import urllib.request


API_URL = "https://api.uptimerobot.com/v3"
TARGET = "bardi.ch"

# Monitor ID: (TCP port, IP version, expected port state)
TCP_MONITORS = {
    805093605: (22, "ipv6Only", "CLOSED"),
    805093629: (2222, "ipv6Only", "CLOSED"),
    805093638: (8006, "ipv6Only", "CLOSED"),
    805094529: (80, "ipv4Only", "OPEN"),
    805094356: (80, "ipv6Only", "OPEN"),
    805097170: (21, "ipv4Only", "OPEN"),
    805097172: (21, "ipv6Only", "OPEN"),
    805094500: (53, "ipv6Only", "CLOSED"),
    805097150: (53, "ipv4Only", "CLOSED"),
    805094532: (443, "ipv4Only", "OPEN"),
    805097073: (443, "ipv6Only", "OPEN"),
}

# Monitor ID: (UDP port, IP version, expected port state)
UDP_MONITORS = {
    805097210: (3478, "ipv4Only", "OPEN"),
    805097215: (3478, "ipv6Only", "OPEN"),
}

# HTTPS availability monitor.
# IP version is intentionally not asserted.
HTTP_MONITORS = {
    805094353: "https://bardi.ch",
}

ERROR_CODE = re.compile(r"[0-9]{3}-[0-9]{3}")


def fetch_monitor(token, monitor_id):
    """Retrieve one monitor without exposing credentials."""

    endpoint = f"/monitors/{monitor_id}"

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
            if response.status != 200:
                return None, f"unexpected HTTP status {response.status}"

            return json.load(response), None

    except urllib.error.HTTPError as exc:
        code = None

        try:
            error = json.load(exc)

            if isinstance(error, dict):
                value = error.get("code")

                if isinstance(value, str):
                    if ERROR_CODE.fullmatch(value):
                        code = value

        except (ValueError, UnicodeError, OSError):
            pass

        finally:
            exc.close()

        detail = f"HTTP {exc.code}"

        if code:
            detail += f", API error {code}"

        return None, detail

    except urllib.error.URLError:
        return None, "network error"

    except (ValueError, UnicodeError):
        return None, "invalid JSON response"

    except OSError:
        return None, "I/O error"


def validate_common(monitor_id, record):
    """Validate fields common to all monitor types."""

    if not isinstance(record, dict):
        return "INCONCLUSIVE", "unexpected response structure"

    returned_id = record.get("id")

    if type(returned_id) is not int:
        return "INCONCLUSIVE", "invalid monitor ID type"

    if returned_id != monitor_id:
        return "INCONCLUSIVE", "monitor ID mismatch"

    status = record.get("status")

    if status not in ("UP", "DOWN"):
        return "INCONCLUSIVE", "unexpected monitor status"

    return "PASS", "common fields verified"


def validate_port(monitor_id, record, expected):
    """Validate TCP monitor configuration and reported state."""

    port, ip_version, expected_state = expected

    result, reason = validate_common(monitor_id, record)

    if result != "PASS":
        return result, reason

    if record.get("type") != "PORT":
        return "INCONCLUSIVE", "monitor type mismatch"

    if record.get("url") != TARGET:
        return "INCONCLUSIVE", "monitor target mismatch"

    returned_port = record.get("port")

    if type(returned_port) is not int:
        return "INCONCLUSIVE", "invalid TCP port type"

    if returned_port != port:
        return "INCONCLUSIVE", "TCP port mismatch"

    config = record.get("config")

    if not isinstance(config, dict):
        return "INCONCLUSIVE", "missing IP configuration"

    if config.get("ipVersion") != ip_version:
        return "INCONCLUSIVE", "IP version mismatch"

    expected_alert = (
        "OPEN"
        if expected_state == "CLOSED"
        else "CLOSED"
    )

    if record.get("portAlertCondition") != expected_alert:
        return "INCONCLUSIVE", "alert condition mismatch"

    status = record["status"]

    description = (
        f"TCP {port} {ip_version}: "
        f"expected {expected_state}, "
        f"monitor reports {status}"
    )

    if status == "DOWN":
        return "FAIL", description

    return "PASS", description


def validate_udp(monitor_id, record, expected):
    """Validate UDP monitor configuration and reported state."""

    port, ip_version, expected_state = expected

    result, reason = validate_common(monitor_id, record)

    if result != "PASS":
        return result, reason

    if record.get("type") != "UDP":
        return "INCONCLUSIVE", "UDP monitor type mismatch"

    if record.get("url") != TARGET:
        return "INCONCLUSIVE", "monitor target mismatch"

    returned_port = record.get("port")

    if type(returned_port) is not int:
        return "INCONCLUSIVE", "invalid UDP port type"

    if returned_port != port:
        return "INCONCLUSIVE", "UDP port mismatch"

    config = record.get("config")

    if not isinstance(config, dict):
        return "INCONCLUSIVE", "missing IP configuration"

    if config.get("ipVersion") != ip_version:
        return "INCONCLUSIVE", "IP version mismatch"

    status = record["status"]

    description = (
        f"UDP {port} {ip_version}: "
        f"expected {expected_state}, "
        f"monitor reports {status}"
    )

    if expected_state == "OPEN" and status == "DOWN":
        return "FAIL", description

    if expected_state == "CLOSED" and status == "UP":
        return "FAIL", description

    return "PASS", description


def validate_http(monitor_id, record, expected_url):
    """Validate HTTPS availability monitor."""

    result, reason = validate_common(monitor_id, record)

    if result != "PASS":
        return result, reason

    if record.get("type") != "HTTP":
        return "INCONCLUSIVE", "HTTP monitor type mismatch"

    if record.get("url") != expected_url:
        return "INCONCLUSIVE", "HTTP monitor URL mismatch"

    status = record["status"]

    if status == "DOWN":
        return "FAIL", "HTTPS availability monitor reports DOWN"

    return "PASS", "HTTPS availability monitor reports UP"


def main():
    token = os.environ.get("UPTIMEROBOT_TOKEN", "")

    if not token:
        print(
            "INCONCLUSIVE: missing API credential",
            file=sys.stderr,
            flush=True,
        )
        return 2

    print("UptimeRobot API v3 strict validation", flush=True)
    print("Authentication: Bearer token configured", flush=True)
    print("Credential contents: not displayed", flush=True)

    total = len(TCP_MONITORS) + len(UDP_MONITORS) + len(HTTP_MONITORS)

    print(f"Requested monitors: {total}", flush=True)

    results = []

    for monitor_id, expected in TCP_MONITORS.items():
        record, error = fetch_monitor(token, monitor_id)

        if error:
            result = "INCONCLUSIVE"
            reason = error
        else:
            result, reason = validate_port(
                monitor_id,
                record,
                expected,
            )

        results.append(result)

        print(
            f"{result}: monitor {monitor_id}: {reason}",
            flush=True,
        )

    for monitor_id, expected in UDP_MONITORS.items():
        record, error = fetch_monitor(token, monitor_id)

        if error:
            result = "INCONCLUSIVE"
            reason = error
        else:
            result, reason = validate_udp(
                monitor_id,
                record,
                expected,
            )

        results.append(result)

        print(
            f"{result}: monitor {monitor_id}: {reason}",
            flush=True,
        )

    for monitor_id, expected_url in HTTP_MONITORS.items():
        record, error = fetch_monitor(token, monitor_id)

        if error:
            result = "INCONCLUSIVE"
            reason = error
        else:
            result, reason = validate_http(
                monitor_id,
                record,
                expected_url,
            )

        results.append(result)

        print(
            f"{result}: monitor {monitor_id}: {reason}",
            flush=True,
        )

    print("\nSUMMARY", flush=True)

    for state in ("PASS", "FAIL", "INCONCLUSIVE"):
        count = results.count(state)

        print(
            f"{state}: {count}",
            flush=True,
        )

    if "INCONCLUSIVE" in results:
        print("OVERALL: INCONCLUSIVE", flush=True)
        return 2

    if "FAIL" in results:
        print("OVERALL: FAIL", flush=True)
        return 1

    print("OVERALL: PASS", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())