#!/usr/bin/env python3
"""Unit tests for scripts/doh-simple-shim.py (stdlib unittest only)."""

import base64
import http.client
import importlib.util
import os
import struct
import threading
import unittest
import urllib.parse
from unittest import mock

SCRIPT = os.path.join(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
    "scripts", "doh-simple-shim.py",
)

spec = importlib.util.spec_from_file_location("doh_simple_shim", SCRIPT)
shim = importlib.util.module_from_spec(spec)
spec.loader.exec_module(shim)


def decode_query(data):
    qid, flags, qd, an, ns, ar = struct.unpack("!HHHHHH", data[:12])
    labels, pos = [], 12
    while data[pos] != 0:
        size = data[pos]
        labels.append(data[pos + 1:pos + 1 + size].decode("ascii"))
        pos += 1 + size
    pos += 1
    qtype, qclass = struct.unpack("!HH", data[pos:pos + 4])
    return qid, flags, qd, ".".join(labels), qtype, qclass


class BuildQueryTests(unittest.TestCase):
    def test_a_query_wire_format(self):
        qid, flags, qd, name, qtype, qclass = decode_query(
            shim.build_query("bardi.ch", 1, qid=0xAAAA)
        )
        self.assertEqual((qid, flags, qd), (0xAAAA, 0x0100, 1))
        self.assertEqual((name, qtype, qclass), ("bardi.ch", 1, 1))

    def test_aaaa_and_fixed_id_roundtrip(self):
        data = shim.build_query("sub.example.com", 28, qid=0)
        self.assertEqual(decode_query(data)[3:], ("sub.example.com", 28, 1))
        # RFC 8484 GET form of the same query (id 0, A): matches mk/70_dnsdist.mk probe shape
        token = base64.urlsafe_b64encode(
            shim.build_query("example.com", 1, qid=0)
        ).rstrip(b"=").decode()
        self.assertEqual(token, "AAABAAABAAAAAAAAB2V4YW1wbGUDY29tAAABAAE")


class ValidateNameTests(unittest.TestCase):
    def test_ok(self):
        self.assertEqual(shim.validate_name("bardi.ch"), "bardi.ch")
        self.assertEqual(shim.validate_name("BARDI.CH."), "bardi.ch")
        self.assertEqual(shim.validate_name("a-b.example.com"), "a-b.example.com")

    def test_rejects(self):
        for bad in ["", ".", "bardi..ch", "-bad.ch", "bad-.ch", "bad_name.ch",
                    "a b.ch", "bardi.ch ", "a" * 64 + ".ch", "bü.ch"]:
            self.assertIsNone(shim.validate_name(bad), bad)


class ParseTypeTests(unittest.TestCase):
    def test_names_and_numbers(self):
        self.assertEqual(shim.parse_type("A"), 1)
        self.assertEqual(shim.parse_type("aaaa"), 28)
        self.assertEqual(shim.parse_type("TXT"), 16)
        self.assertEqual(shim.parse_type("28"), 28)

    def test_rejects(self):
        for bad in ["", "ANY2", "0", "65536", "A A", "-1"]:
            self.assertIsNone(shim.parse_type(bad), bad)


class HandlerTests(unittest.TestCase):
    def setUp(self):
        self.server = shim.Server(("127.0.0.1", 0), shim.Handler)
        self.port = self.server.server_address[1]
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()

    def get(self, path):
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        conn.request("GET", path)
        resp = conn.getresponse()
        body = resp.read()
        conn.close()
        return resp.status, resp.getheader("Content-Type"), body

    def test_name_type_forwards_wire_query(self):
        captured = {}

        def fake_fetch(query):
            captured["query"] = query
            return 200, b"\xaa\xaa\x81\x80\x00\x01\x00\x00\x00\x00\x00\x00"

        with mock.patch.object(shim, "fetch_upstream", fake_fetch):
            status, ctype, body = self.get(
                "/dns-query?" + urllib.parse.urlencode(
                    {"name": "bardi.ch", "type": "A"}))
        self.assertEqual((status, ctype), (200, "application/dns-message"))
        self.assertTrue(body.startswith(b"\xaa\xaa"))
        _, _, _, name, qtype, _ = decode_query(captured["query"])
        self.assertEqual((name, qtype), ("bardi.ch", 1))

    def test_bad_name_or_type_is_400(self):
        for path in ["/dns-query?name=bad..ch&type=A",
                     "/dns-query?name=bardi.ch&type=NOPE",
                     "/dns-query?name=bardi.ch",
                     "/dns-query?dns=AAABAAAB"]:
            self.assertEqual(self.get(path)[0], 400, path)

    def test_wrong_path_is_404(self):
        self.assertEqual(self.get("/other?name=bardi.ch&type=A")[0], 404)

    def test_upstream_failure_is_502(self):
        with mock.patch.object(shim, "fetch_upstream",
                               side_effect=OSError("down")):
            self.assertEqual(
                self.get("/dns-query?name=bardi.ch&type=A")[0], 502)


if __name__ == "__main__":
    unittest.main()
