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
for cmd in kopia rclone age flock sops yq make; do
    command -v "$cmd" >/dev/null 2>&1 || fail "Missing command: $cmd"
done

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
jottacloud_token=$(printf '%s\n' "$secrets" | yq '.jottacloud_login_token // ""')
[ -n "$kopia_repo_password" ] || fail 'Missing SOPS key: kopia_repo_password'
[ -n "$jottacloud_token" ] || fail 'Missing SOPS key: jottacloud_login_token'
export KOPIA_PASSWORD=$kopia_repo_password

# --- 3. rclone config in RAM (Jottacloud personal login token) --------------
rclone_tmp=$(mktemp /run/kopia-rclone.conf.XXXXXX)
trap 'rm -f -- "$rclone_tmp"' EXIT
cat >"$rclone_tmp" <<EOF
[jottacloud]
type = jottacloud
config_version = 1
client_id = jottacli
client_secret =
token = $jottacloud_token
EOF
chmod 0600 "$rclone_tmp"

# --- 4. Repo connected? ------------------------------------------------------
if ! kopia repository status >/dev/null 2>&1; then
    fail 'Kopia repository not connected — run: make kopia-repo-init'
fi

# --- 5. Snapshot --------------------------------------------------------------
printf '==> Snapshotting %s to Jottacloud...\n' "$SNAPSHOT_DIR"
kopia --config-file /root/.config/kopia/repository.config \
    snapshot create "$SNAPSHOT_DIR"

printf '✅ Kopia snapshot complete\n'
