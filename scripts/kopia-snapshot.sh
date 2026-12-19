#!/usr/bin/env bash
# scripts/kopia-snapshot.sh
# -------------------
# Homelab control-plane script. See contracts.md for invariants.

# Off-site snapshot of /tank/backups via Kopia (Jottacloud rclone remote).
# Runs as root on pve. Password and rclone token come from SOPS at runtime;
# nothing secret is written to disk by this script.
set -euo pipefail

SNAPSHOT_DIR=${KOPIA_SNAPSHOT_DIR:-/tank/backups}
REPO_ROOT=${HOMELAB_ROOT:?HOMELAB_ROOT is required}
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
[ "$(id -u)" -eq 0 ] || fail 'Must run as root'
# Locate kopia reliably under sudo/systemd (may not be in secure_path)
KOPIA_BIN=${KOPIA_BIN:-$(command -v kopia || true)}
[ -n "$KOPIA_BIN" ] || for p in /usr/local/bin/kopia /usr/bin/kopia /opt/kopia/kopia; do
    [ -x "$p" ] && KOPIA_BIN=$p && break
done
[ -n "$KOPIA_BIN" ] || fail 'kopia binary not found'
RCLONE_BIN=${RCLONE_BIN:-$(command -v rclone || true)}
[ -n "$RCLONE_BIN" ] || [ -x /usr/local/bin/rclone ] && RCLONE_BIN=${RCLONE_BIN:-/usr/local/bin/rclone}
for cmd in age flock sops yq make; do
    command -v "$cmd" >/dev/null 2>&1 || fail "Missing command: $cmd"
done
KOPIA_CONFIG=${KOPIA_CONFIG:-/root/.config/kopia/repository.config}

exec 9>/run/lock/kopia-snapshot.lock
flock -n 9 || fail 'Kopia snapshot already running'

umask 077

# --- 1. Fresh, verified NetBird backup blob ---------------------------------
printf '==> Refreshing NetBird backup...\n'
SOPS_AGE_KEY_FILE=${SOPS_AGE_KEY_FILE:-/etc/sops/keys/age.key}
make -C "$REPO_ROOT" netbird-backup

# --- 2. Secrets via SOPS (runtime-only) -------------------------------------
[ -r "$SOPS_AGE_KEY_FILE" ] || fail 'Age identity unavailable'
secrets=$(sops -d "$REPO_ROOT/secrets.enc.yaml" 2>/dev/null) || fail 'SOPS decrypt failed'
kopia_repo_password=$(printf '%s\n' "$secrets" | yq '.kopia_repo_password // ""')
[ -n "$kopia_repo_password" ] || fail 'Missing SOPS key: kopia_repo_password'
export KOPIA_PASSWORD=$kopia_repo_password

# --- 3. Repo connected? ------------------------------------------------------
# The connected repository carries the embedded rclone config from kopia-repo-init,
# so no per-run rclone setup is needed here.
if ! "$KOPIA_BIN" --config-file "$KOPIA_CONFIG" repository status >/dev/null 2>&1; then
    fail 'Kopia repository not connected — run: make kopia-repo-init'
fi

# --- 4. Snapshot --------------------------------------------------------------
printf '==> Snapshotting %s to Jottacloud...\n' "$SNAPSHOT_DIR"
"$KOPIA_BIN" --config-file "$KOPIA_CONFIG" \
    snapshot create "$SNAPSHOT_DIR"

printf '✅ Kopia snapshot complete\n'
