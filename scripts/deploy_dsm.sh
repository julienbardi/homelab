#!/bin/sh
# deploy_dsm.sh
# Idempotent DSM certificate deployment via WebAPI

set -eu

HOST="${1:?Missing DSM hostname}"
USER="${2:?Missing DSM username}"
PASS="${DSM_PASS:-${DSM_PASSWORD:-${NAS_PASSWORD:-${PASSWORD:-${dsm_password:-${nas_password:-}}}}}}"
if [ -z "$PASS" ]; then
    echo "❌ [dsm] Missing password. Available environment variables:" >&2
    env | grep -iE 'dsm|nas|pass' >&2 || true
    exit 1
fi

CERT_DIR="${4:-/var/lib/ssl/canonical}"

FULLCHAIN="${CERT_DIR}/fullchain_rsa.pem"
PRIVKEY="${CERT_DIR}/privkey_rsa.pem"

COOKIE_JAR=$(mktemp)
TMPDIR=$(mktemp -d /tmp/dsm.XXXXXX)
# shellcheck disable=SC2317,SC2329
cleanup() {
    rm -f "$COOKIE_JAR"
    rm -rf "$TMPDIR"
}
trap cleanup EXIT

VERBOSE="${VERBOSE:-0}"
vlog() {
    if [ "$VERBOSE" -ge 1 ]; then
        printf '%s\n' "$1"
    fi
}
warn_or_err() {
    printf '%s\n' "$1"
}

# 1. Copy certs into RAM-safe temp directory and compute expected fingerprint
vlog "📁 [dsm] Copying canonical certs into RAM-safe temp directory…"
RUN_AS_ROOT="${RUN_AS_ROOT:-/usr/local/bin/run-as-root.sh}"
"$RUN_AS_ROOT" sh -c "cat \"$PRIVKEY\""   > "$TMPDIR/privkey_rsa.pem"
"$RUN_AS_ROOT" sh -c "cat \"$FULLCHAIN\"" > "$TMPDIR/fullchain_rsa.pem"

EXPECTED_FP=$(openssl x509 -in "$TMPDIR/fullchain_rsa.pem" -noout -fingerprint -sha256 2>/dev/null || true)
LIVE_FP=$(
    echo | timeout 5 openssl s_client \
        -connect "${HOST}:5001" \
        -servername "${DOMAIN:-$HOST}" \
        2>/dev/null | openssl x509 -noout -fingerprint -sha256 2>/dev/null || true
)

if [ -n "$EXPECTED_FP" ] && [ "$EXPECTED_FP" = "$LIVE_FP" ]; then
    warn_or_err "✅ [dsm] Active certificate already matches canonical RSA cert; skipping upload"
    exit 0
fi

# 2. Login
vlog "🔐 [dsm] Authenticating with DSM…"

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
    warn_or_err "⚠️ [dsm] DSM unavailable, skipping deployment"
    exit 0
}

if [ -z "$RESP" ]; then
    warn_or_err "⚠️ [dsm] Empty response from DSM, skipping deployment"
    exit 0
fi

SID=$(
    printf '%s' "$RESP" |
    grep -o '"sid":"[^"]*"' |
    cut -d'"' -f4 ||
    true
)

# DSM 7 CSRF token, required for mutating Core API calls (set/default)
SYNO_TOKEN=$(
    printf '%s' "$RESP" |
    grep -o '"synotoken":"[^"]*"' |
    cut -d'"' -f4 ||
    true
)

if [ -z "$SID" ]; then
    warn_or_err "❌ [dsm] Authentication failed"
    exit 1
fi

vlog "🟢 [dsm] Authenticated (SID acquired)"

# 3. Convert RSA private key to PKCS#8
vlog "🔧 [dsm] Converting RSA private key to PKCS#8…"

openssl pkcs8 -topk8 -nocrypt \
    -in "$TMPDIR/privkey_rsa.pem" \
    -out "$TMPDIR/privkey_pkcs8.pem"

# 4. Combine inside RAM temp
vlog "📦 [dsm] Combining certificate + key for DSM…"

COMBINED="$TMPDIR/dsm_combined.pem"
cat "$TMPDIR/privkey_pkcs8.pem" "$TMPDIR/fullchain_rsa.pem" > "$COMBINED"

if [ ! -s "$COMBINED" ]; then
    warn_or_err "❌ [dsm] Combined PEM is empty — aborting"
    exit 1
fi

# 5. Inventory existing certificates (SYNO.Core.Certificate.CRT list).
#    SYNO.Core.Certificate.Cert does not exist on DSM 7 (error 102);
#    .CRT list is the only list endpoint. The list carries no
#    fingerprint, so an existing object is identified as "the canonical
#    cert" by exact subject CN + validity window (valid_from/valid_till
#    strings, as reported by DSM) — the same fields openssl reports for
#    the canonical PEM. Reuse it instead of importing a duplicate.
LIST_JSON=$(curl -sk -b "$COOKIE_JAR" \
    "https://${HOST}:5001/webapi/entry.cgi?api=SYNO.Core.Certificate.CRT&version=1&method=list&_sid=${SID}" || true)
