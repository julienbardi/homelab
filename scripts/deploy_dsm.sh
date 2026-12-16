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
log() {
    if [ "$VERBOSE" -ge 1 ]; then
        printf '%s\n' "$1"
    fi
}
warn_or_err() {
    printf '%s\n' "$1"
}

# 1. Copy certs into RAM-safe temp directory and compute expected fingerprint
log "📁 [dsm] Copying canonical certs into RAM-safe temp directory…"
/usr/local/bin/run-as-root.sh sh -c "cat \"$PRIVKEY\""   > "$TMPDIR/privkey_rsa.pem"
/usr/local/bin/run-as-root.sh sh -c "cat \"$FULLCHAIN\"" > "$TMPDIR/fullchain_rsa.pem"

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
log "🔐 [dsm] Authenticating with DSM…"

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

log "🟢 [dsm] Authenticated (SID acquired)"

# 3. Convert RSA private key to PKCS#8
log "🔧 [dsm] Converting RSA private key to PKCS#8…"

openssl pkcs8 -topk8 -nocrypt \
    -in "$TMPDIR/privkey_rsa.pem" \
    -out "$TMPDIR/privkey_pkcs8.pem"

# 4. Combine inside RAM temp
log "📦 [dsm] Combining certificate + key for DSM…"

COMBINED="$TMPDIR/dsm_combined.pem"
cat "$TMPDIR/privkey_pkcs8.pem" "$TMPDIR/fullchain_rsa.pem" > "$COMBINED"

if [ ! -s "$COMBINED" ]; then
    warn_or_err "❌ [dsm] Combined PEM is empty — aborting"
    exit 1
fi

# 5. Record current default cert for rollback
DEFAULT_ID=$(
    curl -sk -b "$COOKIE_JAR" \
        "https://${HOST}:5001/webapi/entry.cgi?api=SYNO.Core.Certificate.Cert&version=1&method=list&_sid=${SID}" \
        | grep -o '"id":"[^"]*","desc":"[^"]*"' |
        awk -F'"' -v sid="${SID}" 'BEGIN{def_id=""} /is_default":true/ {if (match($0, /"id":"[^"]*"/)) def_id=substr($0, RSTART+7, RLENGTH-8)} END{print def_id}'
)
warn_or_err "ℹ️ [dsm] Current default cert ID: ${DEFAULT_ID:-<none>}"

# 6. Upload
log "📥 [dsm] Uploading combined certificate…"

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

# 7. Activate as default certificate (what the DSM GUI "Set as default" does)
log "🔧 [dsm] Activating certificate ${NEW_ID} as default…"

SET_BODY="api=SYNO.Core.Certificate.Cert&version=1&method=set&_sid=${SID}"
if [ -n "$SYNO_TOKEN" ]; then
    SET_BODY="${SET_BODY}&SynoToken=${SYNO_TOKEN}"
fi
SET_BODY="${SET_BODY}&as_default=true&ids=%5B%22${NEW_ID}%22%5D"

SET_RESP=$(
    curl -sk -b "$COOKIE_JAR" -X POST \
        -H 'X-Syno-Token: core' \
        -d "$SET_BODY" \
        "https://${HOST}:5001/webapi/entry.cgi"
)

if ! printf '%s' "$SET_RESP" | grep -q '"success":true'; then
    warn_or_err "❌ [dsm] Default activation failed:"
    printf '%s\n' "$SET_RESP"
    exit 27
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
    if [ -n "$DEFAULT_ID" ]; then
        warn_or_err "↩️  [dsm] Restoring previous default cert (${DEFAULT_ID})…"
        ROLL_BODY="api=SYNO.Core.Certificate.Cert&version=1&method=set&_sid=${SID}&as_default=true&ids=%5B%22${DEFAULT_ID}%22%5D"
        if [ -n "$SYNO_TOKEN" ]; then
            ROLL_BODY="${ROLL_BODY}&SynoToken=${SYNO_TOKEN}"
        fi
        curl -sk -b "$COOKIE_JAR" -X POST -H 'X-Syno-Token: core' \
            -d "$ROLL_BODY" "https://${HOST}:5001/webapi/entry.cgi" > /dev/null || true
        exit 28
    fi
    warn_or_err "⚠️ [dsm] No previous default recorded; leaving state as-is for manual recovery"
    exit 28
fi

warn_or_err "✅ [dsm] Default certificate activated and verified"
warn_or_err "🟢 [dsm] Certificate deployment completed"
exit 0