#!/bin/sh
# test_homelab_infomaniak_ddns.sh — stubbed tests for
# scripts/homelab-infomaniak-ddns.sh.
#
# Stubs dig, curl, and ip on PATH so the script runs fully offline.
# The dig stub reads the authoritative zone from $ZONE_FILE (one
# "fqdn family address" per line) and the curl stub simulates the
# Infomaniak nic/update endpoint, optionally mutating the zone.
#
# Contract under test: pve-only, both families. DDNS was moved
# from the router to PVE, so PVE publishes A records (from its
# egress probe, which equals the router WAN IP) and AAAA records
# (from its own vmbr0 global IPv6 address).
#
# Scenarios:
#   1. already-correct: zone matches host -> exit 0, no update call.
#   2. good-update: zone stale, endpoint answers "good" and updates
#      the zone -> exit 0, state file written.
#   3. nochg-stale: zone stale, endpoint answers "nochg" but does NOT
#      update the zone -> exit 1, no state file (regression test for
#      the 2026-12-26 stale-AAAA loop).
#   4. nochg-correct: zone stale, endpoint answers "nochg" and the
#      zone now matches -> exit 0.
#   5. bad-response: endpoint answers "badauth" -> exit 1.
#   6. both-families: stale A and AAAA -> one myip= and one myip6=
#      call, both from PVE.
#   7. api-update: token present, stale AAAA -> API list + PUT, zone
#      updated, exit 0. No nic/update call for AAAA.
#   8. api-create: token present, no AAAA record in API listing ->
#      API list + POST, zone updated, exit 0.
#   9. api-failure: token present, API PUT fails -> exit 1, no state
#      file, no nic/update fallback.
#  10. no-token-fallback: token absent, stale AAAA -> legacy nic/update
#      myip6= path (regression guard for older renderers).
#  11. api-trailing-dot: API listing names the apex "bardi.ch."
#      (trailing dot) -> PUT to the existing record, no POST.
#  12. api-duplicates: API listing carries two AAAA records for the
#      apex -> PUT the first, DELETE the second, exit 0.
#
# Usage: sh tests/test_homelab_infomaniak_ddns.sh

set -u

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
SCRIPT="$ROOT/scripts/homelab-infomaniak-ddns.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAIL=0
check() {
    desc=$1; shift
    if "$@"; then
        PASS=$((PASS + 1)); printf 'ok   - %s\n' "$desc"
    else
        FAIL=$((FAIL + 1)); printf 'FAIL - %s\n' "$desc"
    fi
}
grep_q() { grep -q -- "$1" "$2"; }
not_grep_q() { ! grep -q -- "$1" "$2"; }
grep_re() { grep -qE -- "$1" "$2"; }
file_exists() { [ -f "$1" ]; }
file_absent() { [ ! -e "$1" ]; }

# --- Stubs -------------------------------------------------------------
mkdir -p "$WORK/bin" "$WORK/run" "$WORK/state"
cat > "$WORK/bin/dig" <<'EOF'
#!/bin/sh
# dig stub: answer from $ZONE_FILE. Handles:
#   dig +short NS <fqdn>            -> ns11.infomaniak.ch.
#   dig +short CNAME <fqdn> @ns     -> (empty)
#   dig +short A|AAAA <fqdn> @ns    -> address from zone, if present
type=""; fqdn=""
for a in "$@"; do
    case "$a" in
        A|AAAA|NS) type=$a ;;
        @*) ;;
        +*) ;;
        *.ch|*.ch.) fqdn=${a%.} ;;
    esac
done
case "$type" in
    NS) printf 'ns11.infomaniak.ch.\n' ;;
    A|AAAA)
        awk -v f="$fqdn" -v t="$type" '$1 == f && $2 == t {print $3}' "$ZONE_FILE"
        ;;
