#!/usr/bin/env bash
# wg-drift-verify.sh — read-only WireGuard runtime drift verification.
#
# Compares live kernel state (`wg show all dump`) against compiled intent
# (wireguard/output/peer-map.tsv, joined with input/clients.tsv and
# input/wg-interfaces.tsv) and reports drift without modifying anything.
#
# Contract: Drift-aware verification & remediation (contracts.md) —
# verification targets MUST be side-effect free, MUST check existence and
# divergence, MUST fail loudly with an actionable remediation command,
# and MUST NOT silently remediate.
#
# Expected server-side peer AllowedIPs mirror wg-generate-configs.sh
# (ROUTER_ALLOWEDIPS): "<ipv4>/32, <ipv6>/128", plus LAN_NET/LAN6_NET
# for the last Windows full-tunnel peer per interface (the kernel
# cryptokey routing table allows only one owner per prefix).
# peer-map.tsv alone cannot express that (no os column), so the
# join with clients.tsv is required.
#
# Required env: WG_ROOT, LAN_NET, LAN6_NET
# Optional env: WG_BIN (default: wg)
#
# Exit 0: runtime matches compiled intent.
# Exit 1: drift found (findings printed, one per line, sorted).
# Exit 2: verification could not run (missing intent artifact, wg
#         unavailable, malformed input) — distinct from drift so an
#         incident responder can tell "broken check" from "broken state".
set -euo pipefail

WG_BIN="${WG_BIN:-wg}"

: "${WG_ROOT:?WG_ROOT is required}"
: "${REVOKED_PUBKEYS:?REVOKED_PUBKEYS is required}"
: "${LAN_NET:?LAN_NET is required}"
: "${LAN6_NET:?LAN6_NET is required}"

PEER_MAP="$WG_ROOT/output/peer-map.tsv"
CLIENTS_TSV="$WG_ROOT/input/clients.tsv"
IFACES_TSV="$WG_ROOT/input/wg-interfaces.tsv"
REVOCATION_LIST="$REVOKED_PUBKEYS"

for f in "$PEER_MAP" "$CLIENTS_TSV" "$IFACES_TSV"; do
    [[ -f "$f" ]] || { echo "❌ Cannot verify: intent artifact missing: $f" >&2; exit 2; }
done
command -v "$WG_BIN" >/dev/null 2>&1 \
    || { echo "❌ Cannot verify: '$WG_BIN' not found" >&2; exit 2; }

