#!/usr/bin/env bash
# Stubbed tests for scripts/wg-rotate-peer.sh (issue #13).
# No real WireGuard keys or SOPS: wg and sops are fakes. The fake sops
# treats the "encrypted" file as plain YAML (identity transform), so the
# PSK replacement logic is exercised directly.
set -uo pipefail

SCRIPT="$(cd "$(dirname "$0")/.." && pwd)/scripts/wg-rotate-peer.sh"
PASS=0; FAIL=0

check() { # check <desc> <condition...>
  local desc="$1"; shift
  if "$@"; then PASS=$((PASS+1)); echo "ok - $desc"; else FAIL=$((FAIL+1)); echo "FAIL - $desc"; fi
}

# Fake wg: deterministic keypairs derived from a counter file.
# genkey -> "PRIV-<n>", pubkey -> "PUB-<n>" (44-char base64-ish), genpsk -> "PSK-<n>".
make_fake_wg() {
  cat > "$TMP/wg" <<EOF
#!/usr/bin/env bash
COUNTER_FILE="$TMP/wg-counter"
n=\$(cat "\$COUNTER_FILE" 2>/dev/null || echo 0); n=\$((n+1)); echo "\$n" > "\$COUNTER_FILE"
case "\$1" in
  genkey) printf 'PRIV-%s\n' "\$n" ;;
  pubkey) read -r k; printf 'PUB-%sAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=\n' "\${k#PRIV-}" ;;
  genpsk) printf 'PSK-%s\n' "\$n" ;;
esac
EOF
  chmod +x "$TMP/wg"
}

# Fake sops: identity transform. -d prints the file; -e copies the
# positional file argument to stdout (the script passes the plain file
# as the last argument, not via stdin).
make_fake_sops() {
  cat > "$TMP/sops" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  -d|-e) cat "${@: -1}" ;;
esac
EOF
  chmod +x "$TMP/sops"
}

setup() {
  TMP="$(mktemp -d)"
  WG_ROOT="$TMP/wireguard"
  mkdir -p "$WG_ROOT/input" "$WG_ROOT/keys/clients" "$WG_ROOT/output/clients"
  printf 'name\tos\tiface\tmode\tlan\tenabled\n' > "$WG_ROOT/input/clients.tsv"
  printf 'omen-julie\twindows\twg7\tfull\t1\t1\n' >> "$WG_ROOT/input/clients.tsv"
  printf 'phone-julie\tandroid\twgs1\tsplit\t0\t1\n' >> "$WG_ROOT/input/clients.tsv"
  # Pre-existing key material: omen-julie has a local keypair, phone-julie is BYOK.
  printf 'PRIV-OLD-OMEN\n' > "$WG_ROOT/keys/clients/omen-julie.key"
  printf 'T0xELU9NRU4AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=\n' > "$WG_ROOT/keys/clients/omen-julie.pub"
  printf 'T0xELVBIT05FAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=\n' > "$WG_ROOT/keys/clients/phone-julie.pub"
  printf 'stale conf\n' > "$WG_ROOT/output/clients/omen-julie.conf"
  printf 'pubkey\tname\tiface\tipv4\tipv6\taccess\tlan\n' > "$WG_ROOT/output/peer-map.tsv"
  printf 'T0xELU9NRU4AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=\tomen-julie\twg7\t10.101.0.5\tfd89:7a3b:42c0:101::5\tfull\t1\n' >> "$WG_ROOT/output/peer-map.tsv"
  printf 'T0xELVBIT05FAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=\tphone-julie\twgs1\t10.101.1.9\tfd89:7a3b:42c0:101::9\tsplit\t0\n' >> "$WG_ROOT/output/peer-map.tsv"
  SECRETS_FILE="$TMP/secrets.enc.yaml"
  printf 'wireguard_psk_omen_julie: PSK-OLD-OMEN\nwireguard_psk_phone_julie: PSK-OLD-PHONE\n' > "$SECRETS_FILE"
  make_fake_wg
  make_fake_sops
  REVOKED_PUBKEYS="$TMP/revoked-pubkeys.txt"
  export WG_ROOT REVOKED_PUBKEYS SECRETS_FILE SOPS_BIN="$TMP/sops" SOPS_AGE_PUBKEY_EXPECTED="age1test" WG_BIN="$TMP/wg"
}