esac
exit 0
EOF
cat > "$WORK/bin/curl" <<'EOF'
#!/bin/sh
# curl stub: icanhazip -> fixed IPv4 (PVE egress probe); nic/update
# -> $DDNS_RESPONSE, optionally updating $ZONE_FILE when
# $DDNS_APPLY=1; api.infomaniak.com -> $API_RESPONSE (JSON), with
# PUT/POST optionally updating $ZONE_FILE when $DDNS_APPLY=1.
# $API_FAIL=1 makes API writes fail (exit 22, like curl -f on 4xx).
case "$*" in
    *icanhazip.com*)
        printf '82.136.102.212\n'
        exit 0
        ;;
    *api.infomaniak.com*)
        url="$*"
        if printf '%s' "$url" | grep -q -- '-X PUT'; then
            method=PUT
        elif printf '%s' "$url" | grep -q -- '-X POST'; then
            method=POST
        elif printf '%s' "$url" | grep -q -- '-X DELETE'; then
            method=DELETE
        else
            method=GET
        fi
        printf '%s\n' "API $method $url" >> "$CALL_LOG"
        if [ "$method" = "GET" ]; then
            printf '%s\n' "${API_RESPONSE:-{\"data\":[]}}"
            exit 0
        fi
        if [ "${API_FAIL:-0}" = "1" ]; then
            exit 22
        fi
        if [ "$method" = "DELETE" ] && [ "${DDNS_APPLY:-0}" = "1" ]; then
            # The duplicate being deleted is the stale record: drop
            # every AAAA line for the apex except the current one.
            grep -v '^bardi.ch AAAA 2a01:8b81:4802:ff00:be24:11ff:fe76:ad4$' \
                "$ZONE_FILE" > "$ZONE_FILE.tmp" || true
            mv "$ZONE_FILE.tmp" "$ZONE_FILE"
            printf '{"data":{}}\n'
            exit 0
        fi
        if [ "${DDNS_APPLY:-0}" = "1" ]; then
            # Body is the last -d argument; extract type/name/target.
            body=$(printf '%s' "$url" | sed -n 's/.*-d \(.*\)$/\1/p')
            type=$(printf '%s' "$body" | sed -n 's/.*"type":"\([^"]*\)".*/\1/p')
            name=$(printf '%s' "$body" | sed -n 's/.*"name":"\([^"]*\)".*/\1/p')
            target=$(printf '%s' "$body" | sed -n 's/.*"target":"\([^"]*\)".*/\1/p')
            case "$name" in
                "") fqdn=bardi.ch ;;
                *) fqdn="$name.bardi.ch" ;;
            esac
            grep -v "^$fqdn $type " "$ZONE_FILE" > "$ZONE_FILE.tmp" || true
            printf '%s %s %s\n' "$fqdn" "$type" "$target" >> "$ZONE_FILE.tmp"
            mv "$ZONE_FILE.tmp" "$ZONE_FILE"
        fi
        printf '{"data":{"id":42}}\n'
        exit 0
        ;;
    *nic/update*)
        url="$*"
        fqdn=$(printf '%s' "$url" | sed -n 's/.*hostname=\([^&]*\).*/\1/p')
        case "$url" in
            *myip6=*) family=AAAA; ip=$(printf '%s' "$url" | sed -n 's/.*myip6=\([^&]*\).*/\1/p') ;;
            *)        family=A;    ip=$(printf '%s' "$url" | sed -n 's/.*myip=\([^&]*\).*/\1/p') ;;
        esac
        printf '%s\n' "$fqdn $family $ip" >> "$CALL_LOG"
        if [ "${DDNS_APPLY:-0}" = "1" ]; then
            grep -v "^$fqdn $family " "$ZONE_FILE" > "$ZONE_FILE.tmp" || true
            printf '%s %s %s\n' "$fqdn" "$family" "$ip" >> "$ZONE_FILE.tmp"
            mv "$ZONE_FILE.tmp" "$ZONE_FILE"
        fi
        printf '%s\n' "${DDNS_RESPONSE:-good}"
        exit 0
        ;;
esac
exit 1
EOF
cat > "$WORK/bin/ip" <<'EOF'
#!/bin/sh
# ip stub: report vmbr0 addresses like the real host — a ULA first,
# then the global 2... address. The script must pick the 2... one.
printf '    inet6 fd89:7a3b:42c0:0:6e1f:f7ff:fe8d:9510/64 scope global dynamic mngtmpaddr proto kernel_ra \n'
printf '    inet6 2a01:8b81:4802:ff00:6e1f:f7ff:fe8d:9510/64 scope global dynamic mngtmpaddr proto kernel_ra \n'
exit 0
EOF
chmod +x "$WORK/bin/dig" "$WORK/bin/curl" "$WORK/bin/ip"

