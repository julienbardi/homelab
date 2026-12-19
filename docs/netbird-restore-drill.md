# NetBird restore drill (Kopia → Jottacloud → pve)

End-to-end recovery procedure for the NetBird control plane, assuming pve
lost the volume (or the whole host was rebuilt).

## Backup chain

1. `scripts/netbird-backup.sh` (nightly 03:15 via `homelab-kopia-snapshot.timer`,
   and always before `netbird-upgrade`): quiesces the container with a ZFS
   snapshot, tars `store.db`, `idp.db`, `events.db`, `access_logs.db`,
   byte-verifies each DB, and age-encrypts the result to
   `/tank/backups/netbird/netbird-<UTC>.tar.gz.age` (root-only).
2. `scripts/kopia-snapshot.sh` then pushes `/tank/backups` to Jottacloud
   (`jottacloud:homelab-backups/pve`) via Kopia + rclone (personal login
   token from SOPS). Retention: 14 daily / 8 weekly / 6 monthly, compression
   none (age output is incompressible).

## Restore from local copy (pve intact)

```bash
sudo ls -lt /tank/backups/netbird/ | head      # pick newest
sudo systemctl stop netbird-server              # or: docker stop netbird-server
sudo age -d -i /etc/sops/keys/age.key \
  /tank/backups/netbird/netbird-<STAMP>.tar.gz.age \
  | gzip -dc | tar -x -C /tank/docker/volumes/netbird_netbird_data/_data
sudo chown -R root:root /tank/docker/volumes/netbird_netbird_data/_data
sudo systemctl start netbird-server
```

Verify: dashboard loads, `make netbird-status`, peers reconnect, event log
shows pre-incident entries.

## Restore from Jottacloud (tank lost)

On any machine with the Kopia repo password (`kopia_repo_password` in SOPS)
and the rclone token (`jottacloud_login_token`):

```bash
kopia repository connect rclone \
  --remote-path "jottacloud:homelab-backups/pve" \
  --override-username=<rclone config>       # see kopia-repo-init in mk/86_kopia.mk
kopia snapshot list /tank/backups
kopia restore <snapshot-id> ./restored/
```

Connect the repo from any machine with:
`kopia repository connect rclone --remote-path "jottacloud:KOPIA01"`
(plus rclone Jottacloud token + repo password, both in SOPS).

Then decrypt the newest `netbird-*.tar.gz.age` (needs the age identity at
`/etc/sops/keys/age.key`, restored separately with the host) and follow the
local-restore procedure above.

## Drill (quarterly recommendation)

1. Pick the second-newest backup (never the live one).
2. Decrypt + `tar -tzf` — expect the four DBs plus data dir.
3. Compare `store.db` size against the live volume (`stat -c %s`).
4. Do **not** swap it in unless doing a controlled exercise; a full dress
   rehearsal can use a scratch container mounting the restored dir on a
   different port.