run_rotate() { # run_rotate <name> [PUBKEY=...] [REASON=...]
  local name="$1"; shift
  env NAME="$name" "$@" "$SCRIPT" > "$TMP/out.log" 2>&1
  RC=$?
}

fp_of() { printf '%s' "$1" | sha256sum | cut -c1-16; }

# --- 1. Server-generated peer rotation --------------------------------------
setup
run_rotate omen-julie REASON="compromised laptop"
check "server-generated rotation exits 0" test "$RC" -eq 0
check "old key fingerprint blocked" grep -qE "^$(fp_of 'T0xELU9NRU4AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=')([[:space:]]|$)" "$REVOKED_PUBKEYS"
check "rotation reason recorded" grep -q "omen-julie rotated — compromised laptop" "$REVOKED_PUBKEYS"
check "new private key installed" test -s "$WG_ROOT/keys/clients/omen-julie.key"
check "new pubkey differs from old" test "$(cat "$WG_ROOT/keys/clients/omen-julie.pub")" != "T0xELU9NRU4AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
check "TSV row preserved" grep -q $'^omen-julie\twindows\twg7\tfull\t1\t1$' "$WG_ROOT/input/clients.tsv"
check "stale client conf shredded" test ! -e "$WG_ROOT/output/clients/omen-julie.conf"
check "PSK replaced in SOPS" grep -q '^wireguard_psk_omen_julie: PSK-' "$SECRETS_FILE"
# shellcheck disable=SC2016 # $1 is expanded by the inner bash -c
check "old PSK gone" bash -c '! grep -q PSK-OLD-OMEN "$1"' _ "$SECRETS_FILE"
check "unrelated peer PSK untouched" grep -q '^wireguard_psk_phone_julie: PSK-OLD-PHONE$' "$SECRETS_FILE"
check "unrelated peer pubkey untouched" grep -q '^T0xELVBIT05FAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=' "$WG_ROOT/keys/clients/phone-julie.pub"
check "unrelated peer TSV row untouched" grep -q $'^phone-julie\tandroid\twgs1\tsplit\t0\t1$' "$WG_ROOT/input/clients.tsv"
check "no duplicate PSK entry" test "$(grep -c '^wireguard_psk_omen_julie:' "$SECRETS_FILE")" -eq 1

# --- 2. BYOK rotation with supplied PUBKEY ----------------------------------
setup
run_rotate phone-julie PUBKEY="TkVXLVBIT05FAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
check "BYOK rotation exits 0" test "$RC" -eq 0
check "BYOK old key blocked" grep -qE "^$(fp_of 'T0xELVBIT05FAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=')([[:space:]]|$)" "$REVOKED_PUBKEYS"
check "BYOK new pubkey installed" grep -q '^TkVXLVBIT05FAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=' "$WG_ROOT/keys/clients/phone-julie.pub"
check "BYOK still has no private key" test ! -e "$WG_ROOT/keys/clients/phone-julie.pub.key"
# shellcheck disable=SC2016 # $1 is expanded by the inner bash -c
check "BYOK PSK replaced" bash -c '! grep -q PSK-OLD-PHONE "$1"' _ "$SECRETS_FILE"

# --- 3. Refusals -------------------------------------------------------------
setup
run_rotate ghost
check "unknown peer refused" test "$RC" -ne 0
run_rotate omen-julie PUBKEY="not-a-key"
check "malformed PUBKEY refused" test "$RC" -ne 0
check "malformed PUBKEY leaves old key in place" grep -q '^T0xELU9NRU4AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=' "$WG_ROOT/keys/clients/omen-julie.pub"
run_rotate omen-julie PUBKEY="T0xELVBIT05FAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
check "duplicate active key refused" test "$RC" -ne 0
run_rotate omen-julie
check "first rotation ok" test "$RC" -eq 0
run_rotate omen-julie PUBKEY="T0xELU9NRU4AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
check "re-using blocked old key refused" test "$RC" -ne 0

echo
echo "PASS=$PASS FAIL=$FAIL"
[[ "$FAIL" -eq 0 ]]
