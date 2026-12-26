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
# $DDNS_APPLY=1.
case "$*" in
    *icanhazip.com*)
        printf '82.136.102.212\n'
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

# The script hardcodes DDNS_CONF and STATE_DIR; patch via env is not
# supported, so run against a copy with those two paths rewritten.
sed -e "s|^DDNS_CONF=.*|DDNS_CONF=\"$WORK/run/ddns.conf\"|" \
    -e "s|^STATE_DIR=.*|STATE_DIR=\"$WORK/state\"|" \
    "$SCRIPT" > "$WORK/ddns-under-test.sh"

run_ddns() {
    ZONE_FILE=$1 DDNS_RESPONSE=$2 DDNS_APPLY=$3 CALL_LOG="$WORK/calls.log" \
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

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