# --- Fixtures ----------------------------------------------------------
cat > "$WORK/run/ddns.conf" <<'EOF'
ddns_username=testuser
ddns_password=testpass
ddns_topdomain=bardi.ch
ddns_netbird_domain=
EOF
# Same no-token content under a distinct name: run_ddns_api copies its
# fixture over ddns.conf, so scenario 10 needs its own source file.
cp "$WORK/run/ddns.conf" "$WORK/run/ddns.conf.notoken"
cat > "$WORK/run/ddns.conf.token" <<'EOF'
ddns_username=testuser
ddns_password=testpass
ddns_topdomain=bardi.ch
ddns_netbird_domain=
infomaniak_api_token=testtoken123
EOF

# The script hardcodes DDNS_CONF and STATE_DIR; patch via env is not
# supported, so run against a copy with those two paths rewritten.
sed -e "s|^DDNS_CONF=.*|DDNS_CONF=\"$WORK/run/ddns.conf\"|" \
    -e "s|^STATE_DIR=.*|STATE_DIR=\"$WORK/state\"|" \
    "$SCRIPT" > "$WORK/ddns-under-test.sh"

run_ddns() {
    ZONE_FILE=$1 DDNS_RESPONSE=$2 DDNS_APPLY=$3 CALL_LOG="$WORK/calls.log" \
    PATH="$WORK/bin:$PATH" sh "$WORK/ddns-under-test.sh" > "$WORK/out.log" 2>&1
}

# run_ddns_api <zone> <api_response> <apply> <api_fail> <conf>
# Like run_ddns, but with a conf that may carry infomaniak_api_token
# and an API stub response. The script hardcodes DDNS_CONF, so the
# conf is swapped into place before the run.
run_ddns_api() {
    if [ "$5" != "$WORK/run/ddns.conf" ]; then
        cp "$5" "$WORK/run/ddns.conf"
    fi
    ZONE_FILE=$1 API_RESPONSE=$2 DDNS_APPLY=$3 API_FAIL=$4 CALL_LOG="$WORK/calls.log" \
    PATH="$WORK/bin:$PATH" sh "$WORK/ddns-under-test.sh" > "$WORK/out.log" 2>&1
}

# --- Scenario 1: already correct ---------------------------------------
printf 'bardi.ch A 82.136.102.212\nbardi.ch AAAA 2a01:8b81:4802:ff00:6e1f:f7ff:fe8d:9510\n' > "$WORK/zone1"
: > "$WORK/calls.log"; rm -f "$WORK/state/ddns-ipv6.last"
run_ddns "$WORK/zone1" good 0
rc=$?
check "already-correct: exit 0" test $rc -eq 0
check "already-correct: no update call" test ! -s "$WORK/calls.log"
check "already-correct: state file written" file_exists "$WORK/state/ddns-ipv6.last"

# --- Scenario 2: good update -------------------------------------------
printf 'bardi.ch A 82.136.102.212\nbardi.ch AAAA 2a01:8b81:4802:ff00:be24:11ff:fe76:ad4\n' > "$WORK/zone2"
: > "$WORK/calls.log"; rm -f "$WORK/state/ddns-ipv6.last"
run_ddns "$WORK/zone2" good 1
rc=$?
check "good-update: exit 0" test $rc -eq 0
check "good-update: update call made" grep_q 'bardi.ch AAAA 2a01:8b81:4802:ff00:6e1f:f7ff:fe8d:9510' "$WORK/calls.log"
check "good-update: state file written" file_exists "$WORK/state/ddns-ipv6.last"

# --- Scenario 3: nochg but zone still stale (regression) ---------------
printf 'bardi.ch A 82.136.102.212\nbardi.ch AAAA 2a01:8b81:4802:ff00:be24:11ff:fe76:ad4\n' > "$WORK/zone3"
: > "$WORK/calls.log"; rm -f "$WORK/state/ddns-ipv6.last"
run_ddns "$WORK/zone3" nochg 0
rc=$?
check "nochg-stale: exit 1" test $rc -eq 1
check "nochg-stale: no state file" file_absent "$WORK/state/ddns-ipv6.last"
check "nochg-stale: error logged" grep_q 'authoritative DNS still serves' "$WORK/out.log"
check "nochg-stale: full endpoint response logged" grep_q 'RESPONSE=nochg' "$WORK/out.log"

# --- Scenario 4: nochg and zone now matches ----------------------------
printf 'bardi.ch A 82.136.102.212\nbardi.ch AAAA 2a01:8b81:4802:ff00:be24:11ff:fe76:ad4\n' > "$WORK/zone4"
: > "$WORK/calls.log"; rm -f "$WORK/state/ddns-ipv6.last"
run_ddns "$WORK/zone4" nochg 1
rc=$?
check "nochg-correct: exit 0" test $rc -eq 0
check "nochg-correct: state file written" file_exists "$WORK/state/ddns-ipv6.last"

