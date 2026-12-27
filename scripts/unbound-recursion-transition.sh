#!/usr/bin/env bash
set -euo pipefail

# unbound-recursion-transition.sh — boot-to-recursion transition for Unbound.
#
# Unbound starts with Quad9/Cloudflare forwarders (see forward-zone in
# config/unbound/unbound.conf) as a boot-time fallback. This script
# transitions it to full iterative recursion once the network is up:
#
#   1. If the root forward zone is already removed, exit 0 (idempotent).
#   2. Remove the root forward zone via unbound-control forward_remove.
#   3. Verify local recursion: cloudflare.com must resolve with RRSIG
#      and the AD flag, and dnssec-failed.org must return SERVFAIL
#      (proves DNSSEC enforcement, not just "some resolver answered").
#      Verification is retried: the first recursive query after
#      forward_remove can race root priming / a cold cache, so a
#      single transient failure must not roll back a healthy resolver.
#   4. On verification failure after all retries, restore the forward
#      zone from the config (forward_add) and exit non-zero. An EXIT
#      trap restores it if the script is interrupted before
#      verification passes.
#
# Forwarding is never disabled without a verified recursive path, and
# Unbound is never restarted by this script: the forward-zone stays in
# the config, so every Unbound start restores the boot fallback and
# this transition re-runs (boot service, or deploy-unbound after a
# drift restart).
#
# Environment overrides (used by tests):
#   UNBOUND_CONTROL  default: unbound-control
#   UNBOUND_CONF     default: /etc/unbound/unbound.conf
#   DIG              default: dig
#   UNBOUND_PORT     default: 15335
#   LOCK_FILE        default: /run/unbound-recursion-transition.lock
#   VERIFY_ATTEMPTS  default: 5 (verification retries before rollback)
#   VERIFY_DELAY     default: 5 (seconds between verification attempts)

UNBOUND_CONTROL="${UNBOUND_CONTROL:-unbound-control}"
UNBOUND_CONF="${UNBOUND_CONF:-/etc/unbound/unbound.conf}"
DIG="${DIG:-dig}"
UNBOUND_PORT="${UNBOUND_PORT:-15335}"
LOCK_FILE="${LOCK_FILE:-/run/unbound-recursion-transition.lock}"
VERIFY_ATTEMPTS="${VERIFY_ATTEMPTS:-5}"
VERIFY_DELAY="${VERIFY_DELAY:-5}"

log() { echo "[unbound-recursion] $*"; }

# Single-flight: if another instance is running, it owns the transition.
exec 9>"$LOCK_FILE"
if ! flock -n 9; then
  log "another transition is in progress; exiting"
  exit 0
fi

forwarding_disabled_by_us=0
committed=0

restore_forwarding() {
  if [[ "$forwarding_disabled_by_us" == "1" && "$committed" == "0" ]]; then
    log "restoring forward zone from $UNBOUND_CONF"
    if ! "$UNBOUND_CONTROL" -c "$UNBOUND_CONF" forward_add . "${FORWARD_ADDRS[@]}"; then
      log "ERROR: forward_add failed; forward zone may remain removed"
      return 1
    fi
    forwarding_disabled_by_us=0
  fi
  return 0
}
trap restore_forwarding EXIT

# Restore addresses come from the config itself, so rollback matches
# the configured forward-zone exactly (no duplicated address list).
mapfile -t FORWARD_ADDRS < <(awk '/^[[:space:]]*forward-addr:/ {print $2}' "$UNBOUND_CONF")
if [[ "${#FORWARD_ADDRS[@]}" -eq 0 ]]; then
  log "ERROR: no forward-addr entries in $UNBOUND_CONF; refusing to touch forwarding"
  exit 1
fi

# 1. Idempotency guard: root forward zone already removed -> nothing to do.
if ! forwards="$("$UNBOUND_CONTROL" -c "$UNBOUND_CONF" list_forwards 2>&1)"; then
  log "ERROR: unbound-control list_forwards failed; leaving forwarding untouched"
  exit 1
fi
if ! printf '%s\n' "$forwards" | grep -Eq '^\. IN forward( |$)'; then
  log "root forward zone already removed; nothing to do"
  exit 0
fi

# 2. Remove the root forward zone.
log "removing root forward zone (forward_remove .)"
if ! "$UNBOUND_CONTROL" -c "$UNBOUND_CONF" forward_remove .; then
  log "ERROR: forward_remove failed; leaving forwarding enabled"
  exit 1
fi
forwarding_disabled_by_us=1

# 3. Verify local recursive resolution + DNSSEC enforcement.
verify_recursion() {
  local good_out bad_out
  good_out="$("$DIG" +dnssec +adflag +timeout=3 +tries=2 @127.0.0.1 -p "$UNBOUND_PORT" cloudflare.com A 2>&1 || true)"
  bad_out="$("$DIG" +dnssec +timeout=3 +tries=2 @127.0.0.1 -p "$UNBOUND_PORT" dnssec-failed.org A 2>&1 || true)"

  printf '%s\n' "$good_out" | grep -Eq 'IN[[:space:]]+A' || { log "verification failed: cloudflare.com has no A record"; return 1; }
  printf '%s\n' "$good_out" | grep -q 'RRSIG' || { log "verification failed: cloudflare.com has no RRSIG"; return 1; }
  printf '%s\n' "$good_out" | grep -E '^;; flags:' | grep -Eq ' ad([ ;]|$)' || { log "verification failed: cloudflare.com AD flag missing"; return 1; }
  printf '%s\n' "$bad_out" | grep -Eq 'status:[[:space:]]*SERVFAIL' || { log "verification failed: dnssec-failed.org did not return SERVFAIL"; return 1; }
  return 0
}

attempt=1
while [[ "$attempt" -le "$VERIFY_ATTEMPTS" ]]; do
  if verify_recursion; then
    committed=1
    log "recursive resolution verified (A + RRSIG + AD, DNSSEC failure rejected); forwarding stays disabled"
    exit 0
  fi
  if [[ "$attempt" -lt "$VERIFY_ATTEMPTS" ]]; then
    log "verification attempt $attempt/$VERIFY_ATTEMPTS failed; retrying in ${VERIFY_DELAY}s"
    sleep "$VERIFY_DELAY"
  fi
  attempt=$((attempt + 1))
done

log "verification failed after $VERIFY_ATTEMPTS attempts; restoring forwarding"
restore_forwarding
exit 1
