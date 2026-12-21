#!/usr/bin/env python3
"""Probe public UDP exposure of bardi.ch from an external vantage point.

UDP has no handshake, so "open" is proven only by a validated protocol
response (STUN Binding success echoing the transaction ID, or a DNS
response echoing the query ID). For a port expected to be inaccessible,
an ICMP port-unreachable is conclusive and silence is accepted as
filtered -- neither proves closure, but both mean no publicly
accessible service answered the probe.

Checks (see docs/network-contract.md):
  UDP 3478 (NetBird STUN) -- expected OPEN: a STUN Binding request must
      receive a valid Binding success response.
  UDP 53 (DNS) -- expected inaccessible: a DNS query must receive no
      valid DNS response (ICMP port-unreachable or silence both pass).

Exit codes: 0 = all expectations met, 1 = expectation violated,
2 = inconclusive (DNS resolution failure, no public addresses, or
probe error). FAIL takes precedence over INCONCLUSIVE.
"""
import argparse
import ipaddress
import os
import socket
import struct
import sys

TARGET = "bardi.ch"
STUN_MAGIC = 0x2112A442
STUN_BINDING_REQUEST = 0x0001
DNS_QUERY_ID = 0x1234


def resolve_public(host, family):
    """Return sorted, exclusively public addresses for host in family."""
    try:
        infos = socket.getaddrinfo(host, None, family, socket.SOCK_DGRAM)
    except socket.gaierror as exc:
        raise LookupError(f"DNS lookup failed for {host}: {exc}") from exc
    addresses = sorted({item[4][0] for item in infos})
    if not addresses or any(not ipaddress.ip_address(ip).is_global for ip in addresses):
        raise LookupError(f"no exclusively public addresses for {host}")
    return addresses


STUN_BINDING_SUCCESS_RESPONSE = 0x0101


def stun_binding_request_with_id():
    """Build a 20-byte STUN Binding request; return (payload, transaction_id)."""
    transaction_id = os.urandom(12)
    payload = struct.pack(
        "!HHI12s",
        STUN_BINDING_REQUEST,
        0,
        STUN_MAGIC,
        transaction_id,
    )
    return payload, transaction_id


def stun_binding_request():
    """Build a 20-byte STUN Binding request with a random transaction ID."""
    payload, _ = stun_binding_request_with_id()
    return payload


def is_valid_stun_response(data, transaction_id):
    """True only for a Binding success response echoing the transaction ID."""
    if len(data) < 20:
        return False
    msg_type, length, magic, tid = struct.unpack("!HHI12s", data[:20])
    return (
        msg_type == STUN_BINDING_SUCCESS_RESPONSE
        and magic == STUN_MAGIC
        and tid == transaction_id
        and length == len(data) - 20
    )


def dns_query(name):
    """Build a minimal DNS A query for name (RFC 1035)."""
    labels = b"".join(bytes([len(part)]) + part.encode() for part in name.split("."))
    return struct.pack("!HHHHHH", DNS_QUERY_ID, 0x0100, 1, 0, 0, 0) + labels + b"\x00" + struct.pack("!HH", 1, 1)


def is_valid_dns_response(data, query_id=DNS_QUERY_ID):
    """True only for a DNS response echoing the query ID with QR set."""
    if len(data) < 12:
        return False
    resp_id, flags, qdcount, _an, _ns, _ar = struct.unpack("!HHHHHH", data[:12])
    return resp_id == query_id and bool(flags & 0x8000) and qdcount >= 1


def probe_udp(address, family, port, payload, timeout):
    """Send one UDP datagram; return (kind, detail, data).

    kind is "response" (any datagram back), "unreachable" (ICMP port
    unreachable surfaced as ConnectionRefusedError), or "silence".
    data is the received datagram for "response", else None.
    """
    with socket.socket(family, socket.SOCK_DGRAM) as sock:
        sock.settimeout(timeout)
        try:
            sock.sendto(payload, (address, port))
            data, _ = sock.recvfrom(2048)
        except ConnectionRefusedError:
            return "unreachable", "ICMP port-unreachable", None
        except socket.timeout:
            return "silence", "no response within timeout", None
        except OSError as exc:
            return "error", str(exc), None
    return "response", f"{len(data)} bytes received", data


