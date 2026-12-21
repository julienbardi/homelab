#!/usr/bin/env python3
"""Unit tests for scripts/udp-exposure-check.py (stdlib unittest only)."""

import importlib.util
import os
import socket
import struct
import sys
import unittest
from unittest import mock

SCRIPT = os.path.join(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
    "scripts", "udp-exposure-check.py",
)

spec = importlib.util.spec_from_file_location("udp_exposure_check", SCRIPT)
udp = importlib.util.module_from_spec(spec)
spec.loader.exec_module(udp)

TID = b"\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\x0b\x0c"


def stun_response(tid=TID, msg_type=0x0101, magic=0x2112A442, length=0):
    return struct.pack("!HHI12s", msg_type, length, magic, tid)


def dns_response(query_id=0x1234, flags=0x8180, qdcount=1):
    return struct.pack("!HHHHHH", query_id, flags, qdcount, 1, 0, 0) + b"\x00"


class StunRequestTests(unittest.TestCase):
    def test_request_is_20_bytes_with_magic(self):
        payload = udp.stun_binding_request()
        self.assertEqual(len(payload), 20)
        self.assertEqual(
            struct.unpack("!HHI", payload[:8]), (0x0001, 0, 0x2112A442)
        )

    def test_transaction_ids_are_unique(self):
        self.assertNotEqual(
            udp.stun_binding_request()[8:], udp.stun_binding_request()[8:]
        )


class StunResponseTests(unittest.TestCase):
    def test_valid_response(self):
        self.assertTrue(udp.is_valid_stun_response(stun_response(), TID))

    def test_wrong_transaction_id(self):
        self.assertFalse(udp.is_valid_stun_response(stun_response(), b"\x00" * 12))

    def test_request_type_is_not_a_response(self):
        self.assertFalse(
            udp.is_valid_stun_response(stun_response(msg_type=0x0001), TID)
        )

    def test_wrong_magic(self):
        self.assertFalse(
            udp.is_valid_stun_response(stun_response(magic=0xDEADBEEF), TID)
        )

    def test_truncated_and_garbage(self):
        self.assertFalse(udp.is_valid_stun_response(stun_response()[:10], TID))
        self.assertFalse(udp.is_valid_stun_response(b"\x00" * 20, TID))

    def test_length_mismatch(self):
        self.assertFalse(
            udp.is_valid_stun_response(stun_response(length=4), TID)
        )


class DnsResponseTests(unittest.TestCase):
    def test_valid_response(self):
        self.assertTrue(udp.is_valid_dns_response(dns_response()))

    def test_wrong_query_id(self):
        self.assertFalse(udp.is_valid_dns_response(dns_response(query_id=0x9999)))

    def test_qr_flag_clear(self):
        self.assertFalse(udp.is_valid_dns_response(dns_response(flags=0x0100)))

    def test_no_questions(self):
        self.assertFalse(udp.is_valid_dns_response(dns_response(qdcount=0)))

    def test_truncated(self):
        self.assertFalse(udp.is_valid_dns_response(b"\x00" * 11))


class CheckOpenTests(unittest.TestCase):
    def run_check(self, probe_result):
        with mock.patch.object(udp, "probe_udp", return_value=probe_result):
            return udp.check_open(
                "203.0.113.1", socket.AF_INET, 3478, b"req",
                lambda data: data == b"ok", 5.0,
            )

    def test_valid_response_passes(self):
        self.assertEqual(self.run_check(("response", "20 bytes", b"ok"))[0], "PASS")

    def test_invalid_response_fails(self):
        self.assertEqual(self.run_check(("response", "20 bytes", b"junk"))[0], "FAIL")

    def test_unreachable_and_silence_fail(self):
        self.assertEqual(self.run_check(("unreachable", "ICMP", None))[0], "FAIL")
        self.assertEqual(self.run_check(("silence", "timeout", None))[0], "FAIL")

    def test_probe_error_inconclusive(self):
        self.assertEqual(self.run_check(("error", "boom", None))[0], "INCONCLUSIVE")


class CheckClosedTests(unittest.TestCase):
    def run_check(self, probe_result):
        with mock.patch.object(udp, "probe_udp", return_value=probe_result):
            return udp.check_closed(
                "203.0.113.1", socket.AF_INET, 53, b"req",
                lambda data: data == b"ok", 5.0,
            )

    def test_unreachable_passes(self):
        self.assertEqual(self.run_check(("unreachable", "ICMP", None))[0], "PASS")

    def test_silence_passes_as_filtered(self):
        self.assertEqual(self.run_check(("silence", "timeout", None))[0], "PASS")

    def test_valid_response_fails(self):
        self.assertEqual(self.run_check(("response", "12 bytes", b"ok"))[0], "FAIL")

    def test_invalid_response_inconclusive(self):
        self.assertEqual(self.run_check(("response", "12 bytes", b"junk"))[0], "INCONCLUSIVE")

    def test_probe_error_inconclusive(self):
        self.assertEqual(self.run_check(("error", "boom", None))[0], "INCONCLUSIVE")


class FamilySelectionTests(unittest.TestCase):
    def run_main(self, argv):
        with mock.patch.object(sys, "argv", ["udp-exposure-check.py"] + argv):
            return udp.main()

    def test_unknown_family_rejected(self):
        self.assertEqual(self.run_main(["--families", "not-ipv4"]), 2)

    def test_empty_selection_rejected(self):
        self.assertEqual(self.run_main(["--families", ""]), 2)

    def test_ipv4_only_selects_ipv4(self):
        with mock.patch.object(udp, "resolve_public", side_effect=LookupError("x")):
            self.assertEqual(self.run_main(["--families", "ipv4"]), 2)


if __name__ == "__main__":
    unittest.main()
