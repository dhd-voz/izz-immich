# izz-immich

**Immich Server Control Center — v3.4.1**

[English](README.md) | [Tiếng Việt](README.vi.md)  
[Changelog](CHANGELOG.md) | [Technical Specification](TECHNICAL-SPECIFICATION.md) | [Đặc tả kỹ thuật](TECHNICAL-SPECIFICATION.vi.md)

`izz-immich` is an interactive Bash-based control center for installing, updating, operating, protecting, backing up, restoring, repairing, and migrating an Immich server.

It is designed for people who want the convenience of a guided terminal interface while keeping the important safety checks visible. The tool runs with root privileges, so its design favors **verification, rollback, and fail-closed behavior** over silently guessing when the system state is unclear.

> **Document version:** 3.4.1  
> **Applies to:** izz-immich v3.4.1  
> **Last updated:** 2026-12-23

## What it can do

### 1. Install Immich

The setup wizard can install Docker CE, create a fresh Immich deployment, generate a database password, choose the installation directory and port, configure hardware acceleration, start the stack, and verify that Immich actually responds.

Fresh setup refuses to overwrite an arbitrary non-empty directory. If an existing Immich configuration is found, the tool can adopt it or use safe reinstall semantics instead of replacing it blindly.

### 2. Configure GPU acceleration

The tool detects and configures:

- **NVIDIA** — CUDA / NVENC
- **Intel** — Quick Sync / OpenVINO
- **AMD** — VAAPI
- **CPU-only** operation when no supported GPU is available

Hardware acceleration is implemented through an izz-immich-managed Compose override instead of rewriting unrelated user customizations in the base Compose file. The resolved Compose model is checked after changes are made.

### 3. Import photos and videos from external media

Smart Import can discover and mount supported external media, including:

- APFS
- NTFS
- exFAT
- ext4
- btrfs
- Synology-style RAID/LVM storage

Import sources are mounted read-only. Where the device stack allows it, izz-immich also marks the underlying block device read-only so the kernel refuses writes even if a filesystem tries to perform recovery.

The session tracks only the mounts, MD arrays, and LVM volume groups that it created, so pre-existing storage used by other workloads is not intentionally stopped during cleanup.

### 4. Use a verified Immich CLI image

The Import workflow uses an `immich-cli` container pinned to an immutable OCI digest. If the exact verified image is already available locally, it can be reused without pulling it again.

An image that merely has a familiar tag is not accepted as trusted evidence. On an air-gapped host, the recommended approach is to make the exact pinned manifest digest available through an internal registry/mirror or another image store that preserves manifest identity.

### 5. Automated backup

The backup system stores:

- a compressed `pg_dumpall` database dump,
- the Immich media library,
- `.env`, base Compose, and active Compose override files,
- a manifest describing the result of each component.

Backups are organized into timestamped sets. The media library is accumulated separately and is synchronized without `--delete`, so removal from the live Immich library does not immediately erase the backup copy.

The default timer runs at **03:17**, intentionally avoiding Immich's common internal database-backup window around 02:00.

### 6. Verified restore and disaster recovery

Restore validates the backup set before touching the live database. It checks the dump format, configuration, PostgreSQL bind path, expected mount points, available space, and the actual destination filesystem.

Two restore scenarios are supported:

- **In-place restore** when a current database exists.
- **Disaster recovery** when the target database/library path is new or empty, for example after replacing a failed data disk.

The current database is retained as a rollback copy during an in-place restore. If restore verification fails, izz-immich attempts to put the pre-restore state back.

### 7. Tailscale-focused network security

The Security module can put Immich into a Tailscale-only access model:

- existing UFW state is snapshotted,
- inbound LAN/Internet access is denied,
- Immich is rebound to loopback,
- Tailscale Serve provides HTTPS access,
- the real listening socket and HTTPS endpoint are verified,
- a dead-man timer automatically rolls the transaction back if the user cannot confirm access.

The tool also keeps UFW/Docker subnet rules synchronized when Docker networks change.

**Important:** Tailscale devices inside the same tailnet are controlled by Tailscale's own policy. Use Tailscale ACLs when per-device/per-service restrictions inside the tailnet are required.

### 8. Controlled Immich update

Both modes include a dedicated **Update Immich** workflow. Update is kept separate from Repair/Reinstall so a maintenance action cannot silently become a database upgrade.

Before starting a newer Immich release, the workflow:

- determines the exact currently running version;
- finds the newest stable release **of the Immich generation you already run** (v3 stays on v3);
- refuses Immich v4 and later, which this release has not been tested with;
- requires Immich to be healthy before upgrade;
- creates a fresh backup and requires `db=ok`, `library=ok`, and `config=ok`;
- verifies that the backup set belongs to the current Immich version;
- pulls the exact target release before changing `.env`;
- writes a persistent recovery marker;
- pins the target version before the first start that may run database migrations;
- verifies the resulting Immich service and actual running version.

If verification fails after the target has started, izz-immich deliberately **does not auto-downgrade**. The target remains pinned and the pre-upgrade recovery point is retained for Repair or Backup & Restore.

**Immich v3.4.3 or later is strongly recommended:** it fixes a critical flaw that allowed code execution through an uploaded file. The dashboard warns when an older version is running.

