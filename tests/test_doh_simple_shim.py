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


# Wire-format response: question bardi.ch/A, one answer (compressed
# name pointer, TTL 60, A 82.136.102.212).
A_RESPONSE = (
    b"\xaa\xaa\x81\x80\x00\x01\x00\x01\x00\x00\x00\x00"
    b"\x05bardi\x02ch\x00\x00\x01\x00\x01"
    b"\xc0\x0c\x00\x01\x00\x01\x00\x00\x00\x3c\x00\x04\x52\x88\x66\xd4"
)

# Wire-format response: question netbird.bardi.ch/A, one CNAME answer
# whose target is a compression pointer (0xc014) into the question
# name. Rendering it as hex produced the bogus "c014" output.
CNAME_RESPONSE = (
    b"\xaa\xaa\x81\x80\x00\x01\x00\x01\x00\x00\x00\x00"
    b"\x07netbird\x05bardi\x02ch\x00\x00\x01\x00\x01"
    b"\xc0\x0c\x00\x05\x00\x01\x00\x00\x54\x60\x00\x02\xc0\x14"
)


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


class FetchUpstreamTests(unittest.TestCase):
    def test_https_h2_uses_tls_context_alpn_and_sni(self):
        # dnsdist requires HTTP/2 (RFC 8484 §5.2): fetch_upstream must
        # negotiate ALPN h2 and use bardi.ch SNI, not HTTP/1.1.
        import h2.events

        raw = mock.Mock(name="raw_sock")
        tls = mock.Mock(name="tls_sock")
        tls.selected_alpn_protocol.return_value = "h2"
        tls.recv.side_effect = [
            b"\x00\x00\x00\x04\x01\x00\x00\x00\x00",  # SETTINGS frame
            b"",  # EOF: no response events, so status defaults to 502
        ]
        ctx = mock.Mock(name="ssl_ctx")
        ctx.wrap_socket.return_value = tls
        with mock.patch.object(shim, "UPSTREAM_SCHEME", "https"), \
                mock.patch.object(shim, "UPSTREAM_TLS_SERVER_NAME", "bardi.ch"), \
                mock.patch.object(shim, "UPSTREAM_CA", ""), \
                mock.patch.object(shim.ssl, "create_default_context",
                                  return_value=ctx) as mk_ctx, \
                mock.patch.object(shim.socket, "create_connection",
                                  return_value=raw) as mk_create:
            status, body = shim.fetch_upstream(b"\x00\x00")
        mk_ctx.assert_called_once_with(cafile=None)
        ctx.set_alpn_protocols.assert_called_once_with(["h2"])
        ctx.wrap_socket.assert_called_once_with(
            raw, server_hostname="bardi.ch")
        mk_create.assert_called_once_with(("10.89.12.4", 8053), shim.TIMEOUT)
        # Client frames must be flushed to the socket, not just buffered:
        # without data_to_send() the server never sees the request.
        self.assertTrue(tls.sendall.called)
        self.assertEqual((status, body), (502, b""))

    def test_response_status_parsed_from_bytes_headers(self):
        # Regression: h2 yields header names/values as bytes, so
        # `name == ":status"` never matched and every upstream 200
        # was reported as 502 despite a valid DNS body.
        import h2.events

        resp = h2.events.ResponseReceived()
        resp.headers = [(b":status", b"200"),
                        (b"content-type", b"application/dns-message")]
        resp.stream_id = 1
        data_ev = h2.events.DataReceived()
        data_ev.data = b"\x99\x32\x81\x80"
        data_ev.flow_controlled_length = 4
        data_ev.stream_id = 1
        ended = h2.events.StreamEnded()
        ended.stream_id = 1

        raw = mock.Mock(name="raw_sock")
        tls = mock.Mock(name="tls_sock")
        tls.selected_alpn_protocol.return_value = "h2"
        tls.recv.side_effect = [b"frame", b""]
        ctx = mock.Mock(name="ssl_ctx")
        ctx.wrap_socket.return_value = tls

        conn = mock.Mock(name="h2_conn")
        conn.data_to_send.return_value = b""
        conn.receive_data.return_value = [resp, data_ev, ended]

        with mock.patch.object(shim, "UPSTREAM_SCHEME", "https"), \
                mock.patch.object(shim, "UPSTREAM_TLS_SERVER_NAME", "bardi.ch"), \
                mock.patch.object(shim, "UPSTREAM_CA", ""), \
                mock.patch.object(shim.ssl, "create_default_context",
                                   return_value=ctx), \
                mock.patch.object(shim.socket, "create_connection",
                                   return_value=raw), \
                mock.patch("h2.connection.H2Connection", return_value=conn):
            status, body = shim.fetch_upstream(b"\x00\x00")
        self.assertEqual((status, body), (200, b"\x99\x32\x81\x80"))

    def test_http_scheme_rejected(self):
        # dnsdist's DoH listener is HTTPS/HTTP/2 only; HTTP/1.1 gets 505.
        with mock.patch.object(shim, "UPSTREAM_SCHEME", "http"):
            with self.assertRaises(ValueError):
                shim.fetch_upstream(b"\x00\x00")

    def test_bad_scheme_raises(self):
        with mock.patch.object(shim, "UPSTREAM_SCHEME", "gopher"):
            with self.assertRaises(ValueError):
                shim.fetch_upstream(b"\x00\x00")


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

    def get(self, path, headers=None):
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        conn.request("GET", path, headers=headers or {})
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
                    {"name": "bardi.ch", "type": "A"}),
                headers={"Accept": "application/dns-message"})
        self.assertEqual((status, ctype), (200, "application/dns-message"))
        self.assertTrue(body.startswith(b"\xaa\xaa"))
        _, _, _, name, qtype, _ = decode_query(captured["query"])
        self.assertEqual((name, qtype), ("bardi.ch", 1))

    def test_no_accept_returns_text(self):
        # Browsers and plain curl send no Accept: application/dns-message,
        # so the shim renders the answer as plain text.
        with mock.patch.object(shim, "fetch_upstream",
                               return_value=(200, A_RESPONSE)):
            status, ctype, body = self.get("/dns-query?name=bardi.ch&type=A")
        self.assertEqual(status, 200)
        self.assertEqual(ctype, "text/plain")
        self.assertEqual(body, b"bardi.ch. 60 IN A 82.136.102.212\n")

    def test_text_accept_returns_text(self):
        with mock.patch.object(shim, "fetch_upstream",
                               return_value=(200, A_RESPONSE)):
            status, ctype, body = self.get(
                "/dns-query?name=bardi.ch&type=A",
                headers={"Accept": "text/plain"})
        self.assertEqual(status, 200)
        self.assertEqual(ctype, "text/plain")
        self.assertEqual(body, b"bardi.ch. 60 IN A 82.136.102.212\n")

    def test_cname_compression_pointer_rendered_as_name(self):
        # Regression: a CNAME target encoded as a compression pointer
        # (0xc014) must render as the target name, not the hex "c014".
        with mock.patch.object(shim, "fetch_upstream",
                               return_value=(200, CNAME_RESPONSE)):
            status, ctype, body = self.get(
                "/dns-query?name=netbird.bardi.ch&type=A")
        self.assertEqual(status, 200)
        self.assertEqual(ctype, "text/plain")
        self.assertEqual(body, b"netbird.bardi.ch. 21600 IN CNAME bardi.ch\n")

    def test_malformed_upstream_falls_back_to_binary(self):
        # A body that is not a parseable DNS message is passed through
        # raw rather than rendered as garbage.
        with mock.patch.object(shim, "fetch_upstream",
                               return_value=(200, b"not a dns message")):
            status, ctype, body = self.get("/dns-query?name=bardi.ch&type=A")
        self.assertEqual(status, 200)
        self.assertEqual(ctype, "application/dns-message")
        self.assertEqual(body, b"not a dns message")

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
