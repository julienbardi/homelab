#!/bin/sh
# dsm-cert-probe.sh — READ-ONLY DSM certificate inventory probe.
#
# Logs in, calls SYNO.Core.Certificate.Cert method=list, and prints the
# certificate inventory (id, desc, is_default, and any fingerprint/hash
# fields DSM returns). Performs NO mutating API calls: no import, no
# set, no delete, no recreate. Safe to run against production DSM.
#
# Usage: dsm-cert-probe.sh HOST USER [PASS] [CERT_DIR]
#   PASS falls back to DSM_PASS / DSM_PASSWORD / NAS_PASSWORD / PASSWORD
#   (same resolution as deploy_dsm.sh). CERT_DIR defaults to
#   /var/lib/ssl/canonical and is only used to print the expected
#   canonical fingerprint for comparison.
#
# Purpose: evidence gathering for issue #28 (duplicate Homelab-Auto-Deploy
# certificate objects). The fix must be designed from observed list
# output — in particular whether entries carry a fingerprint/hash field
# that lets a deployer match an existing object by content.

set -eu

HOST="${1:?Missing DSM hostname}"
USER="${2:?Missing DSM username}"
PASS="${3:-${DSM_PASS:-${DSM_PASSWORD:-${NAS_PASSWORD:-${PASSWORD:-${dsm_password:-${nas_password:-}}}}}}}"
if [ -z "$PASS" ]; then
    echo "❌ [dsm-probe] Missing password (DSM_PASS / DSM_PASSWORD / NAS_PASSWORD / PASSWORD)" >&2
    exit 1
fi

CERT_DIR="${4:-/var/lib/ssl/canonical}"
FULLCHAIN="${CERT_DIR}/fullchain_rsa.pem"

COOKIE_JAR=$(mktemp)
# shellcheck disable=SC2317,SC2329
cleanup() {
    rm -f "$COOKIE_JAR"
}
trap cleanup EXIT

VERBOSE="${VERBOSE:-0}"
log() {
    if [ "$VERBOSE" -ge 1 ]; then
        printf '%s\n' "$1"
    fi
}

# Expected canonical fingerprint (read-only; skip if unreadable).
EXPECTED_FP=""
if [ -r "$FULLCHAIN" ]; then
    EXPECTED_FP=$(openssl x509 -in "$FULLCHAIN" -noout -fingerprint -sha256 2>/dev/null || true)
elif [ -x /usr/local/bin/run-as-root.sh ]; then
    EXPECTED_FP=$(/usr/local/bin/run-as-root.sh sh -c "openssl x509 -in \"$FULLCHAIN\" -noout -fingerprint -sha256" 2>/dev/null || true)
fi
if [ -n "$EXPECTED_FP" ]; then
    printf 'ℹ️ [dsm-probe] Expected canonical fingerprint: %s\n' "$EXPECTED_FP"
fi

# 1. Login (same flow as deploy_dsm.sh).
log "🔐 [dsm-probe] Authenticating with DSM…"

ENC_USER=$(USER_ARG="$USER" python3 -c 'import os, urllib.parse; print(urllib.parse.quote(os.environ.get("USER_ARG", "")))')
ENC_PASS=$(PASS_ARG="$PASS" python3 -c 'import os, urllib.parse; print(urllib.parse.quote(os.environ.get("PASS_ARG", "")))')

RESP=$(
    curl \
        --connect-timeout 5 \
        --max-time 15 \
        -sk \
        -c "$COOKIE_JAR" \
        "https://${HOST}:5001/webapi/auth.cgi?api=SYNO.API.Auth&version=6&method=login&account=${ENC_USER}&passwd=${ENC_PASS}&session=core&format=cookie"
) || {
    echo "❌ [dsm-probe] DSM unavailable" >&2
    exit 1
}

SID=$(
    printf '%s' "$RESP" |
    grep -o '"sid":"[^"]*"' |
    cut -d'"' -f4 ||
    true
)

if [ -z "$SID" ]; then
    echo "❌ [dsm-probe] Authentication failed" >&2
    exit 1
fi

log "🟢 [dsm-probe] Authenticated (SID acquired)"

# 2. List certificates (read-only).
log "📋 [dsm-probe] Listing certificates…"

LIST_RESP=$(
    curl -sk -b "$COOKIE_JAR" \
        "https://${HOST}:5001/webapi/entry.cgi?api=SYNO.Core.Certificate.Cert&version=1&method=list&_sid=${SID}"
)

printf '%s\n' "$LIST_RESP" > /tmp/dsm-cert-list.json
printf 'ℹ️ [dsm-probe] Raw list response saved to /tmp/dsm-cert-list.json\n'

# 3. Summarize: one line per certificate object.
python3 - <<'PY' /tmp/dsm-cert-list.json
import json, sys

try:
    data = json.load(open(sys.argv[1]))
except Exception as exc:
    print(f"❌ [dsm-probe] Could not parse list response: {exc}")
    sys.exit(1)

if not data.get("success"):
    print(f"❌ [dsm-probe] list call failed: {data.get('error')}")
    sys.exit(1)

certs = data.get("data", {}).get("certs", [])
print(f"ℹ️ [dsm-probe] Certificate objects: {len(certs)}")
for c in certs:
    # Print every field DSM returned, so unknown fields (fingerprint,
    # hash, modulus, ...) are visible for fix design.
    print("  - " + json.dumps(c, sort_keys=True))
PY

# 4. Count Homelab-Auto-Deploy duplicates.
COUNT=$(python3 -c '
import json
d = json.load(open("/tmp/dsm-cert-list.json"))
print(sum(1 for c in d.get("data", {}).get("certs", []) if c.get("desc") == "Homelab-Auto-Deploy"))
')
printf 'ℹ️ [dsm-probe] Homelab-Auto-Deploy objects: %s\n' "$COUNT"
exit 0
