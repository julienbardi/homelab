#!/bin/sh
# test_deploy_dsm.sh — stubbed-curl tests for scripts/deploy_dsm.sh.
#
# Stubs curl, openssl, timeout, and run-as-root.sh on PATH so the
# script runs fully offline. The curl stub dispatches on the URL /
# -d body / -F fields and records every mutating call (import, set,
# delete) to $CALL_LOG. Scenarios:
#
#   1. reuse: an existing object matches the canonical validity
#      window -> no import; set activates it (singular id + desc).
#   2. already-default: match is already default -> no import, no set.
#   3. fresh: no match -> import, then set with the new ID.
#   4. cleanup: stale duplicates are deleted; the previous default
#      and the active cert are never deleted.
#   5. list-failure: CRT list error -> exit 25, no mutations.
#
# Usage: sh tests/test_deploy_dsm.sh

set -u

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
SCRIPT="$ROOT/scripts/deploy_dsm.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAIL=0
check() {
    # check <description> <condition...>
    desc=$1; shift
    if "$@"; then
        PASS=$((PASS + 1)); printf 'ok   - %s\n' "$desc"
    else
        FAIL=$((FAIL + 1)); printf 'FAIL - %s\n' "$desc"
    fi
}
grep_q() { grep -q -- "$1" "$2"; }
not_grep_q() { ! grep -q -- "$1" "$2"; }

# --- Stubs -------------------------------------------------------------
mkdir -p "$WORK/bin" "$WORK/certs"
cat > "$WORK/bin/curl" <<'EOF'
#!/bin/sh
# Stub curl: dispatch on URL/body. Log mutating calls to $CALL_LOG.
url=""; method=""
for a in "$@"; do
    case "$a" in
        *auth.cgi*) url=auth ;;
        *entry.cgi*) url=entry ;;
    esac
done
case "$*" in
    *method=import*) method=import ;;
    *method=set*) method=set ;;
    *method=delete*) method=delete ;;
    *method=list*) method=list ;;
esac
case "$url" in
    auth)
        printf '{"success":true,"data":{"sid":"SID123","synotoken":"TOK456"}}'
        ;;
    entry)
        case "$method" in
            list)
                if [ "${STUB_LIST_FAIL:-0}" = "1" ]; then
                    printf '{"error":{"code":102},"success":false}'
                else
                    cat "$STUB_LIST_FILE"
                fi
                ;;
            import)
                printf 'import %s\n' "$*" >> "$CALL_LOG"
                printf '{"success":true,"data":{"id":"NEWID1"}}'
                ;;
            set)
                printf 'set %s\n' "$*" >> "$CALL_LOG"
                # Mark activation so the openssl stub serves the
                # canonical fingerprint on subsequent s_client probes.
                : > "${ACTIVATED_FILE:-/dev/null}"
                printf '{"success":true}'
                ;;
            delete)
                printf 'delete %s\n' "$*" >> "$CALL_LOG"
                printf '{"success":true}'
                ;;
            *)
                printf '{"error":{"code":103},"success":false}'
                ;;
        esac
        ;;
    *)
        printf '{"error":{"code":999},"success":false}'
        ;;
esac
EOF
cat > "$WORK/bin/openssl" <<'EOF'
#!/bin/sh
# Stub openssl: fingerprint / dates / s_client.
case "$*" in
    *"-fingerprint -sha256"*)
        case "$*" in
            *-in*) printf 'sha256 Fingerprint=AA:BB:CC\n' ;;
            *)
                # Live fingerprint: canonical only after a set call
                # (activation marker file exists); otherwise stale.
                if [ -n "${ACTIVATED_FILE:-}" ] && [ -f "$ACTIVATED_FILE" ]; then
                    printf 'sha256 Fingerprint=AA:BB:CC\n'
                else
                    printf '%s\n' "${STUB_LIVE_FP:-sha256 Fingerprint=FF:EE:DD}"
                fi
                ;;
        esac
        ;;
    *"-startdate"*) printf 'notBefore=Dec 15 22:02:13 2026 GMT\n' ;;
    *"-enddate"*)   printf 'notAfter=Mar 15 22:02:12 2027 GMT\n' ;;
    *s_client*)     printf 'stub-s_client-output\n' ;;
    *-fingerprint*) printf 'sha256 Fingerprint=FF:EE:DD\n' ;;
    *pkcs8*)
        # Create the -out file like real openssl would.
        prev=""
        for a in "$@"; do
            if [ "$prev" = "-out" ]; then printf 'stub-pkcs8\n' > "$a"; fi
            prev=$a
        done
        ;;
    *)              printf 'stub-openssl\n' ;;
