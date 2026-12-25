#!/usr/bin/env python3
"""Friendly GET shim for DNS-over-HTTPS: ?name=<host>&type=<QTYPE>.

dnsdist's addDOHLocal speaks RFC 8484 only: the GET `dns=` parameter must
be base64url of a full wire-format message. This loopback-only shim
accepts the human form, builds the wire-format query, and forwards it as
an RFC 8484 POST to dnsdist. dnsdist's DoH listener requires HTTP/2
(RFC 8484 §5.2: "This server implements RFC 8484 - DNS Queries over
HTTP, and requires HTTP/2"), so the upstream POST is made with the
`h2` library (python3-h2) over TLS with ALPN `h2` — plain HTTP/1.1
gets a 505. RFC 8484 GET/POST requests bypass the shim (Caddy routes
only ?name=&type= GETs here), so existing clients are unaffected.

Stdlib + `h2` only. Bind and upstream are configured via environment:
  DOH_SIMPLE_LISTEN (default 127.0.0.1)
  DOH_SIMPLE_PORT   (default 8054)
  DOH_SIMPLE_UPSTREAM_SCHEME (default https; dnsdist's DoH listener is
    TLS-only — addDOHLocal with a cert, see config/dnsdist/)
  DOH_SIMPLE_UPSTREAM_HOST (default 10.89.12.4)
  DOH_SIMPLE_UPSTREAM_PORT (default 8053)
  DOH_SIMPLE_UPSTREAM_PATH (default /dns-query)
  DOH_SIMPLE_UPSTREAM_TLS_SERVER_NAME (default bardi.ch; SNI/hostname
    used for TLS verification, like Caddy's tls_server_name)
  DOH_SIMPLE_UPSTREAM_CA (default: system CA bundle)
  DOH_SIMPLE_TIMEOUT (default 5 seconds)
"""

import base64
import http.client
import http.server
import os
import random
import socket
import socketserver
import ssl
import struct
import sys
import urllib.parse

LISTEN = os.environ.get("DOH_SIMPLE_LISTEN", "127.0.0.1")
PORT = int(os.environ.get("DOH_SIMPLE_PORT", "8054"))
UPSTREAM_SCHEME = os.environ.get("DOH_SIMPLE_UPSTREAM_SCHEME", "https").lower()
UPSTREAM_HOST = os.environ.get("DOH_SIMPLE_UPSTREAM_HOST", "10.89.12.4")
UPSTREAM_PORT = int(os.environ.get("DOH_SIMPLE_UPSTREAM_PORT", "8053"))
UPSTREAM_PATH = os.environ.get("DOH_SIMPLE_UPSTREAM_PATH", "/dns-query")
UPSTREAM_TLS_SERVER_NAME = os.environ.get(
    "DOH_SIMPLE_UPSTREAM_TLS_SERVER_NAME", "bardi.ch")
UPSTREAM_CA = os.environ.get("DOH_SIMPLE_UPSTREAM_CA", "")
TIMEOUT = float(os.environ.get("DOH_SIMPLE_TIMEOUT", "5"))

QTYPE_NAMES = {
    "A": 1, "NS": 2, "CNAME": 5, "SOA": 6, "PTR": 12, "MX": 15,
    "TXT": 16, "AAAA": 28, "SRV": 33, "CAA": 257, "ANY": 255,
}
QCLASS_IN = 1
MAX_NAME_LEN = 253
MAX_LABEL_LEN = 63


def validate_name(name):
    """Return the normalized (lowercase, no trailing dot) name or None."""
    if not name or name != name.strip():
        return None
    if name.endswith("."):
        name = name[:-1]
    if not name or len(name) > MAX_NAME_LEN:
        return None
    for label in name.split("."):
        if not 1 <= len(label) <= MAX_LABEL_LEN:
            return None
        if label.startswith("-") or label.startswith(".") or label.endswith("-"):
            return None
        if not all(ord(c) < 128 and (c.isalnum() or c == "-") for c in label):
            return None
    return name.lower()


def parse_type(value):
    """Return QTYPE int or None. Accepts names (A, AAAA, ...) and numbers."""
    if not value:
        return None
    if value.upper() in QTYPE_NAMES:
        return QTYPE_NAMES[value.upper()]
    if value.isdigit() and 1 <= int(value) <= 65535:
        return int(value)
    return None


def build_query(name, qtype, qid=None):
    """Build a single-question wire-format query (RD set, class IN)."""
    if qid is None:
        qid = random.getrandbits(16)
    header = struct.pack("!HHHHHH", qid, 0x0100, 1, 0, 0, 0)
    qname = b"".join(
        bytes([len(label)]) + label.encode("ascii")
        for label in name.split(".")
    ) + b"\x00"
    return header + qname + struct.pack("!HH", qtype, QCLASS_IN)


