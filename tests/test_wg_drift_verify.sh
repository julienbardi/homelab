#!/usr/bin/env bash
# Stubbed tests for scripts/wg-drift-verify.sh (issue #15, PR 1).
# No real WireGuard: wg is a fake serving a canned `show all dump`
# from $WG_DUMP_FILE. Intent fixtures mirror the real TSV schemas:
#   wg-interfaces.tsv: iface host port mtu v4 v6 enabled
#   clients.tsv:       name os iface mode lan enabled
#   peer-map.tsv:      pubkey name iface ipv4 ipv6 access lan
set -uo pipefail

SCRIPT="$(cd "$(dirname "$0")/.." && pwd)/scripts/wg-drift-verify.sh"
PASS=0; FAIL=0

check() { # check <desc> <condition...>
  local desc="$1"; shift
  if "$@"; then PASS=$((PASS+1)); echo "ok - $desc"; else FAIL=$((FAIL+1)); echo "FAIL - $desc"; fi
}

# Fake wg: `show all dump` cats the canned dump file; WG_DUMP_FAIL=1
# makes it exit non-zero (verification-unavailable path).
make_fake_wg() {
  cat > "$TMP/wg" <<'EOF'
#!/usr/bin/env bash
if [[ "${WG_DUMP_FAIL:-0}" == "1" ]]; then exit 1; fi
cat "$WG_DUMP_FILE"
EOF
  chmod +x "$TMP/wg"
}

setup() {
  TMP="$(mktemp -d)"
  WG_ROOT="$TMP/wireguard"
  mkdir -p "$WG_ROOT/input" "$WG_ROOT/output"
  {
    printf 'iface\thost\tport\tmtu\tv4\tv6\tenabled\n'
    printf 'wg7\tnas\t51427\t1420\t10.7.0.1/24\tfd89:7a3b:42c0:7::1/64\t1\n'
    printf 'wgs1\trouter\t51819\t1420\t10.101.0.1/24\tfd89:7a3b:42c0:101::1/64\t1\n'
  } > "$WG_ROOT/input/wg-interfaces.tsv"
  {
    printf 'name\tos\tiface\tmode\tlan\tenabled\n'
    printf 'omen-julie\twindows\twg7\tfull\t1\t1\n'
    printf 'phone-julie\tandroid\twgs1\tsplit\t0\t1\n'
    printf 'win-router\twindows\twgs1\tfull\t1\t1\n'
  } > "$WG_ROOT/input/clients.tsv"
  {
    printf 'pubkey\tname\tiface\tipv4\tipv6\taccess\tlan\n'
    printf 'PUB-OMEN\tomen-julie\twg7\t10.7.0.5\tfd89:7a3b:42c0:7::5\tfull\t1\n'
    printf 'PUB-PHONE\tphone-julie\twgs1\t10.101.0.9\tfd89:7a3b:42c0:101::9\tsplit\t0\n'
    printf 'PUB-WIN\twin-router\twgs1\t10.101.0.11\tfd89:7a3b:42c0:101::11\tfull\t1\n'
  } > "$WG_ROOT/output/peer-map.tsv"
  # Canned runtime dump: interface headers (5 fields, fwmark) + peers.
  # omen-julie (last Windows full peer on wg7) and win-router (only
  # Windows full peer on wgs1) own LAN_NET/LAN6_NET (generator rule:
  # one owner per interface). Kernel renders IPv6 unpadded and without
  # spaces after commas; the verifier must normalize before comparing.
  WG_DUMP_FILE="$TMP/dump.txt"
  cat > "$WG_DUMP_FILE" <<'EOF'
wg7	PUB-SERVER-WG7	(none)	(none)	(none)
wg7	PUB-OMEN	PSK	(none)	10.7.0.5/32,fd89:7a3b:42c0:7::5/128,10.89.12.0/24,fd89:7a3b:42c0::/64	0	0	0	0
wgs1	PUB-SERVER-WGS1	(none)	(none)	(none)
wgs1	PUB-PHONE	PSK	(none)	10.101.0.9/32, fd89:7a3b:42c0:101::9/128	0	0	0	0
wgs1	PUB-WIN	PSK	(none)	10.101.0.11/32, fd89:7a3b:42c0:101::11/128, 10.89.12.0/24, fd89:7a3b:42c0::/64	0	0	0	0
wt0	PUB-NETBIRD	PSK	(none)	10.89.12.0/24	0	0	0	0
EOF
  make_fake_wg
  REVOKED_PUBKEYS="$TMP/revoked-pubkeys.txt"
  export WG_ROOT REVOKED_PUBKEYS WG_DUMP_FILE WG_BIN="$TMP/wg" \
         LAN_NET="10.89.12.0/24" LAN6_NET="fd89:7a3b:42c0::/64"
  unset WG_DUMP_FAIL
}