esac
EOF
cat > "$WORK/bin/timeout" <<'EOF'
#!/bin/sh
# Stub timeout: drop the duration, exec the rest.
shift
exec "$@"
EOF
cat > "$WORK/bin/run-as-root.sh" <<'EOF'
#!/bin/sh
# Stub run-as-root.sh: exec the given sh -c command.
exec "$@"
EOF
chmod +x "$WORK/bin/"*

# Canonical cert files (content irrelevant; stubs answer for openssl).
printf 'stub-fullchain\n' > "$WORK/certs/fullchain_rsa.pem"
printf 'stub-privkey\n' > "$WORK/certs/privkey_rsa.pem"

run_deploy() {
    # run_deploy <list-file> [extra env assignments...]
    list_file=$1; shift
    : > "$CALL_LOG"
    rm -f "$WORK/activated"
    # already-default: the match is already serving, so the live
    # fingerprint is canonical from the start.
    case "$list_file" in
        *list-already.json) : > "$WORK/activated" ;;
    esac
    env -i PATH="$WORK/bin:/usr/bin:/bin" HOME="$WORK" \
        DSM_PASS=testpass DOMAIN=bardi.ch \
        STUB_LIVE_FP='sha256 Fingerprint=FF:EE:DD' \
        ACTIVATED_FILE="$WORK/activated" \
        RUN_AS_ROOT="$WORK/bin/run-as-root.sh" \
        STUB_LIST_FILE="$list_file" CALL_LOG="$CALL_LOG" \
        "$@" sh "$SCRIPT" nas.example admin ignored "$WORK/certs"
}

# --- Fixtures ----------------------------------------------------------
# Canonical window: Dec 15 22:02:13 2026 GMT -> Mar 15 22:02:12 2027 GMT
cat > "$WORK/list-reuse.json" <<'EOF'
{"success":true,"data":{"certificates":[
  {"id":"OLDDEF","desc":"Homelab-Auto-Deploy","is_default":true,
   "subject":{"common_name":"bardi.ch"},"valid_from":"Oct 17 07:10:22 2026 GMT","valid_till":"Jan 15 07:10:21 2027 GMT"},
  {"id":"MATCH1","desc":"Homelab-Auto-Deploy","is_default":false,
   "subject":{"common_name":"bardi.ch"},"valid_from":"Dec 15 22:02:13 2026 GMT","valid_till":"Mar 15 22:02:12 2027 GMT"}
]}}
EOF
cat > "$WORK/list-already.json" <<'EOF'
{"success":true,"data":{"certificates":[
  {"id":"MATCH1","desc":"Homelab-Auto-Deploy","is_default":true,
   "subject":{"common_name":"bardi.ch"},"valid_from":"Dec 15 22:02:13 2026 GMT","valid_till":"Mar 15 22:02:12 2027 GMT"}
]}}
EOF
cat > "$WORK/list-fresh.json" <<'EOF'
{"success":true,"data":{"certificates":[
  {"id":"OLDDEF","desc":"Homelab-Auto-Deploy","is_default":true,
   "subject":{"common_name":"bardi.ch"},"valid_from":"Oct 17 07:10:22 2026 GMT","valid_till":"Jan 15 07:10:21 2027 GMT"}
]}}
EOF
cat > "$WORK/list-dups.json" <<'EOF'
{"success":true,"data":{"certificates":[
  {"id":"OLDDEF","desc":"Homelab-Auto-Deploy","is_default":true,
   "subject":{"common_name":"bardi.ch"},"valid_from":"Oct 17 07:10:22 2026 GMT","valid_till":"Jan 15 07:10:21 2027 GMT"},
  {"id":"MATCH1","desc":"Homelab-Auto-Deploy","is_default":false,
   "subject":{"common_name":"bardi.ch"},"valid_from":"Dec 15 22:02:13 2026 GMT","valid_till":"Mar 15 22:02:12 2027 GMT"},
  {"id":"STALE1","desc":"Homelab-Auto-Deploy","is_default":false,
   "subject":{"common_name":"bardi.ch"},"valid_from":"Nov  1 00:00:00 2026 GMT","valid_till":"Feb  1 00:00:00 2027 GMT"},
  {"id":"STALE2","desc":"Homelab-Auto-Deploy","is_default":false,
   "subject":{"common_name":"bardi.ch"},"valid_from":"Nov  2 00:00:00 2026 GMT","valid_till":"Feb  2 00:00:00 2027 GMT"}
]}}
EOF

