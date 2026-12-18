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

# Already rendered this boot (no rotation) -> nothing to do.
if [ -s "$DDNS_CONF" ] && [ "${FORCE_RENDER:-0}" != "1" ]; then
    exit 0
fi

install -d -o root -g root -m 0700 "$(dirname "$DDNS_CONF")"

tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT
umask 077

eval "$(
    "$SOPS_BIN" -d "$SECRETS_FILE" | "$YQ" -r '
        "ddns_username=" + .ddns_username,
        "ddns_password=" + .ddns_password,
        "ddns_topdomain=" + .ddns_topdomain,
        "ddns_netbird_domain=" + (.ddns_netbird_domain // "")
    '
)"

# shellcheck disable=SC2154  # validated above after eval assignment
for var in ddns_username ddns_password ddns_topdomain; do
    if [ -z "${!var:-}" ]; then
        echo "ERROR: missing key in secrets file: $var" >&2
        exit 1
    fi
done

# shellcheck disable=SC2154  # assigned dynamically via eval
printf '%s\n' \
    "ddns_username=$ddns_username" \
    "ddns_password=$ddns_password" \
    "ddns_topdomain=$ddns_topdomain" \
    "ddns_netbird_domain=$ddns_netbird_domain" \
    > "$tmp"

install -m 0600 -o root -g root "$tmp" "$DDNS_CONF"
