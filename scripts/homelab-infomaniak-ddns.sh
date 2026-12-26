#!/bin/sh
# ============================================================================
# homelab-infomaniak-ddns.sh
#
# CONTRACT
# - Sole authority for public DynDNS records at Infomaniak, run ONLY
#   on the PVE host (homelab-infomaniak-ddns.timer). DDNS was moved
#   from the router to PVE, so PVE publishes BOTH families; the router
#   does NOT participate in DDNS (its ddns-start was retired).
# - AAAA records for ddns_topdomain and ddns_netbird_domain are
#   published from the PVE host's own global IPv6 address on vmbr0
#   (first inet6 2... scope global).
# - A records for the same names are published from PVE's egress
#   probe (icanhazip.com): all v4 egress traverses the router
#   masquerade, so the probed address equals the WAN IP the router
#   used to publish.
# - Names that resolve to a CNAME are skipped (managed manually as
#   aliases, e.g. netbird -> apex); the updater must never touch them.
# - Idempotent: verifies authoritative DNS before updating, and again
#   after any good/nochg reply. A "nochg" reply while the authoritative
#   zone still disagrees is a failure, never a success.
# ============================================================================

set -eu

DDNS_CONF="/run/homelab/ddns/ddns.conf"

# Optional key: may be absent in confs rendered by older renderers.
DDNS_NETBIRD_DOMAIN=""

STATE_DIR="/var/lib/homelab"
STATE_FILE="${STATE_DIR}/ddns-ipv6.last"

IFACE="vmbr0"

mkdir -p "$STATE_DIR"

log() {
    printf '%s %s\n' "$(date -Iseconds)" "$*"
}

# ---------------------------------------------------------------------------
# Load runtime credentials (strict keyed parse — never blind-source the file,
# so a tampered ddns.conf cannot inject code into this process)
# ---------------------------------------------------------------------------

if [ ! -r "$DDNS_CONF" ]; then
    log "ERROR: missing DDNS runtime file: $DDNS_CONF"
    exit 1
fi

while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
        ddns_username=*|ddns_password=*|ddns_topdomain=*|ddns_netbird_domain=*)
            key="${line%%=*}"
            value="${line#*=}"
            case "$value" in
                # allow alnum, @, _, ., - (hyphen first: literal, no range)
                *[!-.A-Za-z0-9@_]*)
                    log "ERROR: rejecting unsafe value for $key"
                    exit 1
                    ;;
            esac
            case "$key" in
                ddns_username)   DDNS_USERNAME="$value" ;;
                ddns_password)   DDNS_PASSWORD="$value" ;;
                ddns_topdomain)  DDNS_TOPDOMAIN="$value" ;;
                ddns_netbird_domain) DDNS_NETBIRD_DOMAIN="$value" ;;
            esac
            ;;
        '') ;;
        '#'*) ;;
        *)
            log "ERROR: unexpected line in $DDNS_CONF"
            exit 1
            ;;
    esac
done < "$DDNS_CONF"

: "${DDNS_USERNAME:?missing ddns_username}"
: "${DDNS_PASSWORD:?missing ddns_password}"
: "${DDNS_TOPDOMAIN:?missing ddns_topdomain}"

# ---------------------------------------------------------------------------
# Discover current public addresses
# ---------------------------------------------------------------------------

# IPv6: this host's own global address on vmbr0 (first inet6 2...
# scope global). IPv4: egress probe from PVE — all v4 egress
# traverses the router masquerade, so the probed address equals
# the WAN IP the router used to publish.
CURRENT_IPV6="$(
    ip -6 addr show dev "$IFACE" scope global \
    | awk '/inet6 2/ {print $2}' \
    | cut -d/ -f1 \
    | head -n1
)"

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
    dig +short NS "$DDNS_TOPDOMAIN" \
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

    # Never fight an alias: a CNAME means the name is deliberately managed
    # as a pointer (e.g. netbird -> apex). Skip it without error.
    if [ -n "$(dig +short CNAME "$fqdn" @"$AUTH_NS")" ]; then
        log "SKIP: $fqdn is a CNAME (alias managed manually)"
        return 0
    fi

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
            -u "${DDNS_USERNAME}:${DDNS_PASSWORD}" \
            "https://infomaniak.com/nic/update?hostname=${fqdn}&${param}"
    )"

    status="$(printf '%s\n' "$response" | awk '{print $1}')"
    case "$status" in
        good|nochg)
            # The nic/update endpoint can answer "nochg" (no change needed)
            # while the authoritative zone still serves a different address
            # (observed 2026-12-26: AAAA stuck on a stale EUI-64 address
            # despite repeated "nochg" replies). Trust only the zone:
            # re-query the authoritative server and require agreement.
            case "$family" in
                A)    published="$(dig +short A "$fqdn" @"$AUTH_NS" | head -n1)" ;;
                AAAA) published="$(dig +short AAAA "$fqdn" @"$AUTH_NS" | head -n1)" ;;
            esac
            if [ "$current_ip" = "$published" ]; then
                log "SUCCESS: $fqdn $family -> $current_ip ($status)"
            else
                log "ERROR: DynDNS update reported $status but authoritative DNS still serves ${published:-<none>} for $fqdn $family (expected $current_ip)"
                # Log the full reply (status + the address the server
                # believes is current) — it contains no secrets and is
                # the only evidence of what the endpoint thinks it did.
                log "RESPONSE=$response"
                return 1
            fi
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
    update_record "$DDNS_TOPDOMAIN" A "$CURRENT_IPV4" || overall=1
fi
if [ -n "$CURRENT_IPV6" ]; then
    update_record "$DDNS_TOPDOMAIN" AAAA "$CURRENT_IPV6" || overall=1
fi

# NetBird subdomain: A (IPv4) + AAAA (IPv6). Public AAAA is only used by
# off-LAN peers; LAN clients are pinned to the NAS by router split-DNS.
# If the name has been converted to a CNAME manually, it is skipped.
if [ -n "$DDNS_NETBIRD_DOMAIN" ]; then
    if [ -n "$CURRENT_IPV4" ]; then
        update_record "$DDNS_NETBIRD_DOMAIN" A "$CURRENT_IPV4" || overall=1
    fi
    if [ -n "$CURRENT_IPV6" ]; then
        update_record "$DDNS_NETBIRD_DOMAIN" AAAA "$CURRENT_IPV6" || overall=1
    fi
fi

if [ "$overall" -eq 0 ]; then
    printf '%s %s\n' "$(date -Iseconds)" "$CURRENT_IPV4|$CURRENT_IPV6" > "$STATE_FILE"
    exit 0
fi
exit 1