# --- Scenario 5: bad response ------------------------------------------
printf 'bardi.ch A 82.136.102.212\nbardi.ch AAAA 2a01:8b81:4802:ff00:be24:11ff:fe76:ad4\n' > "$WORK/zone5"
: > "$WORK/calls.log"; rm -f "$WORK/state/ddns-ipv6.last"
run_ddns "$WORK/zone5" badauth 0
rc=$?
check "bad-response: exit 1" test $rc -eq 1
check "bad-response: no state file" file_absent "$WORK/state/ddns-ipv6.last"

# --- Scenario 6: both families (pve publishes A and AAAA) --------------
# Stale A and AAAA + good update: exactly one myip= call (IPv4 from
# the PVE egress probe) and one myip6= call (IPv6 from vmbr0).
printf 'bardi.ch A 1.2.3.4\nbardi.ch AAAA 2a01:8b81:4802:ff00:be24:11ff:fe76:ad4\n' > "$WORK/zone6"
: > "$WORK/calls.log"; rm -f "$WORK/state/ddns-ipv6.last"
run_ddns "$WORK/zone6" good 1
rc=$?
check "both-families: exit 0" test $rc -eq 0
check "both-families: exactly two calls" test "$(wc -l < "$WORK/calls.log")" -eq 2
check "both-families: A update from egress probe" grep_q 'bardi.ch A 82.136.102.212' "$WORK/calls.log"
check "both-families: AAAA update from vmbr0" grep_q 'bardi.ch AAAA 2a01:8b81:4802:ff00:6e1f:f7ff:fe8d:9510' "$WORK/calls.log"

# --- Scenario 7: API update (token present, stale AAAA) ----------------
# API listing carries the stale AAAA record (id 42, ttl 60); the PUT
# must target it with the vmbr0 address and no nic/update call for
# AAAA may be made.
printf 'bardi.ch A 82.136.102.212\nbardi.ch AAAA 2a01:8b81:4802:ff00:be24:11ff:fe76:ad4\n' > "$WORK/zone7"
: > "$WORK/calls.log"; rm -f "$WORK/state/ddns-ipv6.last"
run_ddns_api "$WORK/zone7" '{"data":[{"id":42,"type":"AAAA","source":".","target":"2a01:8b81:4802:ff00:be24:11ff:fe76:ad4","ttl":60}]}' 1 0 "$WORK/run/ddns.conf.token"
rc=$?
check "api-update: exit 0" test $rc -eq 0
check "api-update: API list called" grep_re 'API GET .*https://api\.infomaniak\.com/2/zones/bardi\.ch/records' "$WORK/calls.log"
check "api-update: PUT to record id" grep_re 'API PUT .*https://api\.infomaniak\.com/2/zones/bardi\.ch/records/42' "$WORK/calls.log"
check "api-update: PUT carries new address" grep_q '"target":"2a01:8b81:4802:ff00:6e1f:f7ff:fe8d:9510"' "$WORK/calls.log"
check "api-update: no nic/update myip6 call" not_grep_q 'myip6=' "$WORK/calls.log"
check "api-update: state file written" file_exists "$WORK/state/ddns-ipv6.last"

# --- Scenario 8: API create (token present, no AAAA record) ------------
printf 'bardi.ch A 82.136.102.212\n' > "$WORK/zone8"
: > "$WORK/calls.log"; rm -f "$WORK/state/ddns-ipv6.last"
run_ddns_api "$WORK/zone8" '{"data":[{"id":7,"type":"A","source":".","target":"82.136.102.212","ttl":60}]}' 1 0 "$WORK/run/ddns.conf.token"
rc=$?
check "api-create: exit 0" test $rc -eq 0
check "api-create: POST to records collection" grep_re 'API POST .*https://api\.infomaniak\.com/2/zones/bardi\.ch/records' "$WORK/calls.log"
check "api-create: no PUT" not_grep_q 'API PUT' "$WORK/calls.log"
check "api-create: state file written" file_exists "$WORK/state/ddns-ipv6.last"

