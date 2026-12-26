#!/usr/bin/env bash
# Stubbed tests for scripts/acme-issue.sh lineage handling (issue #27).
# No real ACME issuance: acme.sh and openssl are fakes. The script's
# validate_cert() is exercised via a fake openssl that reports a valid
# cert/key pair for the expected algorithm, so the issuance order and
# inventory cross-check are what is under test.
set -uo pipefail

SCRIPT="$(cd "$(dirname "$0")/.." && pwd)/scripts/acme-issue.sh"
PASS=0; FAIL=0

check() { # check <desc> <condition...>
  local desc="$1"; shift
  if "$@"; then PASS=$((PASS+1)); echo "ok - $desc"; else FAIL=$((FAIL+1)); echo "FAIL - $desc"; fi
}

setup() {
  TMP="$(mktemp -d)"
  CALLS="$TMP/calls.log"
  : > "$CALLS"
  mkdir -p "$TMP/acme/bardi.ch" "$TMP/acme/bardi.ch_ecc"
  # Fake acme.sh: records --issue calls (keylength + order) and serves
  # a canned --list. ISSUE_MODE controls whether --issue "succeeds".
  cat > "$TMP/acme/acme.sh" <<EOF
#!/usr/bin/env bash
echo "acme.sh \$*" >> "$CALLS"
case "\$*" in
  *--set-default-ca*) exit 0 ;;
  *--list*)
    if [ "\${LIST_MODE:-both}" = "both" ]; then
      printf 'Main_Domain  KeyLength  SAN_Domains\\nbardi.ch  "4096"  *.bardi.ch\\nbardi.ch  "ec-256"  *.bardi.ch\\n'
    elif [ "\${LIST_MODE:-both}" = "ecc-only" ]; then
      printf 'Main_Domain  KeyLength  SAN_Domains\\nbardi.ch  "ec-256"  *.bardi.ch\\n'
    fi
    exit 0 ;;
  *--issue*)
    if [ "\${ISSUE_MODE:-ok}" != "ok" ]; then exit 1; fi
    # Simulate acme.sh writing the lineage files for the requested key type.
    case "\$*" in
      *"--keylength 4096"*) touch "\${ACME_HOME}/bardi.ch/fullchain.cer" ;;
      *"--keylength ec-256"*) touch "\${ACME_HOME}/bardi.ch_ecc/fullchain.cer" ;;
    esac
    exit 0 ;;
esac
exit 0
EOF
  chmod +x "$TMP/acme/acme.sh"
  # Fake openssl: validate_cert() probes. Report a valid, unexpired
  # cert with the right SANs and algorithm for whichever lineage is
  # being validated (distinguished by the -in path).
  cat > "$TMP/openssl" <<'EOF'
#!/usr/bin/env bash
# Extract -in path.
IN=""; prev=""
for a in "$@"; do [ "$prev" = "-in" ] && IN="$a"; prev="$a"; done
case "$*" in
  *"-checkend"*) exit 0 ;;
  *"-ext subjectAltName"*) printf 'X509v3 Subject Alternative Name: \n    DNS:bardi.ch, DNS:*.bardi.ch, DNS:*.lan.bardi.ch\n'; exit 0 ;;
  *"-pubkey"*) printf '%s\n' '-----BEGIN PUBLIC KEY-----' 'FAKE' '-----END PUBLIC KEY-----'; exit 0 ;;
  *"-pubout"*) printf '%s\n' '-----BEGIN PUBLIC KEY-----' 'FAKE' '-----END PUBLIC KEY-----'; exit 0 ;;
  *"-text"*)
    case "$IN" in
      *_ecc/*) printf '%s\n' 'Public Key Algorithm: id-ecPublicKey' ;;
      *) printf '%s\n' 'Public-Key: (4096 bit)' ;;
    esac
    exit 0 ;;
  *"-enddate"*) printf 'notAfter=Jan  1 20:00:00 2030 GMT\n'; exit 0 ;;
  *"-fingerprint"*) printf 'SHA256 Fingerprint=AA:BB\n'; exit 0 ;;
  *"-subject"*) printf 'subject=CN = bardi.ch\n'; exit 0 ;;
  *"-issuer"*) printf 'issuer=C = US, O = Lets Encrypt\n'; exit 0 ;;
  *"-noout"*) exit 0 ;;
esac
exit 0
EOF
  chmod +x "$TMP/openssl"
  # Fake flock: no-op (single-flight lock is not under test).
  printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP/flock"
  chmod +x "$TMP/flock"
  # Fake date: GNU date is required by the script; delegate to real date.
  ln -sf "$(command -v date)" "$TMP/date"
  # Touch lineage files so validate_cert sees them.
  touch "$TMP/acme/bardi.ch/fullchain.cer" "$TMP/acme/bardi.ch/bardi.ch.key"
  touch "$TMP/acme/bardi.ch_ecc/fullchain.cer" "$TMP/acme/bardi.ch_ecc/bardi.ch.key"
}

RC=0
run_issue() { # run_issue <issue_mode> <list_mode>; sets RC
  PATH="$TMP:$PATH" ACME_HOME="$TMP/acme" ACME_BIN="$TMP/acme/acme.sh" \
    ISSUE_MODE="$1" LIST_MODE="$2" VERBOSE=0 \
    sh "$SCRIPT" >"$TMP/out.log" 2>&1
  RC=$?
}

# 1. Valid lineages: no issuance, inventory check passes.
setup
run_issue ok both
check "valid lineages: exit 0" test "$RC" -eq 0
check "valid lineages: no --issue calls" bash -c "! grep -q -- '--issue' '$CALLS'"

# 2. Missing RSA cert: RSA issued first, with --keylength 4096.
setup
rm "$TMP/acme/bardi.ch/fullchain.cer"
run_issue ok both
check "missing RSA: exit 0" test "$RC" -eq 0
check "missing RSA: RSA issued with 4096" grep -q -- '--keylength 4096' "$CALLS"
check "missing RSA: ECC not issued" bash -c "! grep -q 'ec-256' '$CALLS'"

# 3. Missing ECC cert: ECC issued with explicit --keylength ec-256.
setup
rm "$TMP/acme/bardi.ch_ecc/fullchain.cer"
run_issue ok both
check "missing ECC: exit 0" test "$RC" -eq 0
check "missing ECC: ECC issued with ec-256" grep -q -- '--keylength ec-256' "$CALLS"

# 4. Both missing: RSA issuance precedes ECC issuance (order is normative).
setup
rm "$TMP/acme/bardi.ch/fullchain.cer" "$TMP/acme/bardi.ch_ecc/fullchain.cer"
run_issue ok both
check "both missing: exit 0" test "$RC" -eq 0
RSA_LINE=$(grep -n -- '--keylength 4096' "$CALLS" | head -1 | cut -d: -f1)
ECC_LINE=$(grep -n -- '--keylength ec-256' "$CALLS" | head -1 | cut -d: -f1)
check "both missing: RSA issued before ECC" bash -c "[ -n '$RSA_LINE' ] && [ -n '$ECC_LINE' ] && [ '$RSA_LINE' -lt '$ECC_LINE' ]"

# 5. Inventory missing RSA: fail even though files validate.
setup
run_issue ok ecc-only
check "inventory missing RSA: exit non-zero" test "$RC" -ne 0

echo
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
