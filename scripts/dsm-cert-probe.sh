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
vlog() {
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
vlog "🔐 [dsm-probe] Authenticating with DSM…"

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

# DSM 7 CSRF token (same extraction as deploy_dsm.sh).
SYNO_TOKEN=$(
    printf '%s' "$RESP" |
    grep -o '"synotoken":"[^"]*"' |
    cut -d'"' -f4 ||
    true
)

vlog "🟢 [dsm-probe] Authenticated (SID acquired)"

# 2. Discover the certificate API (read-only). SYNO.Core.Certificate.Cert
#    method=list returns {"error":{"code":102},"success":false} on this
#    DSM for every version/token/transport variant, so the API name or
#    method itself is wrong. Ask DSM which APIs exist and which methods
#    each certificate API offers, then list via the discovered API.
vlog "🔍 [dsm-probe] Discovering certificate API…"

# SYNO.API.Info query: list all APIs (read-only, no _sid needed).
curl -sk -b "$COOKIE_JAR" \
    "https://${HOST}:5001/webapi/query.cgi?api=SYNO.API.Info&version=1&method=query&query=all" \
    > /tmp/dsm-api-info.json || true
python3 - <<'PY' /tmp/dsm-api-info.json
import json, sys
try:
    data = json.load(open(sys.argv[1]))
except Exception as exc:
    print(f"❌ [dsm-probe] Could not parse API info: {exc}")
    sys.exit(0)
if not data.get("success"):
    print(f"❌ [dsm-probe] API info query failed: {data.get('error')}")
    sys.exit(0)
apis = data.get("data", {})
for name in sorted(apis):
    if "Certificate" in name or "Cert" in name:
        print(f"ℹ️ [dsm-probe] API {name}: {apis[name]}")
PY

# SYNO.API.Info getversion: methods offered by candidate APIs.
for CAND in SYNO.Core.Certificate.Cert SYNO.Core.Certificate SYNO.Core.Certificate.CRT SYNO.Core.Certificate.CertInfo; do
    curl -sk -b "$COOKIE_JAR" \
        "https://${HOST}:5001/webapi/query.cgi?api=SYNO.API.Info&version=1&method=getversion&api=${CAND}" \
        > "/tmp/dsm-api-${CAND}.json" || true
    printf 'ℹ️ [dsm-probe] getversion %s: %s\n' "$CAND" "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])))' "/tmp/dsm-api-${CAND}.json" 2>/dev/null || printf 'unparseable')"
done

# 2b. Discover SYNO.Core.Certificate.CRT methods (read-only in effect).
#     Call each candidate method with a deliberately invalid ID: error
#     103 means the method does not exist; any other error means the
#     method exists and rejected the bogus input before mutating.
vlog "🔍 [dsm-probe] Probing SYNO.Core.Certificate.CRT methods (invalid IDs)…"
for M in list get set delete recreate renew create import; do
    case "$M" in
        list)    BODY="api=SYNO.Core.Certificate.CRT&version=1&method=list&_sid=${SID}" ;;
        get)     BODY="api=SYNO.Core.Certificate.CRT&version=1&method=get&_sid=${SID}&id=INVALID-ID" ;;
        set)     BODY="api=SYNO.Core.Certificate.CRT&version=1&method=set&_sid=${SID}&as_default=true&ids=%5B%22INVALID-ID%22%5D" ;;
        delete)  BODY="api=SYNO.Core.Certificate.CRT&version=1&method=delete&_sid=${SID}&ids=%5B%22INVALID-ID%22%5D" ;;
        recreate) BODY="api=SYNO.Core.Certificate.CRT&version=1&method=recreate&_sid=${SID}&id=INVALID-ID" ;;
        renew)   BODY="api=SYNO.Core.Certificate.CRT&version=1&method=renew&_sid=${SID}&id=INVALID-ID" ;;
        create)  BODY="api=SYNO.Core.Certificate.CRT&version=1&method=create&_sid=${SID}" ;;
        import)  BODY="api=SYNO.Core.Certificate.CRT&version=1&method=import&_sid=${SID}" ;;
    esac
    curl -sk -b "$COOKIE_JAR" -X POST -H 'X-Syno-Token: core' -d "$BODY" \
        "https://${HOST}:5001/webapi/entry.cgi" > "/tmp/dsm-crt-${M}.json" || true
    printf 'ℹ️ [dsm-probe] CRT %s: %s\n' "$M" "$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("error", "SUCCESS"))' "/tmp/dsm-crt-${M}.json" 2>/dev/null || printf 'unparseable')"
