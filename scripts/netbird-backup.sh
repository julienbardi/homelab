#!/usr/bin/env bash
# scripts/netbird-backup.sh
# -------------------
# Homelab control-plane script. See contracts.md for invariants.

# Consistent encrypted NetBird backup. Run as root on pve.
set -euo pipefail

DATASET=tank
VOLUME=netbird_netbird_data
CONTAINER=netbird-server
BACKUP_DIR=/tank/backups/netbird
IDENTITY=${SOPS_AGE_KEY_FILE:?SOPS_AGE_KEY_FILE is required}
RECIPIENT=${SOPS_AGE_PUBKEY_EXPECTED:?SOPS_AGE_PUBKEY_EXPECTED is required}
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
[ "$(id -u)" -eq 0 ] || fail 'Must run as root'
for cmd in docker zfs tar gzip age age-keygen flock timeout curl cmp stat; do
    command -v "$cmd" >/dev/null 2>&1 || fail "Missing command: $cmd"
done
[ -r "$IDENTITY" ] || fail 'Age identity unavailable'
[ "$(age-keygen -y "$IDENTITY")" = "$RECIPIENT" ] || fail 'Age identity mismatch'
[ "$(zfs get -H -o value mountpoint "$DATASET")" = /tank ] || fail 'Unexpected ZFS mountpoint'
[ "$(docker volume inspect -f '{{.Mountpoint}}' "$VOLUME")" = /tank/docker/volumes/netbird_netbird_data/_data ] || fail 'Unexpected volume path'
[ "$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/var/lib/netbird"}}{{.Name}}{{end}}{{end}}' "$CONTAINER")" = "$VOLUME" ] || fail 'Unexpected server mount'
[ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER")" = true ] || fail 'Server not initially running'

umask 077
mkdir -p "$BACKUP_DIR"
[ "$(stat -c %u "$BACKUP_DIR")" = 0 ] || fail 'Backup directory not owned by root'
chmod 0700 "$BACKUP_DIR"
exec 9>/run/lock/netbird-backup.lock
flock -n 9 || fail 'Backup already running'

stamp=$(date -u +%Y%m%dT%H%M%SZ)
snap="${DATASET}@netbird-backup-${stamp}-$$"
snapdir="/tank/.zfs/snapshot/${snap#*@}/docker/volumes/${VOLUME}/_data"
output="${BACKUP_DIR}/netbird-${stamp}-$$.tar.gz.age"
partial="${output}.partial"
recovery_needed=0
backup_verified=0

running() { [ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null)" = true ]; }
# HTTP listener check is deliberately only a liveness probe, not a full API health test.
ready() {
    local status

    running || return 1

    status=$(curl -sS --noproxy '*' \
        --connect-timeout 2 \
        --max-time 3 \
        -o /dev/null \
        -w '%{http_code}' \
        http://127.0.0.1:10080/ 2>/dev/null) || return 1

    [ "$status" = 404 ]
}
# Recover from a possibly still-in-progress Docker stop before attempting start.
recover() {
    local n
    for ((n=0; n<45; n++)); do
        if running; then
            ready && return 0
        else
            timeout 10 docker start "$CONTAINER" >/dev/null 2>&1 || :
        fi
        sleep 2
    done
    return 1
}
cleanup() {
    local rc=$?
    trap - EXIT HUP INT TERM
    if ((recovery_needed)); then
        if ! recover; then
            printf 'CRITICAL: NetBird recovery not verified; inspect container immediately\n' >&2
            rc=1
        fi
    fi
    if ((backup_verified == 0)); then
        rm -f -- "$partial"
    fi
    # Inspect ZFS itself, including cases where snapshot command returned failure.
    if zfs list -H -t snapshot "$snap" >/dev/null 2>&1; then
        if ((backup_verified)); then
            if ! zfs destroy "$snap"; then
                printf 'WARNING: Verified backup exists, but snapshot retained: %s\n' "$snap" >&2
                rc=1
            fi
        else
            printf 'RECOVERY: Snapshot retained: %s\n' "$snap" >&2
        fi
    fi
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

if [ -e "$output" ] || [ -e "$partial" ]; then
    fail 'Backup output collision'
fi
ready || fail 'NetBird HTTP listener not ready before backup'
printf 'Stopping NetBird for ZFS snapshot...\n'
recovery_needed=1
# Allow Docker's stop operation to complete, including its grace period.
timeout 90 docker stop -t 45 "$CONTAINER" >/dev/null || fail 'Docker stop failed'
! running || fail 'Container remained running after stop'
zfs snapshot "$snap" || fail 'Snapshot creation failed'
# Restore service before doing potentially lengthy encryption and verification.
recover || fail 'NetBird HTTP listener did not recover'
[ -d "$snapdir" ] || fail 'Snapshot data path missing'
for db in store.db idp.db events.db access_logs.db; do
    [ -s "$snapdir/$db" ] || fail "Snapshot missing $db"
done

# Single foreground pipeline: pipefail propagates failures and avoids orphaned FIFO writers.
tar -C "$snapdir" -cf - . | gzip -c | age -r "$RECIPIENT" -o "$partial" || fail 'Archive or encryption failed'
[ -s "$partial" ] || fail 'Encrypted output empty'
age -d -i "$IDENTITY" "$partial" | gzip -dc | tar -tf - >/dev/null || fail 'Archive validation failed'
for db in store.db idp.db events.db access_logs.db; do
    age -d -i "$IDENTITY" "$partial" | gzip -dc | tar -xOf - "./$db" | cmp - "$snapdir/$db" || fail "Mismatch: $db"
done
ready || fail 'NetBird HTTP listener unavailable after backup'
recovery_needed=0
# Link rather than rename: exclusive publication, never replace an existing backup.
ln "$partial" "$output" || fail 'Unable to publish backup'
backup_verified=1
rm -f -- "$partial"
printf 'Verified encrypted backup: %s\n' "$output"