def check_open(address, family, port, payload, validator, timeout):
    kind, detail, data = probe_udp(address, family, port, payload, timeout)
    if kind == "response":
        if validator(data):
            return "PASS", f"UDP {port} {address}: valid response received ({detail})"
        return "FAIL", f"UDP {port} {address}: expected OPEN, got invalid response ({detail})"
    if kind == "unreachable":
        return "FAIL", f"UDP {port} {address}: expected OPEN, got {detail}"
    if kind == "silence":
        return "FAIL", f"UDP {port} {address}: expected OPEN, got {detail}"
    return "INCONCLUSIVE", f"UDP {port} {address}: probe error: {detail}"


def check_closed(address, family, port, payload, validator, timeout):
    """Check that no publicly accessible service responds to the probe."""
    kind, detail, data = probe_udp(address, family, port, payload, timeout)

    if kind == "unreachable":
        return "PASS", f"UDP {port} {address}: closed ({detail})"

    if kind == "response":
        if validator(data):
            return "FAIL", (
                f"UDP {port} {address}: expected inaccessible, "
                f"got valid response ({detail})"
            )
        return "INCONCLUSIVE", (
            f"UDP {port} {address}: unexpected response ({detail})"
        )

    if kind == "silence":
        return "PASS", (
            f"UDP {port} {address}: filtered/no response "
            f"within {timeout}s (not proof of closure)"
        )

    return "INCONCLUSIVE", (
        f"UDP {port} {address}: probe error: {detail}"
    )


def stun_check_payload():
    """Return (STUN Binding request, validator bound to its transaction ID)."""
    payload, transaction_id = stun_binding_request_with_id()
    return payload, lambda data, tid=transaction_id: is_valid_stun_response(data, tid)


def dns_check_payload():
    """Return (DNS A query, validator bound to the query ID)."""
    return dns_query(TARGET), is_valid_dns_response


CHECKS = [
    # (port, expected, payload builder returning (payload, validator), label)
    (3478, "OPEN", stun_check_payload, "STUN"),
    (53, "CLOSED", dns_check_payload, "DNS"),
]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", default=os.environ.get("TARGET_HOST", TARGET))
    parser.add_argument("--timeout", type=float, default=5.0)
    parser.add_argument("--families", default="ipv4,ipv6",
                        help="comma-separated subset of ipv4,ipv6")
    args = parser.parse_args()

    selected = {token.strip() for token in args.families.split(",") if token.strip()}
    unknown = selected - {"ipv4", "ipv6"}
    if unknown:
        print(f"INCONCLUSIVE: unknown IP families: {', '.join(sorted(unknown))}", file=sys.stderr)
        return 2
    families = []
    if "ipv4" in selected:
        families.append(("ipv4", socket.AF_INET))
    if "ipv6" in selected:
        families.append(("ipv6", socket.AF_INET6))
    if not families:
        print("INCONCLUSIVE: no IP families selected", file=sys.stderr)
        return 2

    results = []
    for label, family in families:
        try:
            addresses = resolve_public(args.host, family)
        except LookupError as exc:
            print(f"INCONCLUSIVE: {label}: {exc}", file=sys.stderr)
            return 2
        print(f"Public {label} addresses for {args.host}: {', '.join(addresses)}", flush=True)
        for port, expected, payload_builder, protocol in CHECKS:
            payload, validator = payload_builder()
            for address in addresses:
                if expected == "OPEN":
                    result, reason = check_open(address, family, port, payload, validator, args.timeout)
                else:
                    result, reason = check_closed(address, family, port, payload, validator, args.timeout)
                results.append(result)
                print(f"{result}: {protocol} {reason}", flush=True)

    print("\nSUMMARY", flush=True)
    for state in ("PASS", "FAIL", "INCONCLUSIVE"):
        print(f"{state}: {results.count(state)}", flush=True)
    if "FAIL" in results:
        print("OVERALL: FAIL", flush=True)
        return 1
    if "INCONCLUSIVE" in results:
        print("OVERALL: INCONCLUSIVE", flush=True)
        return 2
    print("OVERALL: PASS", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