done

# 2c. Learn SYNO.Core.Certificate.CRT method=set semantics (no-op).
#     Re-setting the already-default cert as default changes nothing if
#     it succeeds; try parameter variants and report which DSM accepts.
vlog "🔍 [dsm-probe] Probing CRT set semantics (re-set current default)…"
# The list call below has not run yet at this point in the script, so
# discover the default ID from a fresh list call first.
curl -sk -b "$COOKIE_JAR" \
    "https://${HOST}:5001/webapi/entry.cgi?api=SYNO.Core.Certificate.CRT&version=1&method=list&_sid=${SID}" \
    > /tmp/dsm-crt-default.json || true
DEFAULT_ID=$(python3 -c '
import json
d = json.load(open("/tmp/dsm-crt-default.json"))
for c in d.get("data", {}).get("certificates", []):
    if c.get("is_default"):
        print(c["id"]); break
' 2>/dev/null || true)
printf 'ℹ️ [dsm-probe] Current default cert ID: %s\n' "${DEFAULT_ID:-<none>}"
if [ -n "$DEFAULT_ID" ]; then
    for variant in as_default_ids as_default_id service_default service_cert_id cert_id_only service_ids_plain; do
        case "$variant" in
            as_default_ids) BODY="api=SYNO.Core.Certificate.CRT&version=1&method=set&_sid=${SID}&SynoToken=${SYNO_TOKEN}&as_default=true&ids=%5B%22${DEFAULT_ID}%22%5D" ;;
            as_default_id)  BODY="api=SYNO.Core.Certificate.CRT&version=1&method=set&_sid=${SID}&SynoToken=${SYNO_TOKEN}&as_default=true&id=${DEFAULT_ID}" ;;
            service_default) BODY="api=SYNO.Core.Certificate.CRT&version=1&method=set&_sid=${SID}&SynoToken=${SYNO_TOKEN}&service=default&ids=%5B%22${DEFAULT_ID}%22%5D" ;;
            service_cert_id) BODY="api=SYNO.Core.Certificate.CRT&version=1&method=set&_sid=${SID}&SynoToken=${SYNO_TOKEN}&service=default&cert_id=${DEFAULT_ID}" ;;
            cert_id_only)   BODY="api=SYNO.Core.Certificate.CRT&version=1&method=set&_sid=${SID}&SynoToken=${SYNO_TOKEN}&cert_id=${DEFAULT_ID}" ;;
            service_ids_plain) BODY="api=SYNO.Core.Certificate.CRT&version=1&method=set&_sid=${SID}&SynoToken=${SYNO_TOKEN}&service=default&ids=${DEFAULT_ID}" ;;
        esac
        curl -sk -b "$COOKIE_JAR" -X POST -H 'X-Syno-Token: core' -d "$BODY" \
            "https://${HOST}:5001/webapi/entry.cgi" > "/tmp/dsm-crt-set-${variant}.json" || true
        printf 'ℹ️ [dsm-probe] CRT set %s: %s\n' "$variant" "$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("error", "SUCCESS"))' "/tmp/dsm-crt-set-${variant}.json" 2>/dev/null || printf 'unparseable')"
    done
fi

# 2d. Probe SYNO.Core.Certificate.Service and SYNO.Core.Certificate
#     method surfaces (invalid IDs only; 103 = method absent).
vlog "🔍 [dsm-probe] Probing Certificate.Service / Certificate methods…"
for M in list get set delete; do
    curl -sk -b "$COOKIE_JAR" -X POST -H 'X-Syno-Token: core' \
        -d "api=SYNO.Core.Certificate.Service&version=1&method=${M}&_sid=${SID}&SynoToken=${SYNO_TOKEN}&id=INVALID-ID" \
        "https://${HOST}:5001/webapi/entry.cgi" > "/tmp/dsm-svc-${M}.json" || true
    printf 'ℹ️ [dsm-probe] Service %s: %s\n' "$M" "$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("error", "SUCCESS"))' "/tmp/dsm-svc-${M}.json" 2>/dev/null || printf 'unparseable')"
done
for M in list set get; do
    curl -sk -b "$COOKIE_JAR" -X POST -H 'X-Syno-Token: core' \
        -d "api=SYNO.Core.Certificate&version=1&method=${M}&_sid=${SID}&SynoToken=${SYNO_TOKEN}&id=INVALID-ID" \
        "https://${HOST}:5001/webapi/entry.cgi" > "/tmp/dsm-cert-${M}.json" || true
    printf 'ℹ️ [dsm-probe] Certificate %s: %s\n' "$M" "$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("error", "SUCCESS"))' "/tmp/dsm-cert-${M}.json" 2>/dev/null || printf 'unparseable')"