run_verify() {
  env WG_DUMP_FAIL="${WG_DUMP_FAIL:-0}" "$SCRIPT" > "$TMP/out.log" 2>&1
  RC=$?
}

# --- 1. Converged ------------------------------------------------------------
setup
run_verify
check "converged runtime exits 0" test "$RC" -eq 0
check "converged message printed" grep -q "matches compiled intent" "$TMP/out.log"

# --- 2. Missing peer ---------------------------------------------------------
setup
sed -i '/^wg7\tPUB-OMEN/d' "$WG_DUMP_FILE"
run_verify
check "missing peer exits 1" test "$RC" -eq 1
check "missing-peer finding names pubkey+iface" grep -q "missing-peer pubkey=PUB-OMEN iface=wg7" "$TMP/out.log"
check "remediation command printed" grep -q "Fix with: sudo make wg-generate" "$TMP/out.log"

# --- 3. Extra peer -----------------------------------------------------------
setup
printf 'wg7\tPUB-ROGUE\tPSK\t(none)\t10.7.0.99/32, fd89:7a3b:42c0:7::99/128\t0\t0\t0\t0\n' >> "$WG_DUMP_FILE"
run_verify
check "extra peer exits 1" test "$RC" -eq 1
check "extra-peer finding printed" grep -q "extra-peer pubkey=PUB-ROGUE iface=wg7" "$TMP/out.log"

# --- 4. Wrong interface ------------------------------------------------------
setup
sed -i 's/^wg7\tPUB-OMEN/wgs1\tPUB-OMEN/' "$WG_DUMP_FILE"
run_verify
check "wrong interface exits 1" test "$RC" -eq 1
check "wrong-interface finding printed" grep -q "wrong-interface pubkey=PUB-OMEN expected=wg7 actual=wgs1" "$TMP/out.log"

# --- 5. AllowedIPs mismatch (Windows full-tunnel LAN suffix) -----------------
setup
sed -i '/^wgs1\tPUB-WIN/s|, 10.89.12.0/24, fd89:7a3b:42c0::/64||' "$WG_DUMP_FILE"
run_verify
check "AllowedIPs mismatch exits 1" test "$RC" -eq 1
check "allowedips-mismatch finding printed" grep -q "allowedips-mismatch pubkey=PUB-WIN" "$TMP/out.log"

# --- 5b. Undeclared interface (e.g. NetBird wt0) is out of scope --------------
setup
run_verify
check "undeclared interface peers are ignored" test "$RC" -eq 0
# shellcheck disable=SC2016
check "no extra-peer finding for wt0" bash -c '! grep -q "extra-peer pubkey=PUB-NETBIRD" "$1"' _ "$TMP/out.log"

# --- 6. Revoked key still live ----------------------------------------------
setup
printf '%s  2026-12-26T00:00:00Z  PUB-OMEN revoked\n' "$(printf '%s' 'PUB-OMEN' | sha256sum | cut -c1-16)" > "$REVOKED_PUBKEYS"
run_verify
check "revoked live peer exits 1" test "$RC" -eq 1
check "revoked-peer-live finding printed" grep -q "revoked-peer-live pubkey=PUB-OMEN" "$TMP/out.log"

# --- 7. Verification unavailable --------------------------------------------
setup
WG_DUMP_FAIL=1 run_verify
check "wg failure exits 2 (not drift)" test "$RC" -eq 2
setup
rm "$WG_ROOT/output/peer-map.tsv"
run_verify
check "missing peer-map exits 2" test "$RC" -eq 2

# --- 8. Read-only: intent files untouched ------------------------------------
setup
before="$(find "$WG_ROOT" -type f -exec sha256sum {} + | sort)"
run_verify
after="$(find "$WG_ROOT" -type f -exec sha256sum {} + | sort)"
check "verification does not modify intent files" test "$before" = "$after"

echo
echo "PASS=$PASS FAIL=$FAIL"
[[ "$FAIL" -eq 0 ]]