if ! printf '%s' "$LIST_JSON" | grep -q '"success":true'; then
    warn_or_err "❌ [dsm] Certificate list failed:"
    printf '%s\n' "$LIST_JSON"
    exit 25
fi

# Canonical validity window, in DSM's own date format.
CANON_FROM=$(openssl x509 -in "$TMPDIR/fullchain_rsa.pem" -noout -startdate 2>/dev/null | cut -d= -f2- || true)
CANON_TILL=$(openssl x509 -in "$TMPDIR/fullchain_rsa.pem" -noout -enddate 2>/dev/null | cut -d= -f2- || true)
# DSM renders dates as "Dec 15 22:02:13 2026 GMT" (space-padded day);
# openssl prints "Dec 15 22:02:13 2026 GMT" too, but pads single-digit
# days with a zero ("Dec  5 ..."). Normalize both to the same form.
norm_date() {
    printf '%s' "$1" | sed -E 's/^([A-Z][a-z]{2}) 0?([0-9]+) /\1 \2 /'
}
CANON_FROM_N=$(norm_date "$CANON_FROM")
CANON_TILL_N=$(norm_date "$CANON_TILL")

# Parse the inventory once: default ID, canonical-match ID, and the
# IDs of every other Homelab-Auto-Deploy object (stale duplicates).
DSM_STATE=$(printf '%s' "$LIST_JSON" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(1)
canon_from, canon_till = sys.argv[1], sys.argv[2]
default_id = ""
match_id = ""
dups = []
for c in d.get("data", {}).get("certificates", []):
    if c.get("is_default"):
        default_id = c.get("id", "")
    subj = c.get("subject") or {}
    if (subj.get("common_name") == "bardi.ch"
            and c.get("valid_from") == canon_from
            and c.get("valid_till") == canon_till):
        match_id = c.get("id", "")
    if c.get("desc") == "Homelab-Auto-Deploy" and c.get("id") != match_id:
        dups.append(c.get("id", ""))
print(default_id)
print(match_id)
print(" ".join(dups))
' "$CANON_FROM_N" "$CANON_TILL_N" 2>/dev/null || true)
DEFAULT_ID=$(printf '%s\n' "$DSM_STATE" | sed -n '1p')
MATCH_ID=$(printf '%s\n' "$DSM_STATE" | sed -n '2p')
DUP_IDS=$(printf '%s\n' "$DSM_STATE" | sed -n '3p')
warn_or_err "ℹ️ [dsm] Current default cert ID: ${DEFAULT_ID:-<none>}"
NEW_ID=""
if [ -n "$MATCH_ID" ]; then
    warn_or_err "ℹ️ [dsm] Existing certificate object matches canonical cert (ID: $MATCH_ID); reusing instead of importing"
    NEW_ID="$MATCH_ID"
else
    warn_or_err "ℹ️ [dsm] No existing certificate object matches canonical cert; importing"
fi

# 6. Upload only when no existing object matches the canonical cert.
if [ -z "$NEW_ID" ]; then
    vlog "📥 [dsm] Uploading combined certificate…"

    UPLOAD_LOG="$TMPDIR/dsm_upload.log"
    curl \
      --connect-timeout 5 \
      --max-time 60 \
      -sk \
      -b "$COOKIE_JAR" \
      -X POST \
      -F "api=SYNO.Core.Certificate" \
      -F "version=1" \
      -F "method=import" \
      -F "_sid=$SID" \
      -F "cert=@${TMPDIR}/fullchain_rsa.pem" \
      -F "key=@${TMPDIR}/privkey_pkcs8.pem" \
      -F "desc=Homelab-Auto-Deploy" \
      "https://${HOST}:5001/webapi/entry.cgi" \
      > "$UPLOAD_LOG" 2>&1

    if ! grep -q '"success":true' "$UPLOAD_LOG"; then
        warn_or_err "❌ [dsm] Upload failed:"
        cat "$UPLOAD_LOG"
        exit 26
    fi

    NEW_ID=$(
        grep -o '"id":"[^"]*"' "$UPLOAD_LOG" |
        cut -d'"' -f4
    )

    if [ -z "$NEW_ID" ]; then
        warn_or_err "❌ [dsm] Upload succeeded but no certificate ID was returned"
        exit 1
    fi

    warn_or_err "📦 [dsm] Certificate uploaded (ID: $NEW_ID)"
fi

# 7. Activate as default certificate (what the DSM GUI "Set as default" does).
#    DSM 7 shape (wizard-captured): SYNO.Core.Certificate.CRT method=set
#    with as_default=true, desc, and singular id. The old .Cert API does
#    not exist (error 102) and ids[] without desc returns 5503.
#    Skip when the target is already the default — set also rewrites
#    desc, so a no-op call would clobber it.
if [ "$NEW_ID" = "$DEFAULT_ID" ]; then
    warn_or_err "ℹ️ [dsm] Certificate ${NEW_ID} is already the default; skipping activation"
else
    vlog "🔧 [dsm] Activating certificate ${NEW_ID} as default…"

    SET_BODY="api=SYNO.Core.Certificate.CRT&version=1&method=set&_sid=${SID}"
    if [ -n "$SYNO_TOKEN" ]; then
        SET_BODY="${SET_BODY}&SynoToken=${SYNO_TOKEN}"
    fi
    SET_BODY="${SET_BODY}&as_default=true&desc=Homelab-Auto-Deploy&id=${NEW_ID}"

    SET_RESP=$(
        curl -sk -b "$COOKIE_JAR" -X POST \
            -H "X-Syno-Token: ${SYNO_TOKEN}" \
            -d "$SET_BODY" \
            "https://${HOST}:5001/webapi/entry.cgi"
    )

    if ! printf '%s' "$SET_RESP" | grep -q '"success":true'; then
        warn_or_err "❌ [dsm] Default activation failed:"
        printf '%s\n' "$SET_RESP"
        exit 27
    fi
fi

# 8. Validate: the :5001 default must now serve the new fingerprint (with
#    bardi.ch SNI, same probe validate-diskstation uses). Retry — DSM reload
#    is asynchronous; SNI matters because DSM binds per-hostname certs.
V_OK=""
for _ in 1 2 3 4 5; do
    sleep 2
    V_FP=$(
        echo | timeout 8 openssl s_client \
            -connect "${HOST}:5001" \
            -servername "${DOMAIN:-$HOST}" \
            2>/dev/null | openssl x509 -noout -fingerprint -sha256 2>/dev/null || true
    )
    if [ -n "$EXPECTED_FP" ] && [ "$V_FP" = "$EXPECTED_FP" ]; then
        V_OK=1
        break
    fi
done

if [ -z "$V_OK" ]; then
    warn_or_err "❌ [dsm] Post-activation fingerprint mismatch (got: ${V_FP:-none})"
    if [ -n "$DEFAULT_ID" ] && [ "$DEFAULT_ID" != "$NEW_ID" ]; then
        warn_or_err "↩️  [dsm] Restoring previous default cert (${DEFAULT_ID})…"
        ROLL_BODY="api=SYNO.Core.Certificate.CRT&version=1&method=set&_sid=${SID}&as_default=true&desc=Homelab-Auto-Deploy&id=${DEFAULT_ID}"
        if [ -n "$SYNO_TOKEN" ]; then
            ROLL_BODY="${ROLL_BODY}&SynoToken=${SYNO_TOKEN}"
        fi
        curl -sk -b "$COOKIE_JAR" -X POST -H "X-Syno-Token: ${SYNO_TOKEN}" \
            -d "$ROLL_BODY" "https://${HOST}:5001/webapi/entry.cgi" > /dev/null || true
        exit 28
    fi
    warn_or_err "⚠️ [dsm] No previous default recorded; leaving state as-is for manual recovery"
    exit 28
fi

# 9. Converge duplicates: delete stale Homelab-Auto-Deploy objects that
#    are neither the active cert nor the previous default. DSM refuses
#    to delete the default (5501), so the previous default is kept
#    until a later run — by then it is no longer the default and is
#    eligible. Deletion is best-effort: a failure here must not fail
#    the deploy, since the active cert is already verified.
for DUP_ID in $DUP_IDS; do
    if [ -z "$DUP_ID" ] || [ "$DUP_ID" = "$NEW_ID" ] || [ "$DUP_ID" = "$DEFAULT_ID" ]; then
        continue
    fi
    DEL_RESP=$(
        curl -sk -b "$COOKIE_JAR" -X POST -H "X-Syno-Token: ${SYNO_TOKEN}" \
            -d "api=SYNO.Core.Certificate.CRT&version=1&method=delete&_sid=${SID}&SynoToken=${SYNO_TOKEN}&ids=%5B%22${DUP_ID}%22%5D" \
            "https://${HOST}:5001/webapi/entry.cgi" || true
    )
    if printf '%s' "$DEL_RESP" | grep -q '"success":true'; then
        warn_or_err "🧹 [dsm] Deleted stale duplicate certificate object (ID: $DUP_ID)"
    else
        warn_or_err "⚠️ [dsm] Could not delete stale duplicate (ID: $DUP_ID): $DEL_RESP"
    fi
done

warn_or_err "✅ [dsm] Default certificate activated and verified"
warn_or_err "🟢 [dsm] Certificate deployment completed"
exit 0