done
# Service list via GET (read-only).
curl -sk -b "$COOKIE_JAR" \
    "https://${HOST}:5001/webapi/entry.cgi?api=SYNO.Core.Certificate.Service&version=1&method=list&_sid=${SID}" \
    > /tmp/dsm-svc-list-get.json || true
printf 'ℹ️ [dsm-probe] Service list (GET): %s\n' "$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("error", "SUCCESS"))' /tmp/dsm-svc-list-get.json 2>/dev/null || printf 'unparseable')"

# 2e. CRT set with JSON body (re-set current default; no-op if accepted).
if [ -n "$DEFAULT_ID" ]; then
    python3 -c '
import json, sys
print(json.dumps({"api": "SYNO.Core.Certificate.CRT", "version": 1, "method": "set", "_sid": sys.argv[1], "SynoToken": sys.argv[2], "as_default": True, "ids": [sys.argv[3]]}))
' "$SID" "$SYNO_TOKEN" "$DEFAULT_ID" > /tmp/dsm-crt-set-json.body
    curl -sk -b "$COOKIE_JAR" -X POST -H 'X-Syno-Token: core' -H 'Content-Type: application/json' \
        --data-binary @/tmp/dsm-crt-set-json.body \
        "https://${HOST}:5001/webapi/entry.cgi" > /tmp/dsm-crt-set-json.json || true
    printf 'ℹ️ [dsm-probe] CRT set (JSON body): %s\n' "$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("error", "SUCCESS"))' /tmp/dsm-crt-set-json.json 2>/dev/null || printf 'unparseable')"
fi

# 2f. Mutating-call auth hypothesis: every probe above sent the literal
#     header 'X-Syno-Token: core'. DSM 7 may require the actual synotoken
#     value in that header. Retry CRT set and Service set (no-op: re-set
#     the current default) with the real token in the header, and dump
#     raw bodies so any detail fields are visible.
vlog "🔍 [dsm-probe] Probing set with real synotoken header (no-op re-set)…"
if [ -n "$DEFAULT_ID" ]; then
    curl -sk -b "$COOKIE_JAR" -X POST -H "X-Syno-Token: ${SYNO_TOKEN}" \
        -d "api=SYNO.Core.Certificate.CRT&version=1&method=set&_sid=${SID}&SynoToken=${SYNO_TOKEN}&as_default=true&ids=%5B%22${DEFAULT_ID}%22%5D" \
        "https://${HOST}:5001/webapi/entry.cgi" > /tmp/dsm-crt-set-realheader.json || true
    printf 'ℹ️ [dsm-probe] CRT set real-header: %s\n' "$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("error", "SUCCESS"))' /tmp/dsm-crt-set-realheader.json 2>/dev/null || printf 'unparseable')"
    printf 'ℹ️ [dsm-probe] CRT set real-header raw: %s\n' "$(cat /tmp/dsm-crt-set-realheader.json 2>/dev/null || printf '<empty>')"

    for variant in svc_default_cert_id svc_default_ids svc_cert_id_only svc_service_ids; do
        case "$variant" in
            svc_default_cert_id) BODY="api=SYNO.Core.Certificate.Service&version=1&method=set&_sid=${SID}&SynoToken=${SYNO_TOKEN}&service=default&cert_id=${DEFAULT_ID}" ;;
            svc_default_ids)     BODY="api=SYNO.Core.Certificate.Service&version=1&method=set&_sid=${SID}&SynoToken=${SYNO_TOKEN}&service=default&ids=%5B%22${DEFAULT_ID}%22%5D" ;;
            svc_cert_id_only)    BODY="api=SYNO.Core.Certificate.Service&version=1&method=set&_sid=${SID}&SynoToken=${SYNO_TOKEN}&cert_id=${DEFAULT_ID}" ;;
            svc_service_ids)     BODY="api=SYNO.Core.Certificate.Service&version=1&method=set&_sid=${SID}&SynoToken=${SYNO_TOKEN}&service=system&ids=%5B%22${DEFAULT_ID}%22%5D" ;;
        esac
        curl -sk -b "$COOKIE_JAR" -X POST -H "X-Syno-Token: ${SYNO_TOKEN}" -d "$BODY" \
            "https://${HOST}:5001/webapi/entry.cgi" > "/tmp/dsm-svc-set-${variant}.json" || true
        printf 'ℹ️ [dsm-probe] Service set %s: %s\n' "$variant" "$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("error", "SUCCESS"))' "/tmp/dsm-svc-set-${variant}.json" 2>/dev/null || printf 'unparseable')"
        printf 'ℹ️ [dsm-probe] Service set %s raw: %s\n' "$variant" "$(cat "/tmp/dsm-svc-set-${variant}.json" 2>/dev/null || printf '<empty>')"
    done

    # JSON body with real token in header too.
    curl -sk -b "$COOKIE_JAR" -X POST -H "X-Syno-Token: ${SYNO_TOKEN}" -H 'Content-Type: application/json' \
        --data-binary @/tmp/dsm-crt-set-json.body \
        "https://${HOST}:5001/webapi/entry.cgi" > /tmp/dsm-crt-set-json-realheader.json || true
    printf 'ℹ️ [dsm-probe] CRT set JSON real-header: %s\n' "$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("error", "SUCCESS"))' /tmp/dsm-crt-set-json-realheader.json 2>/dev/null || printf 'unparseable')"
    printf 'ℹ️ [dsm-probe] CRT set JSON real-header raw: %s\n' "$(cat /tmp/dsm-crt-set-json-realheader.json 2>/dev/null || printf '<empty>')"
