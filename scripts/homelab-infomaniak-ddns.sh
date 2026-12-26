#!/bin/sh
# ============================================================================
# homelab-infomaniak-ddns.sh
#
# CONTRACT
# - Sole authority for public DynDNS records at Infomaniak, run ONLY
#   on the PVE host (homelab-infomaniak-ddns.timer). The router does
#   NOT participate in DDNS; its ddns-start was retired.
# - IPv6 ONLY: AAAA records for ddns_topdomain and ddns_netbird_domain,
#   published from the PVE host's own global IPv6 address on vmbr0
#   (first inet6 2... scope global). No IPv4 discovery, no egress
#   probing, no A-record updates: the public IPv4 address is not
#   owned by this host and must never be published from here.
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

# PVE-only, IPv6-only: the address published is this host's own
# global IPv6 address on vmbr0 (first inet6 2... scope global).
# No egress probing: the address must come from the local interface,
# never from an external echo service.
CURRENT_IPV6="$(
    ip -6 addr show dev "$IFACE" scope global \
    | awk '/inet6 2/ {print $2}' \
    | cut -d/ -f1 \
    | head -n1
)"

if [ -z "$CURRENT_IPV6" ]; then
    log "ERROR: no global IPv6 address (inet6 2...) on $IFACE"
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

# update_record <fqdn> <current_ipv6> — AAAA only.
update_record() {
    fqdn="$1"
    current_ip="$2"

    # Never fight an alias: a CNAME means the name is deliberately managed
    # as a pointer (e.g. netbird -> apex). Skip it without error.
    if [ -n "$(dig +short CNAME "$fqdn" @"$AUTH_NS")" ]; then
        log "SKIP: $fqdn is a CNAME (alias managed manually)"
        return 0
    fi

    published="$(dig +short AAAA "$fqdn" @"$AUTH_NS" | head -n1)"

    if [ "$current_ip" = "$published" ]; then
        log "DNS already correct: $fqdn AAAA $current_ip"
        return 0
    fi

    log "DNS mismatch: $fqdn AAAA DNS=${published:-<none>} HOST=$current_ip"

    response="$(
        curl -fsS \
            -u "${DDNS_USERNAME}:${DDNS_PASSWORD}" \
            "https://infomaniak.com/nic/update?hostname=${fqdn}&myip6=${current_ip}"
    )"

    status="$(printf '%s\n' "$response" | awk '{print $1}')"
    case "$status" in
        good|nochg)
            # The nic/update endpoint can answer "nochg" (no change needed)
            # while the authoritative zone still serves a different address
            # (observed 2026-12-26: AAAA stuck on a stale EUI-64 address
            # despite repeated "nochg" replies). Trust only the zone:
            # re-query the authoritative server and require agreement.
            published="$(dig +short AAAA "$fqdn" @"$AUTH_NS" | head -n1)"
            if [ "$current_ip" = "$published" ]; then
                log "SUCCESS: $fqdn AAAA -> $current_ip ($status)"
            else
                log "ERROR: DynDNS update reported $status but authoritative DNS still serves ${published:-<none>} for $fqdn AAAA (expected $current_ip)"
                return 1
            fi
            ;;
        *)
            log "ERROR: DynDNS update failed for $fqdn AAAA"
            log "RESPONSE=$response"
            return 1
            ;;
    esac
}

overall=0

# Main domain: AAAA only (IPv6 from this PVE host).
update_record "$DDNS_TOPDOMAIN" "$CURRENT_IPV6" || overall=1

# NetBird subdomain: AAAA only. Public AAAA is only used by off-LAN
# peers; LAN clients are pinned to the NAS by router split-DNS.
# If the name has been converted to a CNAME manually, it is skipped.
if [ -n "$DDNS_NETBIRD_DOMAIN" ]; then
    update_record "$DDNS_NETBIRD_DOMAIN" "$CURRENT_IPV6" || overall=1
fi

if [ "$overall" -eq 0 ]; then
    printf '%s %s\n' "$(date -Iseconds)" "$CURRENT_IPV6" > "$STATE_FILE"
    exit 0
fi
exit 1