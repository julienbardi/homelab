#!/usr/bin/env python3
"""Friendly GET shim for DNS-over-HTTPS: ?name=<host>&type=<QTYPE>.

dnsdist's addDOHLocal speaks RFC 8484 only: the GET `dns=` parameter must
be base64url of a full wire-format message. This loopback-only shim
accepts the human form, builds the wire-format query, and forwards it as
an RFC 8484 POST to dnsdist. RFC 8484 GET/POST requests bypass the shim
(Caddy routes only ?name=&type= GETs here), so existing clients are
unaffected.

Stdlib only. Bind and upstream are configured via environment:
  DOH_SIMPLE_LISTEN (default 127.0.0.1)
  DOH_SIMPLE_PORT   (default 8054)
  DOH_SIMPLE_UPSTREAM_HOST (default 10.89.12.4)
  DOH_SIMPLE_UPSTREAM_PORT (default 8053)
  DOH_SIMPLE_UPSTREAM_PATH (default /dns-query)
  DOH_SIMPLE_TIMEOUT (default 5 seconds)
"""

import base64
import http.client
import http.server
import os
import random
import socketserver
import struct
import sys
import urllib.parse

LISTEN = os.environ.get("DOH_SIMPLE_LISTEN", "127.0.0.1")
PORT = int(os.environ.get("DOH_SIMPLE_PORT", "8054"))
UPSTREAM_HOST = os.environ.get("DOH_SIMPLE_UPSTREAM_HOST", "10.89.12.4")
UPSTREAM_PORT = int(os.environ.get("DOH_SIMPLE_UPSTREAM_PORT", "8053"))
UPSTREAM_PATH = os.environ.get("DOH_SIMPLE_UPSTREAM_PATH", "/dns-query")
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
    """POST a wire-format query to dnsdist; return (status, body)."""
    conn = http.client.HTTPSConnection(
        UPSTREAM_HOST, UPSTREAM_PORT, timeout=TIMEOUT
    )
    try:
        conn.request(
            "POST", UPSTREAM_PATH, body=query,
            headers={
                "Content-Type": "application/dns-message",
                "Accept": "application/dns-message",
            },
        )
        resp = conn.getresponse()
        return resp.status, resp.read()
    finally:
        conn.close()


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
        except (OSError, http.client.HTTPException):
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