# --- Scenario 1: reuse --------------------------------------------------
CALL_LOG="$WORK/calls1.log"
run_deploy "$WORK/list-reuse.json" > "$WORK/out1.log" 2>&1
rc=$?
check "reuse: exit 0" test "$rc" -eq 0
check "reuse: no import" not_grep_q '^import ' "$CALL_LOG"
check "reuse: set activates MATCH1 with singular id + desc" grep_q 'set .*as_default=true&desc=Homelab-Auto-Deploy&id=MATCH1' "$CALL_LOG"
check "reuse: no ids[] on set" not_grep_q 'set .*ids=' "$CALL_LOG"
check "reuse: no .Cert API" not_grep_q 'Certificate\.Cert&' "$CALL_LOG"

# --- Scenario 2: already default ---------------------------------------
CALL_LOG="$WORK/calls2.log"
run_deploy "$WORK/list-already.json" > "$WORK/out2.log" 2>&1
rc=$?
check "already-default: exit 0" test "$rc" -eq 0
check "already-default: no import" not_grep_q '^import ' "$CALL_LOG"
check "already-default: no set" not_grep_q '^set ' "$CALL_LOG"

# --- Scenario 3: fresh import ------------------------------------------
CALL_LOG="$WORK/calls3.log"
run_deploy "$WORK/list-fresh.json" > "$WORK/out3.log" 2>&1
rc=$?
check "fresh: exit 0" test "$rc" -eq 0
check "fresh: import called" grep_q '^import ' "$CALL_LOG"
check "fresh: set activates NEWID1" grep_q 'set .*as_default=true&desc=Homelab-Auto-Deploy&id=NEWID1' "$CALL_LOG"

# --- Scenario 4: duplicate cleanup --------------------------------------
CALL_LOG="$WORK/calls4.log"
run_deploy "$WORK/list-dups.json" > "$WORK/out4.log" 2>&1
rc=$?
check "cleanup: exit 0" test "$rc" -eq 0
check "cleanup: STALE1 deleted" grep_q 'delete .*STALE1' "$CALL_LOG"
check "cleanup: STALE2 deleted" grep_q 'delete .*STALE2' "$CALL_LOG"
check "cleanup: previous default OLDDEF not deleted" not_grep_q 'delete .*OLDDEF' "$CALL_LOG"
check "cleanup: active MATCH1 not deleted" not_grep_q 'delete .*MATCH1' "$CALL_LOG"

# --- Scenario 5: list failure -------------------------------------------
CALL_LOG="$WORK/calls5.log"
run_deploy "$WORK/list-reuse.json" STUB_LIST_FAIL=1 > "$WORK/out5.log" 2>&1
rc=$?
check "list-failure: exit 25" test "$rc" -eq 25
check "list-failure: no mutations" test ! -s "$CALL_LOG"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
