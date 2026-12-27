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
#   (first inet6 2... scope global). They are updated via the
#   Infomaniak REST API (PUT/POST /2/zones/<zone>/records) when
#   infomaniak_api_token is present in ddns.conf: nic/update ignores
#   myip6= from this host (no IPv6 egress; endpoint replies
#   "nochg <IPv4>"), so the AAAA record never moved. The API path
#   updates the first matching record and deletes any duplicates,
#   so the zone converges to exactly one record per name. Without
#   a token the legacy nic/update path is used as a fallback.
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

# Optional keys: may be absent in confs rendered by older renderers.
DDNS_NETBIRD_DOMAIN=""
INFOMANIAK_API_TOKEN=""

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
        ddns_username=*|ddns_password=*|ddns_topdomain=*|ddns_netbird_domain=*|infomaniak_api_token=*)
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
                infomaniak_api_token) INFOMANIAK_API_TOKEN="$value" ;;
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

# dns_single <fqdn> <family> <ip>
# Succeeds only if the authoritative server returns exactly one
# answer for <fqdn> <family> and it equals <ip>. A duplicate or
# stale record alongside the correct one is a failure, not success
# (observed 2026-12-27: a duplicate AAAA made head -n1 verification
# pass/fail depending on answer order).
dns_single() {
    case "$2" in
        A)    answers="$(dig +short A "$1" @"$AUTH_NS")" ;;
        AAAA) answers="$(dig +short AAAA "$1" @"$AUTH_NS")" ;;
        *) return 1 ;;
    esac
    [ "$(printf '%s\n' "$answers" | grep -c .)" -eq 1 ] && [ "$3" = "$answers" ]
}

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

    if dns_single "$fqdn" "$family" "$current_ip"; then
        log "DNS already correct: $fqdn $family $current_ip"
        return 0
    fi

    case "$family" in
        A)    published="$(dig +short A "$fqdn" @"$AUTH_NS" | head -n1)" ;;
        AAAA) published="$(dig +short AAAA "$fqdn" @"$AUTH_NS" | head -n1)" ;;
    esac

    log "DNS mismatch: $fqdn $family DNS=${published:-<none>} HOST=$current_ip"

    # AAAA goes through the Infomaniak REST API when a token is
    # available: nic/update ignores myip6= from this host (no IPv6
    # egress; the endpoint replies "nochg <IPv4>"), so the AAAA record
    # never moved. A records keep using nic/update, which works.
    if [ "$family" = "AAAA" ] && [ -n "$INFOMANIAK_API_TOKEN" ]; then
        update_record_api "$fqdn" "$family" "$current_ip" || return 1
    else
        update_record_nic "$fqdn" "$family" "$current_ip" || return 1
    fi
}

# update_record_nic <fqdn> <family> <current_ip>
# Legacy nic/update path (A records, and AAAA fallback without a token).
update_record_nic() {
    fqdn="$1"
    family="$2"
    current_ip="$3"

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
            if dns_single "$fqdn" "$family" "$current_ip"; then
                log "SUCCESS: $fqdn $family -> $current_ip ($status)"
            else
                case "$family" in
                    A)    published="$(dig +short A "$fqdn" @"$AUTH_NS" | head -n1)" ;;
                    AAAA) published="$(dig +short AAAA "$fqdn" @"$AUTH_NS" | head -n1)" ;;
                esac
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