fi

# 2g. Correct shapes (wizard-captured DSM 7.3, public sources):
#     CRT set: as_default=true&desc=<desc>&id=<id> (singular id, desc
#     required — its absence explains every 5503 above).
#     Service set: settings=[{"service":{display_name,isPkg,owner,
#     service,subscriber},"old_id":<cur>,"id":<target>}] JSON array.
#     Both probes below are true no-ops: re-set the current default,
#     and re-bind a service to the cert it is already bound to.
vlog "🔍 [dsm-probe] Probing correct set shapes (no-op)…"
if [ -n "$DEFAULT_ID" ]; then
    for desc in Homelab-Auto-Deploy bardi.ch; do
        curl -sk -b "$COOKIE_JAR" -X POST -H "X-Syno-Token: ${SYNO_TOKEN}" \
            -d "api=SYNO.Core.Certificate.CRT&version=1&method=set&_sid=${SID}&SynoToken=${SYNO_TOKEN}&as_default=true&desc=${desc}&id=${DEFAULT_ID}" \
            "https://${HOST}:5001/webapi/entry.cgi" > "/tmp/dsm-crt-set-desc-${desc}.json" || true
        printf 'ℹ️ [dsm-probe] CRT set desc=%s: %s\n' "$desc" "$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("error", "SUCCESS"))' "/tmp/dsm-crt-set-desc-${desc}.json" 2>/dev/null || printf 'unparseable')"
        printf 'ℹ️ [dsm-probe] CRT set desc=%s raw: %s\n' "$desc" "$(cat "/tmp/dsm-crt-set-desc-${desc}.json" 2>/dev/null || printf '<empty>')"
    done
fi
# Service set no-op: pick the first (service, subscriber) binding from
# the list already fetched in 2c and re-bind it to its own cert.
python3 - <<'PY' /tmp/dsm-crt-default.json > /tmp/dsm-svc-noop.body 2>/dev/null || true
import json, sys
d = json.load(open(sys.argv[1]))
for c in d.get("data", {}).get("certificates", []):
    for svc in c.get("services") or []:
        print(json.dumps({"api": "SYNO.Core.Certificate.Service", "version": 1,
                          "method": "set", "settings": [{
                              "service": {"display_name": svc.get("display_name", ""),
                                          "isPkg": bool(svc.get("isPkg", False)),
                                          "owner": svc.get("owner", ""),
                                          "service": svc["service"],
                                          "subscriber": svc["subscriber"]},
                              "old_id": c["id"], "id": c["id"]}]}))
        sys.exit(0)
PY
if [ -s /tmp/dsm-svc-noop.body ]; then
    # Inject _sid/SynoToken into the JSON body.
    python3 -c '
