#!/bin/sh
# ============================================================================
# homelab-infomaniak-ddns.sh
#
# CONTRACT
# - Sole authority for public DynDNS records at Infomaniak
#   - A    (IPv4)  for ddns_topdomain and ddns_netbird_domain
#   - AAAA (IPv6)  for ddns_topdomain only
# - The router does NOT participate in DDNS; its ddns-start was retired.
# - IPv4 is discovered via egress probing (identical NAT path as the router,
#   so the address published equals the WAN IP the router holds).
# - IPv6 is the actual global address assigned to vmbr0.
# - Idempotent: verifies authoritative DNS before updating.
# ============================================================================

set -eu

DDNS_CONF="/run/homelab/ddns/ddns.conf"

STATE_DIR="/var/lib/homelab"
STATE_FILE="${STATE_DIR}/ddns-ipv6.last"

IFACE="vmbr0"

mkdir -p "$STATE_DIR"

log() {
    printf '%s %s\n' "$(date -Iseconds)" "$*"
}

# ---------------------------------------------------------------------------
# Load runtime credentials
# ---------------------------------------------------------------------------

if [ ! -r "$DDNS_CONF" ]; then
    log "ERROR: missing DDNS runtime file: $DDNS_CONF"
    exit 1
fi

# shellcheck disable=SC1090
. "$DDNS_CONF"

: "${ddns_username:?missing ddns_username}"
: "${ddns_password:?missing ddns_password}"
: "${ddns_topdomain:?missing ddns_topdomain}"

# ---------------------------------------------------------------------------
# Discover current public addresses
# ---------------------------------------------------------------------------

CURRENT_IPV6="$(
    ip -6 addr show dev "$IFACE" scope global \
    | awk '/inet6 2/ {print $2}' \
    | cut -d/ -f1 \
    | head -n1
)"

# Public IPv4 == egress NAT address; identical to the router WAN IP by
# construction (all v4 egress traverses the router masquerade).
CURRENT_IPV4="$(
    curl -4 -fsS --max-time 15 https://icanhazip.com 2>/dev/null | tr -d '\n' || true
)"

if [ -z "$CURRENT_IPV6" ] && [ -z "$CURRENT_IPV4" ]; then
    log "ERROR: neither global IPv6 nor public IPv4 discoverable"
    exit 1
fi

# ---------------------------------------------------------------------------
# Verify published DNS state
# ---------------------------------------------------------------------------

AUTH_NS="$(
    dig +short NS "$ddns_topdomain" \
    | sort \
    | head -n1 \
    | sed 's/\.$//'
)"

if [ -z "$AUTH_NS" ]; then
    log "ERROR: unable to discover authoritative nameserver"
    exit 1
fi

# update_record <fqdn> <family> <current_ip>
update_record() {
    fqdn="$1"
    family="$2"
    current_ip="$3"

    case "$family" in
        A)    published="$(dig +short A "$fqdn" @"$AUTH_NS" | head -n1)" ;;
        AAAA) published="$(dig +short AAAA "$fqdn" @"$AUTH_NS" | head -n1)" ;;
    esac

    if [ "$current_ip" = "$published" ]; then
        log "DNS already correct: $fqdn $family $current_ip"
        return 0
    fi

    log "DNS mismatch: $fqdn $family DNS=${published:-<none>} HOST=$current_ip"

    param="myip6=$current_ip"
    [ "$family" = "A" ] && param="myip=$current_ip"

    response="$(
        curl -fsS \
            -u "${ddns_username}:${ddns_password}" \
            "https://infomaniak.com/nic/update?hostname=${fqdn}&${param}"
    )"

    status="$(printf '%s\n' "$response" | awk '{print $1}')"
    case "$status" in
        good|nochg)
            log "SUCCESS: $fqdn $family -> $current_ip ($status)"
            ;;
        *)
            log "ERROR: DynDNS update failed for $fqdn $family"
            log "RESPONSE=$response"
            return 1
            ;;
    esac
}

overall=0

# Main domain: A (IPv4) + AAAA (IPv6)
if [ -n "$CURRENT_IPV4" ]; then
    update_record "$ddns_topdomain" A "$CURRENT_IPV4" || overall=1
fi
if [ -n "$CURRENT_IPV6" ]; then
    update_record "$ddns_topdomain" AAAA "$CURRENT_IPV6" || overall=1
fi

# NetBird subdomain: A only (IPv4)
if [ -n "$ddns_netbird_domain" ] && [ -n "$CURRENT_IPV4" ]; then
    update_record "$ddns_netbird_domain" A "$CURRENT_IPV4" || overall=1
fi

if [ "$overall" -eq 0 ]; then
    printf '%s %s\n' "$(date -Iseconds)" "$CURRENT_IPV4|$CURRENT_IPV6" > "$STATE_FILE"
    exit 0
fi
exit 1