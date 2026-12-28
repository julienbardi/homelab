#!/usr/bin/env bash
# Stubbed tests for scripts/wg-add-peer.sh, scripts/wg-add-peer-pubkey.sh
# and scripts/wg-revoke-peer.sh. No real WireGuard keys or SOPS: wg and
# sops are fakes. The fake sops treats the "encrypted" file as plain YAML
# (identity transform), so the PSK provisioning/removal logic is exercised
# directly.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ADD="$ROOT/scripts/wg-add-peer.sh"
ADD_PUBKEY="$ROOT/scripts/wg-add-peer-pubkey.sh"
REVOKE="$ROOT/scripts/wg-revoke-peer.sh"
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

run_script() { # run_script <script> <env assignments...>
  local script="$1"; shift
  env "$@" "$script" > "$TMP/out.log" 2>&1
  RC=$?
}

fp_of() { printf '%s' "$1" | sha256sum | cut -c1-16; }

# --- 1. wg-add-peer: enroll a new server-generated peer ---------------------
setup
run_script "$ADD" NAME=new-laptop OS=linux IFACE=wg7 MODE=split LAN=0
check "add-peer exits 0" test "$RC" -eq 0
check "add-peer appends TSV row" grep -q $'^new-laptop\tlinux\twg7\tsplit\t0\t1$' "$WG_ROOT/input/clients.tsv"
check "add-peer provisions PSK in SOPS" grep -q '^wireguard_psk_new_laptop: PSK-' "$SECRETS_FILE"
check "add-peer leaves existing PSKs untouched" grep -q '^wireguard_psk_omen_julie: PSK-OLD-OMEN$' "$SECRETS_FILE"
check "add-peer does not generate key material (wg-generate does)" test ! -e "$WG_ROOT/keys/clients/new-laptop.key"
run_script "$ADD" NAME=new-laptop
check "duplicate enrollment refused" test "$RC" -ne 0

# --- 2. wg-add-peer-pubkey: BYOK enrollment ---------------------------------
setup
run_script "$ADD_PUBKEY" NAME=byok-peer PUBKEY="TkVXLVBIT05FAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=" OS=windows IFACE=wg7 MODE=full LAN=1
check "add-peer-pubkey exits 0" test "$RC" -eq 0
check "add-peer-pubkey stores pubkey" grep -q '^TkVXLVBIT05FAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=$' "$WG_ROOT/keys/clients/byok-peer.pub"
check "add-peer-pubkey creates no private key" test ! -e "$WG_ROOT/keys/clients/byok-peer.key"
check "add-peer-pubkey appends TSV row" grep -q $'^byok-peer\twindows\twg7\tfull\t1\t1$' "$WG_ROOT/input/clients.tsv"
check "add-peer-pubkey provisions PSK in SOPS" grep -q '^wireguard_psk_byok_peer: PSK-' "$SECRETS_FILE"

# --- 3. wg-add-peer-pubkey: refusals ----------------------------------------
setup
run_script "$ADD_PUBKEY" NAME=bad PUBKEY="not-a-key"
check "malformed PUBKEY refused" test "$RC" -ne 0
run_script "$ADD_PUBKEY" NAME=dup PUBKEY="T0xELU9NRU4AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
check "already-active key refused" test "$RC" -ne 0
printf '%s  2026-12-28T00:00:00Z  compromised\n' "$(fp_of 'TkVXLVBIT05FAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=')" > "$REVOKED_PUBKEYS"
run_script "$ADD_PUBKEY" NAME=revoked PUBKEY="TkVXLVBIT05FAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
check "revoked key refused" test "$RC" -ne 0
check "refusals leave TSV unchanged" test "$(grep -c '^' "$WG_ROOT/input/clients.tsv")" -eq 3

# --- 4. wg-revoke-peer: revoke a server-generated peer ----------------------
setup
run_script "$REVOKE" NAME=omen-julie REASON="compromised laptop"
check "revoke exits 0" test "$RC" -eq 0
check "revoke blocks old key fingerprint" grep -qE "^$(fp_of 'T0xELU9NRU4AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=')([[:space:]]|$)" "$REVOKED_PUBKEYS"
check "revoke records reason" grep -q "omen-julie — compromised laptop" "$REVOKED_PUBKEYS"
# shellcheck disable=SC2016
check "revoke removes TSV row" bash -c '! grep -q "^omen-julie" "$1"' _ "$WG_ROOT/input/clients.tsv"
check "revoke shreds private key" test ! -e "$WG_ROOT/keys/clients/omen-julie.key"
check "revoke shreds public key" test ! -e "$WG_ROOT/keys/clients/omen-julie.pub"
check "revoke shreds client conf" test ! -e "$WG_ROOT/output/clients/omen-julie.conf"
# shellcheck disable=SC2016
check "revoke drops PSK from SOPS" bash -c '! grep -q "^wireguard_psk_omen_julie:" "$1"' _ "$SECRETS_FILE"
check "revoke leaves other PSKs untouched" grep -q '^wireguard_psk_phone_julie: PSK-OLD-PHONE$' "$SECRETS_FILE"
check "revoke leaves other peers untouched" grep -q $'^phone-julie\tandroid\twgs1\tsplit\t0\t1$' "$WG_ROOT/input/clients.tsv"

# --- 5. wg-revoke-peer: BYOK peer (pubkey only) and unknown peer ------------
setup
run_script "$REVOKE" NAME=phone-julie
check "BYOK revoke exits 0" test "$RC" -eq 0
check "BYOK revoke blocks fingerprint" grep -qE "^$(fp_of 'T0xELVBIT05FAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=')([[:space:]]|$)" "$REVOKED_PUBKEYS"
run_script "$REVOKE" NAME=ghost
check "unknown peer refused" test "$RC" -ne 0

echo
echo "PASS=$PASS FAIL=$FAIL"
[[ "$FAIL" -eq 0 ]]
