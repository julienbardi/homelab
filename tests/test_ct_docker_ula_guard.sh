#!/usr/bin/env bash
# Stubbed tests for scripts/ct-docker-ula-guard.sh.in.
# No real docker/systemd/ip is touched: all three are fakes on PATH.
set -uo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
TEMPLATE="$REPO/scripts/ct-docker-ula-guard.sh.in"
PASS=0; FAIL=0

check() { # check <desc> <expected> <actual>
  if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); echo "ok - $1";
  else FAIL=$((FAIL + 1)); echo "FAIL - $1 (expected '$2', got '$3')"; fi
}

setup() {
  TMP="$(mktemp -d)"
  export TMP
  CALLS="$TMP/calls.log"
  : > "$CALLS"
  export GUARD_WAIT_ATTEMPTS=3 GUARD_WAIT_DELAY=0
  export GUARD_RUNNING_ATTEMPTS=3 GUARD_RUNNING_DELAY=0

  # Fake systemctl: docker active unless DOCKER_ACTIVE=0.
  cat > "$TMP/systemctl" <<EOF
#!/usr/bin/env bash
echo "systemctl \$*" >> "$CALLS"
if [ "\$1" = "is-active" ] && [ "\$2" = "--quiet" ] && [ "\$3" = "docker" ]; then
  [ "\${DOCKER_ACTIVE:-1}" = "1" ]
  exit \$?
fi
exit 0
EOF

  # Fake ip: ULA present unless ULA_PRESENT=0.
  cat > "$TMP/ip" <<EOF
#!/usr/bin/env bash
echo "ip \$*" >> "$CALLS"
if [ "\${ULA_PRESENT:-1}" = "1" ]; then
  printf '    inet6 fd89:7a3b:42c0::24/64 scope global \n'
fi
exit 0
EOF

  # Fake docker: inspect reports RUNNING unless RUNNING=0; up -d flips
  # RUNNING to 1 (state file) and records the call.
  cat > "$TMP/docker" <<EOF
#!/usr/bin/env bash
echo "docker \$*" >> "$CALLS"
case "\$*" in
  "inspect --format {{.State.Running}} test-container")
    if [ "\$(cat "$TMP/running" 2>/dev/null || echo 0)" = "1" ]; then echo true; else echo false; fi
    ;;
  *"up -d") echo 1 > "$TMP/running" ;;
esac
exit 0
EOF

  # Fake docker-compose: same up -d behaviour.
  cat > "$TMP/docker-compose" <<EOF
#!/usr/bin/env bash
echo "docker-compose \$*" >> "$CALLS"
case "\$*" in
  *"up -d") echo 1 > "$TMP/running" ;;
esac
exit 0
EOF

  chmod +x "$TMP/systemctl" "$TMP/ip" "$TMP/docker" "$TMP/docker-compose"
  export PATH="$TMP:$PATH"

  # Render the template the way the mk targets do.
  sed -e 's|@CT_ULA_ADDR@|fd89:7a3b:42c0::24|' \
      -e 's|@CT_CONTAINER@|test-container|' \
      -e 's|@CT_COMPOSE_DIR@|/tmp|' \
      -e 's|@CT_COMPOSE_CMD@|docker-compose|' \
      "$TEMPLATE" > "$TMP/guard.sh"
  chmod +x "$TMP/guard.sh"
}

run_guard() { # run_guard <env assignments...>
  env "$@" "$TMP/guard.sh" > "$TMP/out.log" 2>&1
  echo $?
}

# 1. Already running: no compose invocation.
setup; echo 1 > "$TMP/running"
rc="$(run_guard)"
check "already-running exits 0" 0 "$rc"
check "already-running does not call compose" 0 "$(grep -c 'docker-compose' "$CALLS" || true)"

# 2. Not running: compose up -d is invoked, then success.
setup; echo 0 > "$TMP/running"
rc="$(run_guard)"
check "stopped container exits 0 after up" 0 "$rc"
check "stopped container calls compose up -d" 1 "$(grep -c 'docker-compose up -d' "$CALLS" || true)"

# 3. ULA missing: fails without touching compose.
setup; echo 0 > "$TMP/running"
rc="$(run_guard ULA_PRESENT=0)"
check "missing ULA exits 1" 1 "$rc"
check "missing ULA does not call compose" 0 "$(grep -c 'docker-compose' "$CALLS" || true)"

# 4. Docker daemon down: fails without touching compose.
setup; echo 0 > "$TMP/running"
rc="$(run_guard DOCKER_ACTIVE=0)"
check "docker down exits 1" 1 "$rc"
check "docker down does not call compose" 0 "$(grep -c 'docker-compose' "$CALLS" || true)"

# 5. Rendered script has no leftover placeholders.
setup
check "no @CT_ placeholders remain" 0 "$(grep -cE '@CT_(ULA_ADDR|CONTAINER|COMPOSE_DIR|COMPOSE_CMD)@' "$TMP/guard.sh" || true)"

echo "---"
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