### 9. Repair and safe reinstall

Repair validates Docker, containers, Compose configuration, GPU runtime, and Immich availability while preserving the exact installed version.

Repair no longer permits a moving tag such as `release` to be pulled when an exact installed version cannot be proven. It either pins/reuses the exact existing version or stops. If an Update is incomplete, Repair keeps the Update target pinned and never attempts an automatic downgrade.

A reinstall preserves the existing `.env`, data paths, port, custom Compose graph, and—when it can be resolved—the currently installed Immich version. If the version cannot be resolved, reinstall stops instead of risking a one-way database upgrade.

### 10. Server migration

The migration workflow records the source machine's hardware/boot profile and the current container restart policies before moving the installation to another machine.

On the destination it can re-check UEFI/BIOS details, reconcile the EFI System Partition where applicable, reconfigure GPU acceleration for changed hardware, restore restart policies, and verify Immich after startup.

### 11. Dashboard and diagnostics

The terminal dashboard summarizes:

- Docker status
- Immich service state
- GPU readiness
- storage free space
- backup status and age
- Tailscale status
- network-security state
- pending actions that need attention, including an unverified Immich Update

Diagnostics can perform a full system check and export a support report with additional redaction of common secret/token patterns.

### 12. Safer long-running operations

Operations that can change database or data configuration share a common operation lock. This prevents, for example, an automated backup from starting while Restore or Repair is changing the system.

Persistent state is written under a file lock using temporary files and atomic rename. A failed write, full disk, or I/O error should not intentionally replace a known-good state file with a partial update.

### 13. Supply-chain pinning

Root-level external components are pinned to maintainer-selected immutable references, including:

- `apfs-fuse` commit
- `immich-cli` OCI digest
- the NVIDIA verification image digest
- `ufw-docker` commit

Pins change only when the source code is deliberately updated for a new izz-immich release.

## Platform support

**Full system-mutation support:** Ubuntu 24.04 LTS.

On other systems that still provide `apt`/`dpkg`, izz-immich enters **Safe Mode**: it does not install, remove, or modify system packages, repositories, or drivers. Features whose required dependencies already exist may still work.

Systems without `apt`/`dpkg` are not supported by this version.

## Requirements

For a normal fresh installation:

- Ubuntu 24.04 LTS
- root access (`sudo`)
- Internet access for downloading Docker/Immich and required packages
- enough storage for Immich and its database
- a separate storage device is strongly recommended for backup

Tailscale is optional and is only required for the Tailscale remote-access/security workflows.

## Quick start

After cloning or downloading this repository:

```bash
chmod +x izz-immich.sh
sudo ./izz-immich.sh
```

Or download it from GitHub and check the file before running it:

```bash
curl -fsSLO https://raw.githubusercontent.com/dhd-voz/izz-immich/main/izz-immich.sh
curl -fsSLO https://raw.githubusercontent.com/dhd-voz/izz-immich/main/SHA256SUMS
sha256sum --ignore-missing -c SHA256SUMS
sudo bash izz-immich.sh
```

The third line must print `izz-immich.sh: OK`. This detects a damaged or incomplete download; it cannot protect you if the repository itself is taken over.

Always review the script before running it as root.

## Simple and Advanced interfaces

The tool provides two terminal-menu levels:

- **Simple mode** for common tasks.
- **Advanced mode** for backup/restore, controlled Immich updates, network-security changes, repair, migration, and other operations that can materially change the host.

The interface supports both English and Vietnamese.

## Important safety notes

- izz-immich runs as **root**.
- It can change firewall rules, packages, drivers, Docker configuration, mounts, data directories, and the Immich database schema during an explicit Update.
- Backup/restore is **not a true point-in-time filesystem snapshot**. The database is dumped before the media library is synchronized, so concurrent uploads/deletions can create a small consistency window.
- Disaster Recovery intentionally refuses configurations whose PostgreSQL ownership mapping cannot be handled safely, such as unsupported explicit non-root database users or Docker rootless/user-namespace cases.
- Network-security rollback requires a valid snapshot. The tool refuses to invent an “original state” when it cannot prove one.
- Immich Update requires a fresh complete pre-upgrade backup. Once the target version has started, database migrations may make downgrade unsafe; izz-immich therefore does not auto-downgrade.
- **Immich v4 is not supported yet.** Immich does not backport fixes to v3, so support for v4 is the next priority.
- **Restore refuses to run over a plain SSH session.** Open the tool inside `tmux`, so that a dropped connection cannot leave the database half-loaded.
- Back up important data before performing destructive operations.

For the full architecture, safety model, assumptions, and failure behavior, read [TECHNICAL-SPECIFICATION.md](TECHNICAL-SPECIFICATION.md).

## Main runtime paths

| Purpose | Default path |
|---|---|
| Immich application | `/opt/immich-app` |
| izz-immich state | `/var/lib/izz-immich` |
| Main log | `/var/log/izz-immich.log` |
| Backup mount | `/mnt/immich-backup` |
| Import mounts | `/mnt/izz-src-*` |
| Generated local homepage | `/opt/izz-immich/home.html` |

## License

MIT License. See [LICENSE](LICENSE).

Author: **DHD@VOZ**
