import importlib.util
import io
import json
import os
import unittest
import urllib.error
from pathlib import Path
from unittest import mock

SCRIPT = (
    Path(__file__).resolve().parents[1]
    / "scripts"
    / "uptimerobot-ipv6-inspect.py"
)

spec = importlib.util.spec_from_file_location(
    "uptimerobot_ipv6_inspect", SCRIPT
)
inspect = importlib.util.module_from_spec(spec)
spec.loader.exec_module(inspect)


class FakeResponse:
    def __init__(self, payload):
        self.status = 200
        self._body = io.StringIO(json.dumps(payload))

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def read(self, *args):
        return self._body.read(*args)


def http_error(code, api_code="000-014"):
    return urllib.error.HTTPError(
        "https://api.uptimerobot.com/v3/monitors/1",
        code,
        "error",
        {},
        io.StringIO(json.dumps({"code": api_code})),
    )


def port_record(monitor_id, expected, status="UP"):
    port, ip_version, expected_state = expected
    return {
        "id": monitor_id,
        "type": "PORT",
        "url": inspect.TARGET,
        "port": port,
        "config": {"ipVersion": ip_version},
        "portAlertCondition": (
            "OPEN" if expected_state == "CLOSED" else "CLOSED"
        ),
        "status": status,
    }


class Port21ExpectationTests(unittest.TestCase):
    def test_port_21_monitors_expect_closed(self):
        self.assertEqual(
            inspect.TCP_MONITORS[805097170], (21, "ipv4Only", "CLOSED")
        )
        self.assertEqual(
            inspect.TCP_MONITORS[805097172], (21, "ipv6Only", "CLOSED")
        )

    def test_port_21_closed_monitor_up_passes(self):
        for monitor_id in (805097170, 805097172):
            expected = inspect.TCP_MONITORS[monitor_id]
            result, _ = inspect.validate_port(
                monitor_id, port_record(monitor_id, expected), expected
            )
            self.assertEqual(result, "PASS")


class Port3478AlertConditionTests(unittest.TestCase):
    def test_3478_monitors_ignore_alert_condition(self):
        for monitor_id in (805097210, 805097215):
            expected = inspect.TCP_MONITORS[monitor_id]
            record = port_record(monitor_id, expected)
            record["portAlertCondition"] = "OPEN"  # any value
            result, _ = inspect.validate_port(
                monitor_id, record, expected
            )
            self.assertEqual(result, "PASS")

    def test_other_ports_still_enforce_alert_condition(self):
        monitor_id = 805094529  # TCP 80 ipv4Only, expected OPEN
        expected = inspect.TCP_MONITORS[monitor_id]
        record = port_record(monitor_id, expected)
        record["portAlertCondition"] = "OPEN"  # wrong: expected CLOSED
        result, reason = inspect.validate_port(
            monitor_id, record, expected
        )
        self.assertEqual(result, "INCONCLUSIVE")
        self.assertEqual(reason, "alert condition mismatch")


class FetchMonitorRetryTests(unittest.TestCase):
    def test_429_then_success_retries(self):
        payload = {"id": 805097073}
        with mock.patch.object(
            inspect.urllib.request,
            "urlopen",
            side_effect=[http_error(429), FakeResponse(payload)],
        ) as urlopen, mock.patch.object(inspect.time, "sleep") as sleep:
            record, error = inspect.fetch_monitor("token", 805097073)

        self.assertIsNone(error)
        self.assertEqual(record, payload)
        self.assertEqual(urlopen.call_count, 2)
        sleep.assert_called_once_with(inspect.RETRY_DELAY)

    def test_persistent_429_gives_up_after_max_attempts(self):
        with mock.patch.object(
            inspect.urllib.request,
            "urlopen",
            side_effect=[http_error(429) for _ in range(inspect.MAX_ATTEMPTS)],
        ) as urlopen, mock.patch.object(inspect.time, "sleep"):
            record, error = inspect.fetch_monitor("token", 805097073)

        self.assertIsNone(record)
        self.assertEqual(error, "HTTP 429, API error 000-014")
        self.assertEqual(urlopen.call_count, inspect.MAX_ATTEMPTS)

    def test_non_429_error_not_retried(self):
        with mock.patch.object(
            inspect.urllib.request,
            "urlopen",
            side_effect=http_error(500, "001-001"),
        ) as urlopen, mock.patch.object(inspect.time, "sleep") as sleep:
            record, error = inspect.fetch_monitor("token", 805097073)

        self.assertIsNone(record)
        self.assertEqual(error, "HTTP 500, API error 001-001")
        self.assertEqual(urlopen.call_count, 1)
        sleep.assert_not_called()


class MainPacingTests(unittest.TestCase):
    def test_main_paces_between_fetches(self):
        def fake_fetch(token, monitor_id):
            if monitor_id in inspect.TCP_MONITORS:
                return (
                    port_record(monitor_id, inspect.TCP_MONITORS[monitor_id]),
                    None,
                )
            return (
                {
                    "id": monitor_id,
                    "type": "HTTP",
                    "url": inspect.HTTP_MONITORS[monitor_id],
                    "status": "UP",
                },
                None,
            )

        with mock.patch.dict(
            os.environ, {"UPTIMEROBOT_TOKEN": "token"}
        ), mock.patch.object(
            inspect, "fetch_monitor", side_effect=fake_fetch
        ), mock.patch.object(inspect.time, "sleep") as sleep:
            self.assertEqual(inspect.main(), 0)

        total = len(inspect.TCP_MONITORS) + len(inspect.HTTP_MONITORS)
        self.assertEqual(sleep.call_count, total - 1)
        sleep.assert_called_with(inspect.REQUEST_DELAY)


if __name__ == "__main__":
    unittest.main()
