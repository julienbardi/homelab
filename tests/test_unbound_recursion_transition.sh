#!/usr/bin/env bash
# Stubbed tests for scripts/unbound-recursion-transition.sh.
# No production DNS is touched: unbound-control and dig are fakes.
set -uo pipefail

SCRIPT="$(cd "$(dirname "$0")/.." && pwd)/scripts/unbound-recursion-transition.sh"
PASS=0; FAIL=0

setup() {
  TMP="$(mktemp -d)"
  export TMP # fake dig reads $TMP/flaky-count at runtime
  CALLS="$TMP/calls.log"
  : > "$CALLS"
  # Fake unbound-control: state file holds "on" or "off".
  # list_forwards mimics Unbound 1.26 output: ". IN forward <addrs>".
  cat > "$TMP/unbound-control" <<EOF
#!/usr/bin/env bash
echo "unbound-control \$*" >> "$CALLS"
# args: -c <conf> <cmd> [args...]
cmd="\$3"
case "\$cmd" in
  list_forwards)
    if [ "\$(cat "$TMP/state")" = "on" ]; then
      echo ". IN forward 9.9.9.9 149.112.112.112 2620:fe::fe 2620:fe::9 1.1.1.1 1.0.0.1 2606:4700:4700::1111 2606:4700:4700::1001"
    fi
    ;;
  forward_remove) echo off > "$TMP/state" ;;
  forward_add)    echo on  > "$TMP/state" ;;
  *) exit 1 ;;
esac
EOF
  # Fake config: forward-addr lines the script parses for rollback.
  cat > "$TMP/unbound.conf" <<'EOF'
forward-zone:
    name: "."
    forward-first: yes
    forward-addr: 9.9.9.9
    forward-addr: 149.112.112.112
    forward-addr: 2620:fe::fe
    forward-addr: 2620:fe::9
    forward-addr: 1.1.1.1
    forward-addr: 1.0.0.1
    forward-addr: 2606:4700:4700::1111
    forward-addr: 2606:4700:4700::1001
EOF
  # Fake dig: behaviour selected by DIG_MODE env var.
  cat > "$TMP/dig" <<EOF
#!/usr/bin/env bash
echo "dig \$*" >> "$CALLS"
case "\$*" in
  *cloudflare.com*)
    case "\$DIG_MODE" in
      good|flaky) printf ';; flags: qr rd ra ad; QUERY: 1, ANSWER: 3\\ncloudflare.com. 300 IN A 104.21.0.1\\ncloudflare.com. 300 IN RRSIG A 8 3 300\\n' ;;
      no-rrsig) printf ';; flags: qr rd ra ad; QUERY: 1, ANSWER: 1\\ncloudflare.com. 300 IN A 104.21.0.1\\n' ;;
      no-ad) printf ';; flags: qr rd ra; QUERY: 1, ANSWER: 2\\ncloudflare.com. 300 IN A 104.21.0.1\\ncloudflare.com. 300 IN RRSIG A 8 3 300\\n' ;;
      no-a) printf ';; flags: qr rd ra ad; QUERY: 1, ANSWER: 0\\n;; ANSWER: 0\\n' ;;
    esac
    ;;
  *dnssec-failed.org*)
    case "\$DIG_MODE" in
      good|no-rrsig|no-ad|no-a) printf ';; ->>HEADER<<- opcode: QUERY, status: SERVFAIL, id: 10241\\n;; flags: qr rd ra; QUERY: 1, ANSWER: 0\\n' ;;
      bad-not-servfail) printf ';; ->>HEADER<<- opcode: QUERY, status: NOERROR, id: 10242\\n;; flags: qr rd ra; QUERY: 1, ANSWER: 1\\n' ;;
      flaky) # first attempt: transient NOERROR (cold cache), then SERVFAIL
        n=\$(cat "\$TMP/flaky-count" 2>/dev/null || echo 0); n=\$((n + 1)); echo "\$n" > "\$TMP/flaky-count"
        if [[ "\$n" -eq 1 ]]; then
          printf ';; ->>HEADER<<- opcode: QUERY, status: NOERROR, id: 10242\\n;; flags: qr rd ra; QUERY: 1, ANSWER: 1\\n'
        else
          printf ';; ->>HEADER<<- opcode: QUERY, status: SERVFAIL, id: 10241\\n;; flags: qr rd ra; QUERY: 1, ANSWER: 0\\n'
        fi
        ;;
    esac
    ;;
esac
EOF
  chmod +x "$TMP/unbound-control" "$TMP/dig"
  echo on > "$TMP/state"
}

run_transition() {
  UNBOUND_CONTROL="$TMP/unbound-control" \
  UNBOUND_CONF="$TMP/unbound.conf" \
  DIG="$TMP/dig" \
  UNBOUND_PORT=15335 \
  LOCK_FILE="$TMP/lock" \
  VERIFY_ATTEMPTS="${VERIFY_ATTEMPTS:-5}" \
  VERIFY_DELAY="${VERIFY_DELAY:-0}" \
  DIG_MODE="${DIG_MODE:-good}" \
  bash "$SCRIPT" > "$TMP/out.log" 2>&1
  echo $?
}

check() { # name expected actual
  if [[ "$2" == "$3" ]]; then PASS=$((PASS+1)); echo "ok - $1"; else FAIL=$((FAIL+1)); echo "FAIL - $1 (expected $2, got $3)"; fi
}

# 1. Forward zone already removed -> no-op, exit 0, no remove/add calls.
setup; echo off > "$TMP/state"
rc=$(run_transition)
check "already-off exits 0" 0 "$rc"
check "already-off makes no forward_remove/add calls" 0 "$(grep -cE 'forward_(remove|add)' "$CALLS" || true)"

# 2. Healthy recursion -> forward_remove, stays off, exit 0.
setup; DIG_MODE=good rc=$(run_transition)
check "healthy exits 0" 0 "$rc"
check "healthy leaves forwarding off" off "$(cat "$TMP/state")"
check "healthy calls forward_remove once" 1 "$(grep -c 'forward_remove' "$CALLS" || true)"
check "healthy never calls forward_add" 0 "$(grep -c 'forward_add' "$CALLS" || true)"
check "healthy forward_remove targets root zone" 1 "$(grep -c 'forward_remove \.' "$CALLS" || true)"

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
check "second run does not re-remove" 1 "$(grep -c 'forward_remove' "$CALLS" || true)"

# 8. Rollback restores all configured addresses via forward_add.
setup; DIG_MODE=no-rrsig rc=$(run_transition)
check "rollback forward_add carries all 8 addresses" 1 "$(grep -c 'forward_add \. 9.9.9.9 149.112.112.112 2620:fe::fe 2620:fe::9 1.1.1.1 1.0.0.1 2606:4700:4700::1111 2606:4700:4700::1001' "$CALLS" || true)"

# 9. Transient first-attempt failure (cold cache) recovers on retry.
setup; DIG_MODE=flaky rc=$(run_transition)
check "flaky exits 0 after retry" 0 "$rc"
check "flaky leaves forwarding off" off "$(cat "$TMP/state")"
check "flaky never calls forward_add" 0 "$(grep -c 'forward_add' "$CALLS" || true)"

echo
echo "passed: $PASS  failed: $FAIL"
[[ "$FAIL" == "0" ]]
