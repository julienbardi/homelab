#!/bin/sh
# ula-heal.sh — periodic self-heal for the router ULA identity address.
#
# The ULA (fd89:7a3b:42c0::1/64 on br0) is the stable identity address for
# the router: dnsmasq names, WireGuard DNS, and LAN services resolve to it.
# It is NOT a gateway — the default route comes from RA via link-local.
#
# dhcp6c-state flushes all global addresses on br0 on every prefix event
# and re-adds the ULA from NVRAM; services-start adds it at boot. Both
# paths can silently lose it (observed 2026-12-26/27: absent for a day
# while every check passed). This heal re-adds it if missing and logs
# loudly, so a recurrence is visible instead of silent.
#
# BusyBox-compatible. Idempotent: no-op when the ULA is present.

ULA_ADDR="$(nvram get ipv6_lan_addr)"
ULA_PLEN="$(nvram get ipv6_lan_prefix)"

# No ULA configured in NVRAM — nothing to heal.
[ -n "$ULA_ADDR" ] && [ -n "$ULA_PLEN" ] || exit 0

if ip -6 addr show dev br0 | grep -q "${ULA_ADDR}/${ULA_PLEN}"; then
    exit 0
fi

logger -t ula-heal "ULA ${ULA_ADDR}/${ULA_PLEN} missing on br0 — re-adding"
if ip -6 addr add "${ULA_ADDR}/${ULA_PLEN}" dev br0; then
    if ip -6 addr show dev br0 | grep -q "${ULA_ADDR}/${ULA_PLEN}"; then
        logger -t ula-heal "ULA ${ULA_ADDR}/${ULA_PLEN} restored on br0"
        exit 0
    fi
    logger -t ula-heal "ERROR: ULA add reported success but address not present"
else
    logger -t ula-heal "ERROR: failed to add ULA ${ULA_ADDR}/${ULA_PLEN} on br0"
fi
exit 1
