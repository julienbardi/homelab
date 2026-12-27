#!/bin/bash
# ============================================================================
# homelab-render-ddns-runtime.sh
#
# CONTRACT
# - Renders the RAM-only DDNS credential file consumed by
#   homelab-infomaniak-ddns.sh (root-owned, 0600, tmpfs).
# - Idempotent: skips re-decryption if the file already exists, unless
#   FORCE_RENDER=1 (used by `make ddns-runtime` and secret rotation).
# - Self-heals after boot when invoked as ExecStartPre by the DDNS service
#   (/run is wiped at boot).
# - Does NOT log, echo, or expose decrypted values.
# ============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC2034
SCRIPT_NAME="homelab-render-ddns-runtime"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/common.sh"

SOPS_BIN="${SOPS_BIN:-/usr/local/bin/sops}"
YQ="${YQ:-/usr/local/bin/yq}"
# Canonical AGE key (contracts.md: Contract for the AGE key). Default it
# here so decryption works when invoked directly (systemd ExecStartPre,
# manual run) without relying on the operator's login-shell environment;
# an explicit SOPS_AGE_KEY_FILE still wins.
SOPS_AGE_KEY_FILE="${SOPS_AGE_KEY_FILE:-/etc/sops/keys/age.key}"
export SOPS_AGE_KEY_FILE
SECRETS_FILE="${SECRETS_FILE:-${HOMELAB_ROOT}/secrets.enc.yaml}"
DDNS_CONF="${DDNS_CONF:-/run/homelab/ddns/ddns.conf}"

for bin in "$SOPS_BIN" "$YQ"; do
    if [ ! -x "$bin" ]; then
        echo "ERROR: required binary not found or not executable: $bin" >&2
        echo "Hint: run 'make install-pkg-sops' / 'make deps'" >&2
        exit 1
    fi
done

if [ ! -r "$SECRETS_FILE" ]; then
    echo "ERROR: secrets file unreadable: $SECRETS_FILE" >&2
    exit 1
fi

# Already rendered this boot (no rotation) -> nothing to do — but only if
# the conf carries the full current key set. A conf produced by an older
# renderer (e.g. without ddns_netbird_domain or infomaniak_api_token)
# must be re-rendered.
if [ -s "$DDNS_CONF" ] && [ "${FORCE_RENDER:-0}" != "1" ]; then
    if grep -q '^ddns_netbird_domain=' "$DDNS_CONF" && grep -q '^infomaniak_api_token=' "$DDNS_CONF"; then
        exit 0
    fi
    echo "INFO: $DDNS_CONF lacks a current key; re-rendering" >&2
fi

install -d -o root -g root -m 0700 "$(dirname "$DDNS_CONF")"

tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT
umask 077

# Strict, no-eval extraction: yq output is parsed line-by-line, split on the
# first '=', filtered against a fixed allowlist, and values must match a
# strict pattern. A tampered secrets file cannot inject shell code here.
declare -a rendered_keys=()
declare -A rendered_vals=()

"$SOPS_BIN" -d "$SECRETS_FILE" | "$YQ" -r '
    "ddns_username=" + .ddns_username,
    "ddns_password=" + .ddns_password,
    "ddns_topdomain=" + .ddns_topdomain,
    "ddns_netbird_domain=" + (.ddns_netbird_domain // ""),
    "infomaniak_api_token=" + (.infomaniak_api_token // "")
' | while IFS= read -r line; do
    key="${line%%=*}"
    value="${line#*=}"
    case "$key" in
        ddns_username|ddns_password|ddns_topdomain|ddns_netbird_domain|infomaniak_api_token) ;;
        *) echo "ERROR: unexpected key from secrets file: $key" >&2; exit 1 ;;
    esac
    case "$value" in
        *[!-.A-Za-z0-9@_]*)
            echo "ERROR: rejecting unsafe value for $key" >&2
            exit 1
            ;;
    esac
    printf '%s=%s\n' "$key" "$value"
done > "$tmp"

while IFS= read -r line; do
    key="${line%%=*}"
    value="${line#*=}"
    case " ${rendered_keys[*]:-} " in
        *" $key "*) echo "ERROR: duplicate key in secrets file: $key" >&2; exit 1 ;;
    esac
    rendered_keys+=("$key")
    rendered_vals["$key"]="$value"
done < "$tmp"

for var in ddns_username ddns_password ddns_topdomain; do
    if [ -z "${rendered_vals[$var]:-}" ]; then
        echo "ERROR: missing key in secrets file: $var" >&2
        exit 1
    fi
done

install -m 0600 -o root -g root "$tmp" "$DDNS_CONF"