# --- Load interface intent: host per iface ----------------------------------
declare -A IF_HOST
while IFS=$'\t' read -r iface host _port _mtu _v4 _v6 _enabled _rest; do
    iface="$(printf '%s' "${iface:-}" | xargs)"
    [[ -z "$iface" || "${iface,,}" == "iface" || "$iface" == \#* ]] && continue
    IF_HOST["$iface"]="${host:-}"
done < "$IFACES_TSV"

# --- Load client intent: os per peer name (mode comes from peer-map.tsv) -----
declare -A CLIENT_OS LAN_OWNER
while IFS=$'\t' read -r name os iface mode _lan _enabled _rest; do
    name="$(printf '%s' "${name:-}" | xargs)"
    [[ -z "$name" || "${name,,}" == "name" || "$name" == \#* ]] && continue
    CLIENT_OS["$name"]="${os:-}"
    [[ "$os" == "windows" && "$mode" == "full" ]] && LAN_OWNER["$iface"]="$name"
done < "$CLIENTS_TSV"

# --- Expected runtime state from peer-map.tsv -------------------------------
declare -A EXP_IFACE EXP_ALLOWEDIPS
while IFS=$'\t' read -r pub name iface ipv4 ipv6 access _lan _rest; do
    [[ -z "${pub:-}" || "${pub,,}" == "pubkey" || "$pub" == \#* ]] && continue
    [[ -n "${name:-}" && -n "${iface:-}" && -n "${ipv4:-}" && -n "${ipv6:-}" ]] \
        || { echo "❌ Cannot verify: malformed peer-map.tsv row for '${name:-?}'" >&2; exit 2; }
    EXP_IFACE["$pub"]="$iface"
    allowed="$ipv4/32, $ipv6/128"
    if [[ "${CLIENT_OS[$name]:-}" == "windows" && "${access:-}" == "full" \
          && "${LAN_OWNER[$iface]:-}" == "$name" ]]; then
        allowed="$allowed, $LAN_NET, $LAN6_NET"
    fi
    EXP_ALLOWEDIPS["$pub"]="$allowed"
done < "$PEER_MAP"

# --- Live runtime state ------------------------------------------------------
# Capture first: a process-substitution failure would not propagate
# through the parse loop and could be misreported as "converged".
DUMP="$("$WG_BIN" show all dump)" || {
    echo "❌ Cannot verify: '$WG_BIN show all dump' failed" >&2; exit 2;
}
declare -A RUN_IFACE RUN_ALLOWEDIPS
# wg show dump is tab-separated; AllowedIPs contains a space, so the
# tab IFS is required to keep it in one field.
while IFS=$'\t' read -r iface pub _psk _endpoint allowed _rest; do
    [[ -z "${iface:-}" || -z "${pub:-}" ]] && continue
    # Interface header lines have exactly 5 fields (last is fwmark, e.g.
    # "off"); peer lines carry handshake/counter columns (NF >= 6).
    # Field-count check is required: the 5th header field is not "(none)".
    [[ -n "${_rest:-}" ]] || continue
    # Only interfaces declared in wg-interfaces.tsv are in scope; other
    # kernel interfaces (e.g. NetBird's wt0) are not WireGuard intent.
    [[ -n "${IF_HOST[$iface]:-}" ]] || continue
    RUN_IFACE["$pub"]="$iface"
    RUN_ALLOWEDIPS["$pub"]="$allowed"
done <<< "$DUMP"

# --- Compare -----------------------------------------------------------------
# Normalize AllowedIPs before comparing: the kernel renders IPv6 without
# zero-padding and without spaces after commas, while intent uses the
# padded, spaced form. Compare sets of canonical CIDRs instead of strings.
norm_allowedips() {
    printf '%s' "$1" | tr ',' '\n' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' \
        | awk -F/ 'function hexval(s,   v,i,c) { v=0; for (i=1;i<=length(s);i++) { c=index("0123456789abcdef", substr(tolower(s),i,1)); if (c==0) return -1; v=v*16+c-1 } return v } { if ($1 ~ ":") { n=split($1, h, ":"); out=""; for (i=1;i<=n;i++) { if (h[i]=="") out=out ":"; else out=out sprintf("%04x", hexval(h[i])) ":" } sub(/:$/, "", out); print out "/" $2 } else print $0 }' \
        | sort | tr '\n' ' ' | sed 's/ *$//'
}
FINDINGS=()
for pub in "${!EXP_IFACE[@]}"; do
    if [[ -z "${RUN_IFACE[$pub]:-}" ]]; then
        FINDINGS+=("missing-peer pubkey=$pub iface=${EXP_IFACE[$pub]}")
    elif [[ "${RUN_IFACE[$pub]}" != "${EXP_IFACE[$pub]}" ]]; then
        FINDINGS+=("wrong-interface pubkey=$pub expected=${EXP_IFACE[$pub]} actual=${RUN_IFACE[$pub]}")
    elif [[ "$(norm_allowedips "${RUN_ALLOWEDIPS[$pub]:-}")" != "$(norm_allowedips "${EXP_ALLOWEDIPS[$pub]}")" ]]; then
        FINDINGS+=("allowedips-mismatch pubkey=$pub expected='${EXP_ALLOWEDIPS[$pub]}' actual='${RUN_ALLOWEDIPS[$pub]:-}'")
    fi
done
for pub in "${!RUN_IFACE[@]}"; do
    [[ -n "${EXP_IFACE[$pub]:-}" ]] && continue
    FINDINGS+=("extra-peer pubkey=$pub iface=${RUN_IFACE[$pub]}")
done

# Revoked keys must never be present in the live runtime, even if a stale
# peer-map.tsv still lists them (generate refuses them; runtime may lag).
if [[ -f "$REVOCATION_LIST" ]]; then
    while read -r fp _rest; do
        [[ -z "${fp:-}" || "$fp" == \#* ]] && continue
        for pub in "${!RUN_IFACE[@]}"; do
            if [[ "$(printf '%s' "$pub" | sha256sum | cut -c1-16)" == "$fp" ]]; then
                FINDINGS+=("revoked-peer-live pubkey=$pub iface=${RUN_IFACE[$pub]}")
            fi
        done
    done < "$REVOCATION_LIST"
fi

if [[ ${#FINDINGS[@]} -eq 0 ]]; then
    echo "♻️ WireGuard runtime matches compiled intent (${#EXP_IFACE[@]} peer(s) in peer-map.tsv)"
    exit 0
fi

printf '%s\n' "${FINDINGS[@]}" | sort | sed 's/^/❌ /'
echo "➡️ Fix with: sudo make wg-generate && deploy (or sudo make wg-converge-runtime)"
exit 1