# --- Scenario 9: API failure (token present, PUT fails) ----------------
printf 'bardi.ch A 82.136.102.212\nbardi.ch AAAA 2a01:8b81:4802:ff00:be24:11ff:fe76:ad4\n' > "$WORK/zone9"
: > "$WORK/calls.log"; rm -f "$WORK/state/ddns-ipv6.last"
run_ddns_api "$WORK/zone9" '{"data":[{"id":42,"type":"AAAA","source":".","target":"2a01:8b81:4802:ff00:be24:11ff:fe76:ad4","ttl":60}]}' 1 1 "$WORK/run/ddns.conf.token"
rc=$?
check "api-failure: exit 1" test $rc -eq 1
check "api-failure: no state file" file_absent "$WORK/state/ddns-ipv6.last"
check "api-failure: no nic/update fallback" not_grep_q 'myip6=' "$WORK/calls.log"

# --- Scenario 10: no-token fallback (legacy nic/update) ----------------
printf 'bardi.ch A 82.136.102.212\nbardi.ch AAAA 2a01:8b81:4802:ff00:be24:11ff:fe76:ad4\n' > "$WORK/zone10"
: > "$WORK/calls.log"; rm -f "$WORK/state/ddns-ipv6.last"
run_ddns_api "$WORK/zone10" '{"data":[]}' 1 0 "$WORK/run/ddns.conf.notoken"
rc=$?
check "no-token-fallback: exit 0" test $rc -eq 0
check "no-token-fallback: nic/update myip6 call" grep_q 'bardi.ch AAAA 2a01:8b81:4802:ff00:6e1f:f7ff:fe8d:9510' "$WORK/calls.log"
check "no-token-fallback: no API call" not_grep_q 'api.infomaniak.com' "$WORK/calls.log"

# --- Scenario 11: API listing uses source "." for the apex --------
# The live API listing carries no "name" field; the apex is
# identified by source "." and written with name "". The lookup
# must find the existing record and PUT it instead of POSTing a
# duplicate (regression test for the 2026-12-27 nameless-record bug).
printf 'bardi.ch A 82.136.102.212\nbardi.ch AAAA 2a01:8b81:4802:ff00:be24:11ff:fe76:ad4\n' > "$WORK/zone11"
: > "$WORK/calls.log"; rm -f "$WORK/state/ddns-ipv6.last"
run_ddns_api "$WORK/zone11" '{"data":[{"id":42,"type":"AAAA","source":".","target":"2a01:8b81:4802:ff00:be24:11ff:fe76:ad4","ttl":60}]}' 1 0 "$WORK/run/ddns.conf.token"
rc=$?
check "api-source-apex: exit 0" test $rc -eq 0
check "api-source-apex: PUT to record id" grep_re 'API PUT .*https://api\.infomaniak\.com/2/zones/bardi\.ch/records/42' "$WORK/calls.log"
check "api-source-apex: PUT uses empty apex name" grep_q '"name":""' "$WORK/calls.log"
check "api-source-apex: no POST" not_grep_q 'API POST' "$WORK/calls.log"
check "api-source-apex: state file written" file_exists "$WORK/state/ddns-ipv6.last"

# --- Scenario 12: API listing carries duplicate AAAA records ---------
# Two AAAA records for the apex (the 2026-12-27 duplicate): PUT the
# first, DELETE the second, and converge to a single current record.
printf 'bardi.ch A 82.136.102.212\nbardi.ch AAAA 2a01:8b81:4802:ff00:be24:11ff:fe76:ad4\nbardi.ch AAAA 2a01:8b81:4802:ff00:6e1f:f7ff:fe8d:9510\n' > "$WORK/zone12"
: > "$WORK/calls.log"; rm -f "$WORK/state/ddns-ipv6.last"
run_ddns_api "$WORK/zone12" '{"data":[{"id":42,"type":"AAAA","source":".","target":"2a01:8b81:4802:ff00:be24:11ff:fe76:ad4","ttl":60},{"id":43,"type":"AAAA","source":".","target":"2a01:8b81:4802:ff00:6e1f:f7ff:fe8d:9510","ttl":60}]}' 1 0 "$WORK/run/ddns.conf.token"
rc=$?
check "api-duplicates: exit 0" test $rc -eq 0
check "api-duplicates: PUT first record" grep_re 'API PUT .*https://api\.infomaniak\.com/2/zones/bardi\.ch/records/42' "$WORK/calls.log"
check "api-duplicates: DELETE duplicate record" grep_re 'API DELETE .*https://api\.infomaniak\.com/2/zones/bardi\.ch/records/43' "$WORK/calls.log"
check "api-duplicates: no POST" not_grep_q 'API POST' "$WORK/calls.log"
check "api-duplicates: state file written" file_exists "$WORK/state/ddns-ipv6.last"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
