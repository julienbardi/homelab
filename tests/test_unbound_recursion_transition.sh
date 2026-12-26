#!/usr/bin/env bash
# Stubbed tests for scripts/unbound-recursion-transition.sh.
# No production DNS is touched: unbound-control and dig are fakes.
set -uo pipefail

SCRIPT="$(cd "$(dirname "$0")/.." && pwd)/scripts/unbound-recursion-transition.sh"
PASS=0; FAIL=0

setup() {
  TMP="$(mktemp -d)"
  CALLS="$TMP/calls.log"
  : > "$CALLS"
  # Fake unbound-control: state file holds "on" or "off".
  cat > "$TMP/unbound-control" <<EOF
#!/usr/bin/env bash
echo "unbound-control \$*" >> "$CALLS"
# args: -c <conf> <cmd>
cmd="\${@: -1}"
case "\$cmd" in
  list_forwards)
    if [ "\$(cat "$TMP/state")" = "on" ]; then
      echo "forward-addr: 9.9.9.9"
      echo "forward-addr: 1.1.1.1"
    fi
    ;;
  forward_off) echo off > "$TMP/state" ;;
  forward_on)  echo on  > "$TMP/state" ;;
  *) exit 1 ;;
esac
EOF
  # Fake dig: behaviour selected by DIG_MODE env var.
  cat > "$TMP/dig" <<EOF
#!/usr/bin/env bash
echo "dig \$*" >> "$CALLS"
case "\$*" in
  *cloudflare.com*)
    case "\$DIG_MODE" in
      good) printf ';; flags: qr rd ra ad\\ncloudflare.com. 300 IN A 104.21.0.1\\ncloudflare.com. 300 IN RRSIG A 8 3 300\\n' ;;
      no-rrsig) printf ';; flags: qr rd ra ad\\ncloudflare.com. 300 IN A 104.21.0.1\\n' ;;
      no-ad) printf ';; flags: qr rd ra\\ncloudflare.com. 300 IN A 104.21.0.1\\ncloudflare.com. 300 IN RRSIG A 8 3 300\\n' ;;
      no-a) printf ';; flags: qr rd ra ad\\n;; ANSWER: 0\\n' ;;
    esac
    ;;
  *dnssec-failed.org*)
    case "\$DIG_MODE" in
      good|no-rrsig|no-ad|no-a) printf ';; flags: qr rd ra\\n;; status: SERVFAIL\\n' ;;
      bad-not-servfail) printf ';; flags: qr rd ra\\n;; status: NOERROR\\n' ;;
    esac
    ;;
esac
EOF
  chmod +x "$TMP/unbound-control" "$TMP/dig"
  echo on > "$TMP/state"
}

run_transition() {
  UNBOUND_CONTROL="$TMP/unbound-control" \
  UNBOUND_CONF=/etc/unbound/unbound.conf \
  DIG="$TMP/dig" \
  UNBOUND_PORT=15335 \
  LOCK_FILE="$TMP/lock" \
  DIG_MODE="${DIG_MODE:-good}" \
  bash "$SCRIPT" > "$TMP/out.log" 2>&1
  echo $?
}

check() { # name expected actual
  if [[ "$2" == "$3" ]]; then PASS=$((PASS+1)); echo "ok - $1"; else FAIL=$((FAIL+1)); echo "FAIL - $1 (expected $2, got $3)"; fi
}

# 1. Forwarding already off -> no-op, exit 0, no forward_off/on calls.
setup; echo off > "$TMP/state"
rc=$(run_transition)
check "already-off exits 0" 0 "$rc"
check "already-off makes no forward_off/on calls" 0 "$(grep -cE 'forward_(off|on)' "$CALLS" || true)"

# 2. Healthy recursion -> forward_off, stays off, exit 0.
setup; DIG_MODE=good rc=$(run_transition)
check "healthy exits 0" 0 "$rc"
check "healthy leaves forwarding off" off "$(cat "$TMP/state")"
check "healthy calls forward_off once" 1 "$(grep -c 'forward_off' "$CALLS" || true)"
check "healthy never calls forward_on" 0 "$(grep -c 'forward_on' "$CALLS" || true)"

# 3. Missing RRSIG -> restore forwarding, exit 1.
setup; DIG_MODE=no-rrsig rc=$(run_transition)
check "no-rrsig exits 1" 1 "$rc"
check "no-rrsig restores forwarding" on "$(cat "$TMP/state")"

# 4. Missing AD flag -> restore forwarding, exit 1.
setup; DIG_MODE=no-ad rc=$(run_transition)
check "no-ad exits 1" 1 "$rc"
check "no-ad restores forwarding" on "$(cat "$TMP/state")"

# 5. dnssec-failed.org not SERVFAIL -> restore forwarding, exit 1.
setup; DIG_MODE=bad-not-servfail rc=$(run_transition)
check "not-servfail exits 1" 1 "$rc"
check "not-servfail restores forwarding" on "$(cat "$TMP/state")"

# 6. Control socket failure -> exit 1, forwarding untouched.
setup
cat > "$TMP/unbound-control" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
chmod +x "$TMP/unbound-control"
rc=$(run_transition)
check "control failure exits 1" 1 "$rc"
check "control failure leaves forwarding on" on "$(cat "$TMP/state")"

# 7. Second run after success is a no-op (idempotent).
setup; DIG_MODE=good run_transition >/dev/null
rc=$(run_transition)
check "second run exits 0" 0 "$rc"
check "second run does not re-disable" 1 "$(grep -c 'forward_off' "$CALLS" || true)"

echo
echo "passed: $PASS  failed: $FAIL"
[[ "$FAIL" == "0" ]]