def _send(handler, status, body, content_type):
    handler.send_response(status)
    handler.send_header("Content-Type", content_type)
    handler.send_header("Content-Length", str(len(body)))
    handler.end_headers()
    handler.wfile.write(body)


def fetch_upstream(query):
    """POST a wire-format query to dnsdist over HTTP/2; return (status, body).

    dnsdist's DoH listener is TLS-only (addDOHLocal with a cert) and
    requires HTTP/2 (RFC 8484 §5.2), so the upstream POST is made with
    the `h2` library over TLS with ALPN `h2`, SNI/hostname verification
    against UPSTREAM_TLS_SERVER_NAME (bardi.ch), like Caddy's
    tls_server_name. Plain HTTP/1.1 gets a 505 from dnsdist.
    """
    if UPSTREAM_SCHEME != "https":
        raise ValueError(
            "unsupported upstream scheme: %r (dnsdist's DoH listener "
            "requires HTTPS/HTTP/2)" % UPSTREAM_SCHEME
        )
    import h2.connection
    import h2.config
    import h2.events

    context = ssl.create_default_context(cafile=UPSTREAM_CA or None)
    # create_default_context does not guarantee a minimum TLS version
    # (CodeQL py/insecure-protocol-version); dnsdist only needs modern TLS.
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    context.set_alpn_protocols(["h2"])
    raw = socket.create_connection((UPSTREAM_HOST, UPSTREAM_PORT), TIMEOUT)
    sock = None
    try:
        sock = context.wrap_socket(
            raw, server_hostname=UPSTREAM_TLS_SERVER_NAME)
        if sock.selected_alpn_protocol() != "h2":
            raise OSError(
                "upstream negotiated ALPN %r, not h2"
                % sock.selected_alpn_protocol())
        sock.settimeout(TIMEOUT)
        conn = h2.connection.H2Connection(
            config=h2.config.H2Configuration(client_side=True)
        )
        conn.initiate_connection()
        stream_id = conn.get_next_available_stream_id()
        conn.send_headers(stream_id, [
            (":method", "POST"),
            (":path", UPSTREAM_PATH),
            (":scheme", "https"),
            (":authority", UPSTREAM_TLS_SERVER_NAME),
            ("content-type", "application/dns-message"),
            ("accept", "application/dns-message"),
            ("content-length", str(len(query))),
        ])
        conn.send_data(stream_id, query, end_stream=True)
        # h2 only buffers frames; they must be flushed to the socket.
        sock.sendall(conn.data_to_send())
        status, body = None, bytearray()
        while True:
            data = sock.recv(65536)
            if not data:
                break
            for event in conn.receive_data(data):
                if isinstance(event, h2.events.ResponseReceived):
                    for name, value in event.headers:
                        # h2 yields header names/values as bytes.
                        if isinstance(name, bytes):
                            name = name.decode("ascii", "ignore")
                        if isinstance(value, bytes):
                            value = value.decode("ascii", "ignore")
                        if name == ":status":
                            status = int(value)
                elif isinstance(event, h2.events.DataReceived):
                    body += event.data
                    conn.acknowledge_received_data(
                        event.flow_controlled_length, event.stream_id)
                elif isinstance(event, h2.events.StreamEnded):
                    return status if status is not None else 502, bytes(body)
            # Flush SETTINGS ACKs / window updates produced while reading.
            sock.sendall(conn.data_to_send())
        return status if status is not None else 502, bytes(body)
    finally:
        if sock is not None:
            try:
                sock.close()
            except Exception:
                pass
        raw.close()


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        parsed = urllib.parse.urlparse(self.path)
        if parsed.path != UPSTREAM_PATH:
            _send(self, 404, b"not found\n", "text/plain")
            return
        params = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)
        name = validate_name(params.get("name", [""])[0])
        qtype = parse_type(params.get("type", [""])[0])
        if name is None or qtype is None:
            _send(
                self, 400,
                b"usage: /dns-query?name=<hostname>&type=<A|AAAA|TXT|...>\n",
                "text/plain",
            )
            return
        try:
            status, body = fetch_upstream(build_query(name, qtype))
        except (OSError, http.client.HTTPException, ValueError):
            _send(self, 502, b"upstream DNS-over-HTTPS unavailable\n", "text/plain")
            return
        _send(self, status, body, "application/dns-message")

    def log_message(self, fmt, *args):
        sys.stderr.write("%s - %s\n" % (self.address_string(), fmt % args))


class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True


def main():
    Server((LISTEN, PORT), Handler).serve_forever()


if __name__ == "__main__":
    main()
