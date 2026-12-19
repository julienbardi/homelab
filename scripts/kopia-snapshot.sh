#!/usr/bin/env bash
# scripts/kopia-snapshot.sh
# -------------------
# Homelab control-plane script. See contracts.md for invariants.

# Off-site snapshot of /tank/backups via Kopia (Jottacloud rclone remote).
# Runs as root on pve. Password and rclone token come from SOPS at runtime;
# nothing secret is written to disk by this script.
#
# Contract note: this script MUST NOT invoke make (see contracts.md,
# "Recursive Make is strictly forbidden"). The NetBird backup freshness
# guarantee is provided by the caller:
#   - via make: the `kopia-snapshot` target depends on `netbird-backup`;
#   - via the systemd unit: ExecStartPre refreshes the NetBird backup.
# This script itself only validates and snapshots.
set -euo pipefail

SNAPSHOT_DIR=${KOPIA_SNAPSHOT_DIR:-/tank/backups}
REPO_ROOT=${HOMELAB_ROOT:?HOMELAB_ROOT is required}
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
[ "$(id -u)" -eq 0 ] || fail 'Must run as root'
# Resolve tools that may sit outside root's secure_path (sudo/systemd).
resolve_bin() {
    local name=$1 bin=${2:-} p
    if [ -n "$bin" ] && [ -x "$bin" ]; then printf '%s\n' "$bin"; return 0; fi
    bin=$(command -v "$name" 2>/dev/null || true)
    [ -n "$bin" ] && { printf '%s\n' "$bin"; return 0; }
    for p in /usr/local/bin "/root/bin" "/root/.local/bin" "$REPO_ROOT/.tools/bin" "$REPO_ROOT/bin"; do
        [ -x "$p/$name" ] && { printf '%s\n' "$p/$name"; return 0; }
    done
    return 1
}
KOPIA_BIN=$(resolve_bin kopia "${KOPIA_BIN:-}") || fail 'kopia binary not found'
RCLONE_BIN=$(resolve_bin rclone "${RCLONE_BIN:-}") || fail 'rclone binary not found'
YQ_BIN=$(resolve_bin yq "${YQ_BIN:-}") || fail 'yq binary not found'
SOPS_BIN=$(resolve_bin sops "${SOPS_BIN:-}") || fail 'sops binary not found'
for cmd in age flock; do
    command -v "$cmd" >/dev/null 2>&1 || fail "Missing command: $cmd"
done
KOPIA_CONFIG=${KOPIA_CONFIG:-/root/.config/kopia/repository.config}

exec 9>/run/lock/kopia-snapshot.lock
flock -n 9 || fail 'Kopia snapshot already running'

umask 077

# --- 1. Secrets via SOPS (runtime-only) -------------------------------------
[ -r "$SOPS_AGE_KEY_FILE" ] || fail 'Age identity unavailable'
secrets=$("$SOPS_BIN" -d "$REPO_ROOT/secrets.enc.yaml") || fail 'SOPS decrypt failed'
kopia_repo_password=$(printf '%s\n' "$secrets" | "$YQ_BIN" '.kopia_repo_password // ""')
[ -n "$kopia_repo_password" ] || fail 'Missing SOPS key: kopia_repo_password'
export KOPIA_PASSWORD=$kopia_repo_password

# --- 2. Repo connected? ------------------------------------------------------
# The connected repository carries the embedded rclone config from kopia-repo-init,
# so no per-run rclone setup is needed here.
if ! "$KOPIA_BIN" --config-file "$KOPIA_CONFIG" repository status >/dev/null 2>&1; then
    fail 'Kopia repository not connected — run: make kopia-repo-init'
fi

# --- 3. Snapshot --------------------------------------------------------------
printf '==> Snapshotting %s to Jottacloud...\n' "$SNAPSHOT_DIR"
"$KOPIA_BIN" --config-file "$KOPIA_CONFIG" \
    snapshot create "$SNAPSHOT_DIR"

printf '✅ Kopia snapshot complete\n'
