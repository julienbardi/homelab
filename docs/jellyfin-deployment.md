# Jellyfin Deployment Notes

## Infrastructure Inventory

| Component | IPv4 | IPv6 |
|------------|------------|------------|
| Router (Asus RT-AX86U) | 10.89.12.1 | fd89:7a3b:42c0::1 |
| Synology DS218play | 10.89.12.2 | fd89:7a3b:42c0::2 |
| QNAP TS210 | 10.89.12.3 | fd89:7a3b:42c0::3 |
| PVE Host (Ugreen DXP4800+) | 10.89.12.4 | fd89:7a3b:42c0::4 |
| Jellyfin | 10.89.12.24 | fd89:7a3b:42c0::24 |

---

# Jellyfin

## Container Definition

```text
CT ID: 224
Hostname: jellyfin
Storage: vmdata
vCPU: 4
RAM: 8 GB
Swap: 8 GB
Tag: media
onboot: 1
```

## Network

```text
IPv4: 10.89.12.24/24
Gateway: 10.89.12.1

IPv6: fd89:7a3b:42c0::24/64
Gateway: RA (link-local) — no static gw6; the router's LAN GUA follows
the ISP-delegated prefix
```

## Verify Network

```bash
sudo pct reboot 224

sudo pct exec 224 -- hostname -I

sudo pct exec 224 -- ip -6 addr show eth0
```

Expected:

```text
10.89.12.24
fd89:7a3b:42c0::24/64
```

Verify Connectivity:

```bash
ping 10.89.12.24

ping6 fd89:7a3b:42c0::24
```

---

# DNS Records

```text
jellyfin.bardi.ch
```

```text
CNAME bardi.ch
```

---

# Access Model

```text
LAN
NetBird
    ↓
jellyfin.bardi.ch
```

Design goals:

```text
No Internet exposure
No direct Synology dependency
No direct QNAP dependency
```

---

# Storage Contract

## Authoritative Sources

```text
QNAP
└── Movies

Synology
└── JAM

MP3s
└── Existing primary source
```

Jellyfin is not authoritative.

Jellyfin never writes media.

---

## Operational Media Copies

```text
/tank/share/Backup/Movies
/tank/share/Backup/JAM
/tank/share/Backup/MP3s
```

Current usage:

```text
Movies : ~1.2 TB
JAM    : ~1.3 TB
MP3s   : ~78 GB
```

These are locally available on ZFS and remain available even if Synology or QNAP are offline.

---

# LXC Mount Contract

```text
mp0: /tank/share/Backup/Movies,mp=/media/Movies,ro=1
mp1: /tank/share/Backup/JAM,mp=/media/JAM,ro=1
mp2: /tank/share/Backup/MP3s,mp=/media/MP3s,ro=1
```

Principle of least privilege:

```text
Read-only access
No write access
No delete access
```

Jellyfin must not modify media.

---

# Jellyfin State

Persistent state survives:

```text
Container recreation
Docker recreation
Jellyfin upgrades
```

Host storage:

```text
/tank/jellyfin
├── config
├── cache
└── metadata
```

LXC mount:

```text
mp3: /tank/jellyfin,mp=/srv/jellyfin
```

Docker mounts:

```text
/srv/jellyfin/config
/srv/jellyfin/cache
/srv/jellyfin/metadata
```

---

# Runtime Architecture

```text
PVE Host
│
├── /tank/share/Backup/Movies
├── /tank/share/Backup/JAM
├── /tank/share/Backup/MP3s
│
├── /tank/jellyfin
│   ├── config
│   ├── cache
│   └── metadata
│
└── CT 224
    │
    ├── /media/Movies (ro)
    ├── /media/JAM (ro)
    ├── /media/MP3s (ro)
    │
    └── Docker
        └── Jellyfin
```

---

# Backup

Container:

```bash
sudo vzdump 224 --storage backup-tank --compress zstd
```

State dataset:

```text
/tank/jellyfin
```

must be included in regular host backup and snapshot policies.

Media directories:

```text
/tank/share/Backup/Movies
/tank/share/Backup/JAM
/tank/share/Backup/MP3s
```

are replicated copies and should not be treated as authoritative media sources.

---

# Verification

Verify LXC status:

```bash
sudo pct status 224
```

Expected:

```text
status: running
```

Verify Docker:

```bash
sudo pct exec 224 -- docker ps
```

Verify media visibility:

```bash
sudo pct exec 224 -- ls -la /media/Movies
sudo pct exec 224 -- ls -la /media/JAM
sudo pct exec 224 -- ls -la /media/MP3s
```

Verify persistent state:

```bash
sudo pct exec 224 -- ls -la /srv/jellyfin
```

Verify DNS:

```bash
dig jellyfin.bardi.ch
```

Verify web access:

```text
https://jellyfin.bardi.ch
```

---

# Future Enhancements

Potential future libraries:

```text
Photos (JAM)
Photos (Immich exports)
Family Videos
Audiobooks
```

These are intentionally out of scope for Jellyfin v1.

Jellyfin v1 focuses on:

```text
Movies
JAM
MP3s
```