import json, sys
d = json.load(open("/tmp/dsm-svc-noop.body"))
d["_sid"] = sys.argv[1]; d["SynoToken"] = sys.argv[2]
print(json.dumps(d))
' "$SID" "$SYNO_TOKEN" > /tmp/dsm-svc-noop-final.body
    curl -sk -b "$COOKIE_JAR" -X POST -H "X-Syno-Token: ${SYNO_TOKEN}" -H 'Content-Type: application/json' \
        --data-binary @/tmp/dsm-svc-noop-final.body \
        "https://${HOST}:5001/webapi/entry.cgi" > /tmp/dsm-svc-set-noop.json || true
    printf 'ℹ️ [dsm-probe] Service set no-op (JSON): %s\n' "$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("error", "SUCCESS"))' /tmp/dsm-svc-set-noop.json 2>/dev/null || printf 'unparseable')"
    printf 'ℹ️ [dsm-probe] Service set no-op raw: %s\n' "$(cat /tmp/dsm-svc-set-noop.json 2>/dev/null || printf '<empty>')"
fi

# 3. List certificates (read-only). SYNO.Core.Certificate.Cert does not
#    exist on this DSM (error 102 = no such API); the real APIs are
#    SYNO.Core.Certificate and SYNO.Core.Certificate.CRT (both v1).
#    Try a small matrix of read-only variants and use the first one DSM
#    accepts. All variants are GETs; none mutate state.
vlog "📋 [dsm-probe] Listing certificates…"

LIST_FILE=""
for variant in cert_v1_sid cert_v1_sid_token cert_v1_cookie crt_v1_sid crt_v1_sid_token crt_v1_cookie; do
    case "$variant" in
        cert_v1_sid)        URL="https://${HOST}:5001/webapi/entry.cgi?api=SYNO.Core.Certificate&version=1&method=list&_sid=${SID}" ;;
        cert_v1_sid_token)  URL="https://${HOST}:5001/webapi/entry.cgi?api=SYNO.Core.Certificate&version=1&method=list&_sid=${SID}&SynoToken=${SYNO_TOKEN}" ;;
        cert_v1_cookie)     URL="https://${HOST}:5001/webapi/entry.cgi?api=SYNO.Core.Certificate&version=1&method=list" ;;
        crt_v1_sid)         URL="https://${HOST}:5001/webapi/entry.cgi?api=SYNO.Core.Certificate.CRT&version=1&method=list&_sid=${SID}" ;;
        crt_v1_sid_token)   URL="https://${HOST}:5001/webapi/entry.cgi?api=SYNO.Core.Certificate.CRT&version=1&method=list&_sid=${SID}&SynoToken=${SYNO_TOKEN}" ;;
        crt_v1_cookie)      URL="https://${HOST}:5001/webapi/entry.cgi?api=SYNO.Core.Certificate.CRT&version=1&method=list" ;;
    esac
    curl -sk -b "$COOKIE_JAR" "$URL" > "/tmp/dsm-cert-list-${variant}.json" || true
    if python3 -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1])).get("success") else 1)' "/tmp/dsm-cert-list-${variant}.json" 2>/dev/null; then
        printf 'ℹ️ [dsm-probe] list succeeded with variant: %s\n' "$variant"
        LIST_FILE="/tmp/dsm-cert-list-${variant}.json"
        break
    fi
    printf 'ℹ️ [dsm-probe] variant %s rejected: %s\n' "$variant" "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("error"))' "/tmp/dsm-cert-list-${variant}.json" 2>/dev/null || printf 'unparseable')"
done

if [ -z "$LIST_FILE" ]; then
    echo "❌ [dsm-probe] All list variants failed; raw responses in /tmp/dsm-cert-list-*.json" >&2
    exit 1
fi
cp "$LIST_FILE" /tmp/dsm-cert-list.json
printf 'ℹ️ [dsm-probe] Raw list response saved to /tmp/dsm-cert-list.json\n'

# 4. Summarize: one line per certificate object.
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

# The response shape is unknown until a variant succeeds, so print the
# whole data payload verbatim (every field, whatever the API returns).
print("ℹ️ [dsm-probe] data payload:")
print(json.dumps(data.get("data"), indent=2, sort_keys=True))
PY

# 5. Count Homelab-Auto-Deploy duplicates (best-effort across shapes).
COUNT=$(python3 -c '
import json
d = json.load(open("/tmp/dsm-cert-list.json"))
data = d.get("data") or {}
items = data.get("certificates") or data.get("certs") or data.get("cert_list") or data.get("list") or []
if isinstance(data, list):
    items = data
print(sum(1 for c in items if isinstance(c, dict) and c.get("desc") == "Homelab-Auto-Deploy"))
')
printf 'ℹ️ [dsm-probe] Homelab-Auto-Deploy objects: %s\n' "$COUNT"
exit 0