# update_record_api <fqdn> <family> <current_ip>
# Infomaniak REST API path for AAAA records. The zone is the top
# domain; records are identified by "source" ("." for the apex, the
# relative label for subdomains) and written with "name" "" for the
# apex. Updates the existing record by id, or creates it if absent.
# Success is verified against the authoritative server, as with
# nic/update — an HTTP 2xx alone is not trusted.
update_record_api() {
    fqdn="$1"
    family="$2"
    current_ip="$3"

    # The API identifies records by "source": "." for the apex and
    # the relative label for subdomains (verified against the live
    # zone 2026-12-27). The write body uses the same convention:
    # "" for the apex, the relative label for subdomains. ("@" and
    # the FQDN are accepted by the API but stored nameless and never
    # published — observed 2026-12-27.)
    case "$fqdn" in
        "$DDNS_TOPDOMAIN") rec_source="."; rec_name="" ;;
        *."$DDNS_TOPDOMAIN") rec_source="${fqdn%."$DDNS_TOPDOMAIN"}"; rec_name="$rec_source" ;;
        *)
            log "ERROR: $fqdn is not under $DDNS_TOPDOMAIN; cannot use API path"
            return 1
            ;;
    esac

    api_base="https://api.infomaniak.com/2/zones/$DDNS_TOPDOMAIN/records"

    # Find the existing record id (and its TTL, preserved on update).
    # jq is a declared prerequisite (mk/config.mk). The response shape
    # is not assumed: search recursively for any object carrying the
    # matching type/source, so a wrapped or flat envelope both work.
    # The listing carries no "name" field, so matching on it can
    # never succeed; "source" is the authoritative key.
    listing="$(
        curl -fsS \
            -H "Authorization: Bearer $INFOMANIAK_API_TOKEN" \
            "$api_base?per_page=100"
    )" || {
        log "ERROR: Infomaniak API list failed for $fqdn $family"
        return 1
    }

    # shellcheck disable=SC2016 # $t/$s are jq --arg variables, not shell expansions
    match_filter='[.. | objects | select(.type == $t and (.source // "" | sub("\\.$"; "")) == ($s | sub("\\.$"; "")))]'
    rec_ids="$(
        printf '%s' "$listing" | jq -r --arg t "$family" --arg s "$rec_source" \
            "$match_filter | .[].id // empty"
    )"
    rec_ttl="$(
        printf '%s' "$listing" | jq -r --arg t "$family" --arg s "$rec_source" \
            "$match_filter | first | .ttl // 60"
    )"

    body="$(printf '{"type":"%s","name":"%s","target":"%s","ttl":%s}' \
        "$family" "$rec_name" "$current_ip" "$rec_ttl")"

    if [ -n "$rec_ids" ]; then
        # Update the first matching record; delete any duplicates so
        # the zone converges to exactly one record for this name.
        rec_id="$(printf '%s\n' "$rec_ids" | head -n1)"
        curl -fsS -X PUT \
            -H "Authorization: Bearer $INFOMANIAK_API_TOKEN" \
            -H "Content-Type: application/json" \
            -d "$body" \
            "$api_base/$rec_id" >/dev/null || {
            log "ERROR: Infomaniak API update failed for $fqdn $family (id=$rec_id)"
            return 1
        }
        printf '%s\n' "$rec_ids" | tail -n +2 | while IFS= read -r dup_id; do
            [ -n "$dup_id" ] || continue
            curl -fsS -X DELETE \
                -H "Authorization: Bearer $INFOMANIAK_API_TOKEN" \
                "$api_base/$dup_id" >/dev/null || {
                log "ERROR: Infomaniak API delete of duplicate $fqdn $family record failed (id=$dup_id)"
                exit 1
            }
        done || return 1
    else
        curl -fsS -X POST \
            -H "Authorization: Bearer $INFOMANIAK_API_TOKEN" \
            -H "Content-Type: application/json" \
            -d "$body" \
            "$api_base" >/dev/null || {
            log "ERROR: Infomaniak API create failed for $fqdn $family"
            return 1
        }
    fi

    if dns_single "$fqdn" "$family" "$current_ip"; then
        log "SUCCESS: $fqdn $family -> $current_ip (api)"
    else
        published="$(dig +short AAAA "$fqdn" @"$AUTH_NS" | head -n1)"
        log "ERROR: Infomaniak API update reported success but authoritative DNS still serves ${published:-<none>} for $fqdn $family (expected $current_ip)"
        return 1
    fi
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