# izz-immich v4.1.0: Technical Specification

[English](TECHNICAL-SPECIFICATION.md) | [Tiếng Việt](TECHNICAL-SPECIFICATION.vi.md)  
[User README](README.md) | [README tiếng Việt](README.vi.md)

> **Document version:** 4.1.0  
> **Applies to:** izz-immich v4.1.0  
> **Last updated:** 2026-12-25  
> **Implementation:** one Bash tool run as root (interactive menu) with an optional local control panel written in Python

## 1. Purpose and scope

`izz-immich` is a host-level lifecycle and safety controller for an Immich deployment. It is not only an installer. It coordinates operating-system packages, Docker/Compose, storage discovery, hardware acceleration, media import, backup, restore, network security, repair, migration, diagnostics, and generated systemd jobs.

The primary design goal is to make destructive host-level operations **observable and reversible where practical**, and to **fail closed** when the tool cannot prove that a dangerous assumption is true.

This document describes the behavior implemented by v4.1.0. It intentionally records constraints and non-goals in addition to features.

## 2. Supported platform policy

### 2.1 Full-mutation platform

Ubuntu 24.04 LTS is the only platform on which v4.1.0 allows package/repository/driver mutation automatically.

On this platform, the tool may:

- install/remove Debian packages;
- configure Docker CE repositories;
- install GPU drivers/tooling;
- install UFW and unattended upgrades;
- install filesystem/storage tooling required by a workflow.

### 2.2 Safe Mode

If `apt-get`, `dpkg`, and `dpkg-query` exist but the OS is not Ubuntu 24.04, `PLATFORM_CAN_MUTATE=false`.

In Safe Mode:

- package/repository/driver mutation is denied;
- workflows may continue when their dependencies already exist;
- a workflow that requires a missing dependency must stop rather than silently modifying the unsupported host.

Systems without the apt/dpkg toolchain are refused.

## 3. Privilege, process, and filesystem model

### 3.1 Root requirement

The entry point refuses to run unless `EUID=0`. Root is required because the tool performs operations such as:

- package management;
- firewall changes;
- Docker daemon/container management;
- block-device read-only toggling;
- mount/RAID/LVM operations;
- systemd unit creation;
- writes below `/var/lib`, `/var/log`, `/usr/local/bin`, and `/etc`.

### 3.2 Default umask

The process sets:

```text
umask 077
```

State, temporary data, generated reports/configuration, and files that can contain secrets therefore default to private permissions unless explicitly relaxed.

### 3.3 Main paths

| Object | Default location |
|---|---|
| Immich application directory | `/opt/immich-app` |
| State directory | `/var/lib/izz-immich` |
| State file | `/var/lib/izz-immich/state` |
| State lock | `/var/lib/izz-immich/state.lock` |
| Saved API key | `/var/lib/izz-immich/api-key` |
| Main log | `/var/log/izz-immich.log` |
| Global instance lock | `/run/izz-immich.lock` |
| Cross-workflow operation lock | `/run/izz-immich-op.lock` |
| Backup mount | `/mnt/immich-backup` |
| Import mount prefix | `/mnt/izz-src` |
| Local homepage | `/opt/izz-immich/home.html` |
| Release script | `/usr/local/bin/izz-immich` |
| Generated backup script | `/usr/local/bin/izz-immich-backup.sh` |
| Firewall rollback helper | `/usr/local/bin/izz-firewall-rollback.sh` |
| Firewall subnet sync helper | `/usr/local/bin/izz-immich-firewall-sync.sh` |

## 4. State model and atomicity

Persistent state uses KEY=VALUE records.

`state_write_pairs()` provides the principal write primitive:

1. acquire an exclusive `flock` on the state lock;
2. build changes in temporary files located in the same directory;
3. validate state keys and reject newline-containing values;
4. preserve the previous state until the complete new state is ready;
5. commit using atomic rename.

The intent is that ENOSPC, EIO, an interrupted write, or a validation failure does not replace a known-good state file with a partial file.

Multi-key workflow transitions are written as one state transaction where the implementation needs consistency.

Immich Update adds persistent recovery state such as `UPDATE_IN_PROGRESS`, `UPDATE_STAGE`, `UPDATE_FROM_VERSION`, `UPDATE_TARGET_VERSION`, and `UPDATE_BACKUP_SET`. Successful completion clears the active recovery marker and records `LAST_UPDATE_*` metadata. These keys prevent a later Repair from accidentally selecting an older version after a target release may already have migrated the database.

## 5. Concurrency model

Two lock classes exist.

### 5.1 Global lock

`/run/izz-immich.lock` prevents multiple interactive instances of the control center from manipulating the host concurrently.

### 5.2 Operation lock

`/run/izz-immich-op.lock` is shared by operations that may mutate Immich data/configuration, including the generated backup job.

This is specifically intended to prevent races such as:

- Backup starting while Restore swaps PostgreSQL data;
- Repair recreating containers while another workflow changes Compose;
- a scheduled backup overlapping a migration-sensitive operation.

The scheduled backup uses a non-blocking lock. If another managed operation is active, the run exits with the dedicated “skipped/busy” result instead of changing the previous backup health status.

The Update workflow deliberately performs its fresh pre-upgrade backup before acquiring the mutation-phase operation lock, because the backup job itself uses the same lock. After backup completes, Update acquires `OP_LOCK` and revalidates both the running version and recovery set before any version-changing mutation.

## 6. Workflow persistence across reboot

Setup, Repair, and Migration can require a reboot, notably after NVIDIA driver changes.

Pending workflow state records the workflow name and context such as:

- application directory;
- port;
- mode;
- stage.

Resume logic validates the saved context. Missing or invalid context is treated as unsafe; the implementation does not silently substitute default values that could turn a reinstall into a fresh install or operate on the wrong directory.

## 7. Docker and Compose model

The tool expects Docker Engine with the Compose plugin.

Container lookup prefers Compose service identity and falls back to known historic container names where necessary. This avoids relying solely on a single hard-coded container name.

For Compose mutations, the design distinguishes:

- **base Compose**: user/upstream configuration that should be preserved where possible;
- **izz-immich-managed override**: e.g. `izz-hwaccel.yml`, which may be regenerated completely by the tool.

`COMPOSE_FILE` is modified only for the entry owned by izz-immich; unrelated user entries are preserved.

Resolved Compose output is used as an authority in workflows where textual YAML parsing would be unsafe, including PostgreSQL bind-source discovery.

## 8. Initial Setup

### 8.1 Preflight

Fresh setup verifies required basic commands, minimum root filesystem free space, and Internet reachability needed for installation.

### 8.2 Fresh-install safety

A fresh install is allowed only into a validated dedicated path.

If the directory is non-empty:

- `.env` + `docker-compose.yml` together may be treated as an interrupted/existing Immich installation and offered for adoption;
- arbitrary or incomplete existing content is refused.

The tool does not intentionally overwrite an arbitrary non-empty directory during fresh setup.

### 8.3 Generated configuration

Fresh setup:

- downloads Immich's Compose and example environment files;
- sets absolute `UPLOAD_LOCATION` and `DB_DATA_LOCATION`;
- generates a random database password;
- optionally rewrites the published port;
- stores `.env` and Compose with restrictive permissions;
- applies optional hardware acceleration;
- pulls images and starts Compose;
- verifies service state and Immich HTTP/API availability before recording installation state.

### 8.4 Reinstall semantics

If an installation already exists, Repair is recommended.

A forced reinstall:

- keeps the current `.env`;
- keeps the current base Compose graph;
- keeps data paths and port;
- attempts to preserve the exact running Immich version;
- snapshots configuration before recreation;
- uses a temporary environment override for the version when necessary;
- commits a persistent exact version pin only after the recreated deployment verifies successfully.

If the installed version cannot be determined, reinstall stops: following a moving tag could upgrade the database one-way.

A reinstall is therefore intentionally distinct from an upgrade.

## 9. Hardware acceleration

Hardware detection identifies NVIDIA, Intel, AMD, or no supported GPU.

### 9.1 NVIDIA

The workflow can install the NVIDIA driver and container toolkit on the fully supported platform. A reboot boundary is persisted and resumable.

The Compose override requests NVIDIA GPU resources and uses the CUDA machine-learning image.

### 9.2 Intel

The override passes `/dev/dri`, enables Quick Sync support for server transcoding, and selects the OpenVINO machine-learning image.

### 9.3 AMD

The override passes `/dev/dri` for VAAPI-capable server workloads.

### 9.4 Verification

After generating/changing the override, the tool runs Compose configuration resolution and inspects the resolved service blocks. If the expected GPU devices/images are not present, the change is rolled back.

The base Compose file is not treated as disposable solely because hardware acceleration is being configured.

## 10. Media Import architecture

### 10.1 Session ownership

An Import session mounts sources once and can perform multiple imports. Cleanup releases only resources recorded as created by that session.

Pre-existing MD arrays, LVM volume groups, or mounts are not intentionally stopped by session cleanup.

### 10.2 Source discovery

The workflow can handle:

- APFS;
- NTFS/NTFS3;
- exFAT;
- ext4;
- btrfs;
- supported RAID/LVM device stacks used by Synology-style disks.

Automatic mounting is scoped toward external/removable sources. Protected system/data disks are excluded from unsafe automatic behavior.

### 10.3 Read-only protection

Protection is layered:

1. filesystem mount options request read-only behavior, with `nosuid,nodev`;
2. where possible, the underlying block device is marked read-only using `blockdev --setro`;
3. cleanup only returns a device to read-write if the session itself changed it and it is safe to do so.

This protects against filesystems that may otherwise attempt journal/log recovery despite a nominal read-only workflow.

### 10.4 API key handling

The API key can optionally be saved under the private state directory with mode 600.

A saved key is offered by its last four characters and is never placed on a command line, where other local users could read it.

It is passed to the `immich-cli` container by environment rather than embedded in a persistent command file.

### 10.5 Import verification

The upload workflow parses the CLI result and can run a second upload pass as an integrity heuristic: a zero-new-upload result indicates that no additional source files were accepted on the second pass.

This is an application-level verification heuristic, not a cryptographic media archive proof.

## 11. immich-cli supply-chain identity

The CLI image is hard-pinned by OCI digest.

Local reuse follows an identity-first rule:

1. use the exact `repo@digest` reference when locally inspectable;
2. otherwise scan local image IDs and accept an image only when its `RepoDigests` contains the pinned digest;
3. otherwise pull the exact pinned digest;
4. if identity cannot be proven and pull is unavailable, fail rather than execute an unverifiable local image.

Classic `docker save`/`docker load` is not assumed to preserve `RepoDigests`. For fully air-gapped operation, an internal registry/mirror or image store that preserves manifest identity is the recommended mechanism.

Diagnostic text from this value-producing function is written to stderr so command substitution does not hide the actionable error.

## 12. Backup architecture

### 12.1 Layout and scheduling

Default mount: `/mnt/immich-backup`, mounted `nosuid,nodev`. The job accepts `nightly`, `verify`, `restoretest`, `accept` and `offline [UUID]`; without an argument it backs up.

The generated systemd timer runs at:

```text
03:17
```

The schedule is intentionally separated from Immich's commonly used internal database-backup time around 02:00.

### 12.2 Backup set contents

Each timestamped set contains:

- `immich-db.sql.gz`;
- configuration snapshot;
- manifest.

Sets live in `sets/<timestamp>/`. The library is one shared tree `library/`, not copied into every set. `versions/<run>/` holds earlier copies of changed files, and `catalog/` holds the file list with hashes (`catalog.db`, `SHA256SUMS`, `problems.txt`).

### 12.3 Database backup

The generated job resolves the PostgreSQL service/container and runs:

- `pg_dumpall --clean --if-exists`;
- compression through gzip;
- exit-status checks for every relevant pipeline stage;
- `gzip -t`;
- header validation for PostgreSQL cluster-dump format.

### 12.4 Library backup

`rsync -a` synchronizes the upload library without `--delete`. With `--backup`, the old copy of a changed file is moved to `versions/<run>/` first.

Immich's internal `UPLOAD_LOCATION/backups/` database-backup folder is excluded so the external backup job does not recursively preserve redundant internal dumps.

### 12.5 Configuration backup

The same set captures:

- `.env`;
- `docker-compose.yml`;
- existing active files referenced through `COMPOSE_FILE`.

Copies are verified with `cmp`.

### 12.6 Status model

Possible run outcomes include:

- `ok`;
- `partial`: database succeeded but library/configuration was incomplete;
- `failed`;
- busy/skip when the operation lock is held.

The last-status file is itself written atomically and consumed by the dashboard.

### 12.7 Retention

Sets older than 14 days are removed, but the newest 3 valid sets are always kept, as are sets that were already on a chosen disk. Old copies of original photos are never deleted automatically; only old thumbnails and encoded videos (older than 14 days) are.

### 12.8 Consistency limitation

The database is dumped first and the media library is synchronized afterwards.

Therefore the backup is **not a transactional point-in-time snapshot**. Concurrent uploads/deletions can produce a small mismatch between database state and copied files. The restore UI explicitly presents this limitation.

### 12.9 Unusual changes

More than 20 originals changed or vanished, a photo count of zero or down more than 20% (and at least 20), no users or more than half of them gone, or an empty database marks the run suspicious. Nothing is deleted and the run is `partial`. The operator accepts it with `izz-immich-backup.sh accept` only when the changes are their own.

### 12.10 Verification and restore test

Every night about 20 minutes are spent re-hashing part of the backup; `verify` reads everything. A damaged file is replaced only when the source is proven good, and the damaged copy is kept under `versions/damaged-<run>/`. While damage exists nothing is deleted.

Monthly, the newest dump is loaded into a throw-away PostgreSQL container without network. It needs spare space plus a 10 GB reserve on the Docker disk. Counts are compared and a sample of photo files is checked (up to 200 SHA-1).

### 12.11 Offline copy

`offline` lists disks. `offline <UUID>` copies the library, the versions and the newest complete, non-suspect set to `izz-immich-offline` on an ext4, xfs or btrfs disk. Nothing is formatted or deleted there. Disks shared with the system, the photos or the backup are refused, as is a run while the backup is suspicious or damaged. A reminder appears after 35 days.

Neither disk is encrypted by the tool. Both hold `.env` (database password) and a database dump with GPS positions and face data.

## 13. Restore and Disaster Recovery

### 13.1 Preflight philosophy

Restore attempts to prove critical assumptions before destructive work begins.

Checks include:

- backup dump readability and format;
- matching configuration availability;
- current/target data-path validation;
- expected mount presence;
- PostgreSQL bind source from Docker/Compose;
- target free space;
- filesystem identity for combined database/library capacity checks.

### 13.2 Mount safety

`fstab_mount_ancestor()` uses `findmnt --fstab`/libmount-derived target information instead of manually interpreting `/etc/fstab`.

For a destination below a configured mount point, the deepest applicable fstab ancestor is identified and `findmnt -M` is used to prove that the expected mount point is actually mounted.

This protects against a common disaster-recovery failure mode where `/data` is supposed to be a separate disk but is currently unmounted, causing writes to fall through to the root filesystem.

Mount expectations are checked again at the last practical moment before destructive restore steps.

### 13.3 Capacity checks

Database and library requirements are checked separately.

The target filesystem identity is resolved with `findmnt -T` using `MAJ:MIN`. When both destinations resolve to the same filesystem, the tool verifies combined required capacity rather than allowing two individually-passing checks to oversubscribe the same disk.

If filesystem identity required for this safety decision cannot be resolved, the workflow fails closed instead of silently skipping the combined check.

### 13.4 PostgreSQL bind verification

The intended `DB_DATA_LOCATION` must resolve to the PostgreSQL bind source derived from the running container or canonical `docker compose config --format json`.

After the backup's Compose configuration is restored, the bind is resolved again before PostgreSQL is allowed to operate. This detects a backup whose Compose graph would redirect the database to a different location.

### 13.5 Existing-database restore

When a current database exists:

1. stop Compose;
2. prove PostgreSQL is not still running;
3. move the existing database directory to a timestamped rollback location;
4. create the replacement directory using the old directory's ownership/mode reference;
5. restore configuration/database;
6. start and verify;
7. keep the rollback database until the user elects to delete it.

### 13.6 Disaster-recovery restore

When the target is new/empty, the tool can create a fresh PostgreSQL destination and restore into it.

Before this mode is allowed, runtime checks reject ownership models that izz-immich cannot safely infer, including unsupported explicit non-root PostgreSQL service users and Docker rootless/user-namespace mappings.

The implementation deliberately does **not** hard-code a host UID such as `999:999`.

### 13.7 Rollback behavior

Restore rollback is ordered. Services are not intentionally restarted unless the original database can be returned to its validated location.

If rollback itself cannot be completed safely, the workflow stops and prints manual-recovery instructions rather than starting PostgreSQL against an empty/incorrect directory.

### 13.8 Interrupted restore

Before the old database is moved aside, a marker (`RESTORE_IN_PROGRESS`, `RESTORE_DBDIR`, `RESTORE_DBOLD`, `RESTORE_RBDIR`) is written. It is cleared only when the restore has verified or the original database is back in place. While it exists, or when an empty database directory sits next to a `*.rollback-*` copy left by an older release, Update refuses to run and Repair offers to return to the old database instead of recreating containers. The unfinished database is renamed, never deleted.

Restore refuses to start when the process descends from `sshd`, because a dropped connection would kill it. Under `tmux` or `screen` it runs normally.

A verified restore also clears any unverified Update, so a later Repair cannot upgrade the restored database again.

## 14. Network security transaction

### 14.1 Tailscale-only mode

The mode is treated as a transaction:

1. detect conditions that make automatic rollback unsafe;
2. snapshot the pre-change UFW/Compose/Tailscale state;
3. generate rollback helper;
4. arm the dead-man timer and prove it is active;
5. apply UFW policy;
6. install verified/pinned `ufw-docker`;
7. bind Immich to loopback;
8. recreate Compose;
9. verify the actual listening socket;
10. configure/validate Tailscale Serve;
11. verify Immich through HTTPS;
12. require user confirmation from another tailnet device;
13. only then disarm the dead-man timer and persist managed mode.

A failed step triggers immediate rollback.

### 14.2 Foreign firewall stacks

Because the transaction may reset UFW and the rollback snapshot only understands the managed stack, detected foreign firewall/network chains are treated conservatively.

The tool does not offer a simple “force anyway” path for an environment it cannot restore semantically.

### 14.3 Docker subnet synchronization

`ufw-docker` is installed with actual Docker subnet information.

A generated synchronization service/timer fingerprints the Docker subnet set. Known Compose-changing workflows also trigger an immediate refresh; the timer serves as a safety net for changes outside the immediate workflow.

### 14.4 Tailnet policy limitation

Tailscale itself accepts traffic on `tailscale0` according to Tailscale policy. Host UFW is not presented as a per-tailnet-device authorization mechanism.

Use Tailscale ACLs/grants for restrictions inside the tailnet.

## 15. Dependency and supply-chain policy

Maintainer-selected immutable references are embedded in the source for privileged external dependencies.

v4.1.0 pins:

- `apfs-fuse` by Git commit;
- `immich-cli` by OCI digest;
- the NVIDIA verification image by digest;
- `ufw-docker` by Git commit.

Downloaded `ufw-docker` is syntax-checked, installed with restrictive permissions, checksummed, and can be reused offline only when the recorded commit/checksum matches.

A new dependency version is intended to be an explicit source/release change, not trust-on-first-use at each user's first run.

## 16. Immich Update

v3.4.0 introduced an explicit Update workflow. Update is intentionally separated from Repair and Reinstall.

The governing rule is:

- **Repair/Reinstall** should preserve the installed version whenever that version can be resolved;
- **Update** is the explicit workflow that moves from one exact Immich release to a newer exact stable release.

### 16.1 Eligibility and version discovery

Update requires:

- an existing `.env`;
- a working Docker daemon;
- an exact currently running Immich version resolved from the existing server container;
- a healthy Immich service that answers its local HTTP health check;
- no previous `UPDATE_IN_PROGRESS` recovery marker.

The newest release is looked up **within one major**, from the GitHub tags API or, when its quota is used up, from the repository's git endpoint; each candidate must have a published release page. `/releases/latest` is not used because it always points at the newest major. Stable targets are restricted to exact `vMAJOR.MINOR.PATCH` tags; moving tags such as `release` or `latest`, prereleases, and downgrades are rejected by the update validation logic.

### 16.2 Mandatory pre-upgrade recovery point

Update refuses to proceed without the generated izz-immich backup job and the expected backup-disk UUID mounted at the configured backup path.

Immediately before upgrade, the workflow runs a new backup and requires:

- a fresh timestamp after the Update operation started;
- backup result `ok`;
- matching backup UUID;
- `db=ok`;
- `library=ok`;
- `config=ok`;
- a readable gzip database dump;
- `.env` and `docker-compose.yml` in the set;
- the backup manifest's Immich version to match the currently running version.

The resulting set becomes the pre-upgrade recovery point referenced by the Update state.

### 16.3 Operator confirmation

Before mutation, the UI presents:

- current version;
- target version;
- recovery-point path;
- upstream release-notes URL;
- upstream upgrade-guide URL.

A major-version change receives an additional warning. The operator must confirm having reviewed release notes/breaking changes and then type the exact target version. A short countdown provides a final interrupt window.

### 16.4 Mutation transaction

After the fresh backup is complete, the mutation phase runs under `OP_LOCK` and revalidates the current version and backup set.

The workflow then:

1. resolves the current Compose graph with `IMMICH_VERSION=TARGET`;
2. pulls the exact target images;
3. writes persistent Update recovery state;
4. writes `IMMICH_VERSION=TARGET` to `.env`;
5. starts the target Compose stack;
6. refreshes managed Docker/UFW subnet state when applicable;
7. verifies Immich;
8. verifies that the actual running image version equals the requested target.

The target is persisted **before the first target start** because that start may run one-way database migrations. This prevents a later Compose or Repair action from accidentally starting an older version against a migrated database.

### 16.5 Success and failure semantics

On successful verification, active Update recovery keys are cleared and `LAST_UPDATE_FROM`, `LAST_UPDATE_TO`, `LAST_UPDATE_BACKUP_SET`, and `LAST_UPDATE_TIME` are recorded.

If target startup or verification fails after the target pin is written:

- izz-immich does **not** automatically restore the old version;
- `UPDATE_IN_PROGRESS` remains set;
- the target remains pinned;
- the pre-upgrade recovery-point path remains available;
- a new Update is blocked.

The operator is directed either to Repair the pinned target or to use Backup & Restore with the pre-upgrade recovery point if database recovery is required.

This is deliberate: image/config rollback alone is not treated as a safe database downgrade.

### 16.6 Supported Immich generation

`IMMICH_MAX_MAJOR` (4) is the newest major this release was tested with. Update, adopt and reinstall never move past it, whether the target is offered or typed. A fresh install uses `IMMICH_INSTALL_MAJOR` (3). `IMMICH_SECURITY_FLOOR` (v3.4.3) is the oldest release without a known critical flaw; the dashboard warns below it, and a fresh install falls back to it when GitHub cannot be read.

## 17. Repair

Repair is the preferred response when an existing installation is unhealthy.

In v4.1.0, Repair is version-preserving by design:

- when an exact version can be resolved from the existing server container, Repair normalizes `.env` to that exact version before pulling;
- when an exact version already exists in `.env`, it is reused;
- Repair pulls and recreates only that exact version;
- if neither the existing container nor `.env` can prove an exact version, Repair stops instead of pulling a moving tag that could implicitly upgrade the database.

When `UPDATE_IN_PROGRESS=1`, Repair uses only `UPDATE_TARGET_VERSION`. It does not revert to the pre-update version. If Repair successfully verifies the target version, it can finalize the Update state.

The design still treats a “clean upstream reset” of configuration as a separate explicit action from routine container recreation; custom Compose is not assumed disposable.

## 18. Migration

### 18.1 Preparation

The source-machine profile records items including:

- CPU/GPU class;
- boot mode;
- application directory;
- Immich port;
- root filesystem UUID;
- ESP UUID;
- Immich version.

Migration can snapshot the base Compose file and capture each container's exact restart policy.

### 18.2 Auto-start suppression

Where selected, restart policies are temporarily changed so containers do not automatically start on the destination before the operator has verified storage, boot, and hardware state.

The original policies are stored and later restored individually.

### 18.3 Destination recovery

On the new machine the workflow can:

- compare old/new GPU and boot mode;
- inspect or repair `/boot/efi`/fstab association in UEFI mode;
- install/resume NVIDIA driver work when required;
- restore and verify original restart policies;
- regenerate hardware acceleration if hardware changed;
- start Compose and verify Immich.

Automatic startup is refused if the original restart-policy state cannot be fully restored and verified.

## 19. Dashboard and Diagnostics

`health_snapshot()` provides a common health view for the dashboard and related decisions.

It evaluates, among other things:

- Docker daemon availability;
- Immich service state;
- free space across filesystems that hold Immich data;
- backup timer/status/age, and the results the backup job leaves on the registered disk: damaged files (`.izz-integrity`), a failed restore test (`.izz-restoretest`), unusual changes (`.izz-suspect`);
- Tailscale availability;
- managed firewall state;
- an incomplete/unverified Immich Update recovery marker.

The control panel gets the same kind of information as JSON from `izz-immich api status`; a value that cannot be measured is `null`, never 0. Unused space in the data LVM volume group is reported with the command to extend it; the tool does not run it.

The dashboard converts these into user-facing action items such as low disk space, missing/stale/partial backups, partially running Immich services, or an Update that requires Repair/Restore attention.

Diagnostics can:

- run a full system check;
- display tool logs;
- export a support report.

The export path applies redaction rules for common password/token/API-key patterns and Tailscale IP addresses, but users are still instructed to review the report before sharing.

## 20. Generated scripts and units

The tool generates several privileged helpers, notably backup and firewall synchronization/rollback scripts.

Where implemented, generated scripts are:

1. rendered to a private temporary path;
2. syntax-checked with `bash -n`;
3. installed to a temporary destination;
4. atomically renamed into the operational location.

Older generated jobs can be regenerated when the main izz-immich version changes.

## 21. Error handling and cleanup

Signal handling covers `INT`, `TERM`, and `HUP`.

Global cleanup is responsible for private temporary data, tracked import resources, pull processes, and active transaction cleanup.

Special behavior exists for Import: an interrupt during an upload cancels that upload without necessarily tearing down the entire import session, allowing the mounted sources to be reused for a retry.

Network transactions are treated specially: failure to roll back a partially-applied security transaction is surfaced prominently and the snapshot is kept for manual recovery.

Update has a separate recovery model: once the target version is pinned and may have started database migration, interruption/failure does not trigger an automatic version downgrade. Persistent Update state is left for Repair or Restore.

## 22. User interface and language model

The TUI uses `whiptail` after the initial language/consent stage.

Language selection is available in Vietnamese and English and can be changed in both modes. The first question suggests Vietnamese when the locale of the user (under sudo, of the session behind it) starts with `vi`, else English; without a saved choice the API and `web` follow the same rule. Programs asked before any action (`lspci`, `lsblk`, `nvidia-smi`, `tailscale`) have time limits; an unanswered Tailscale Serve query is "unknown", never "free". Menus are structured into:

- Simple mode: routine use, checks of the backup, control panel, alerts, security check, tool update;
- Advanced mode: administration, backup/restore, controlled Immich Update, security, setup/repair, migration.

Advanced mode contains operations with larger blast radius and is intentionally separated from common daily tasks.

The control panel (sections 23 and 24) is a second interface in the same two languages. Restore and network security changes stay in the terminal.

## 23. Control panel (web panel)

### 23.1 Processes and rights

```text
browser -- SSH tunnel or tailscale serve --> izz-immich-web.service (user izz-web, 127.0.0.1:8686)
    --> /run/izz-immich/helper.sock --> izz-immich-helper.service (root, fixed action list)
    --> izz-immich-job@<id>.service (root): izz-immich api run <action> k=v...
izz-immich-collector.service (root, every 30 s): izz-immich api status --> /run/izz-immich/status.json
izz-immich-telegram.service (user izz-tele): reads status.json, history, job.json --> api.telegram.org
```

- `izz-immich-web.socket` holds the port, so no other program can take it while the page restarts.
- The page is a system user without shell, home, `docker` or `sudo` group. Its unit allows loopback traffic only and hides the Docker, D-Bus and Tailscale sockets.
- The helper has no capability and no network. It checks the peer UID (`SO_PEERCRED`), accepts only the fixed action list, and checks the PIN itself.
- Plans are prepared by `izz-immich-plan@.service`. Plan ids are random, single use and valid for 5 minutes.
- Job and collector units deliberately do not use mount-namespace sandboxing: mounts made or observed there would differ from those of the machine.
- Disk health: `smartctl --json=c -n standby,3 -i -H -A` for every SATA, SAS and NVMe disk, once an hour in the background, kept in `/var/lib/izz-immich/smart.cache`. A disk that gives no answer keeps its last one until the restart. Error counters that never go down are news for 30 days after they grow. `web install` installs `smartmontools` and switches its service off; without it, or for a disk that gives no SMART data (many RAID controllers, USB adapters and virtual disks), the health is shown as not known.
- The server is Python standard library only. Python 3.12 or newer is required.

### 23.2 Files

| Path | Owner, mode | Content |
|---|---|---|
| `/usr/local/bin/izz-immich` | root 0755 | the release script |
| `/opt/izz-immich/releases/<version>`, `/opt/izz-immich/current`, `/opt/izz-immich/web` | root | unpacked page |
| `/run/izz-immich/status.json` | root:izz-web 0640 | status |
| `/var/lib/izz-immich-jobs/<id>/` | root:izz-web 0750 | job and events |
| `/var/lib/izz-immich-history/history.db` | root:izz-web 0640 | measurement history |
| `/var/lib/izz-immich-web/web.db` | izz-web | paired devices, used codes, activity |
| `/var/lib/izz-immich/pin`, `alerts.json` | root, private | PIN hash (scrypt), alert settings |

### 23.3 Installation and lifecycle

Commands: `web install [--port N]`, `pair`, `status`, `off`, `on`, `tailscale [off]`, `pin-reset`, `remove`, `help`.

`web install` requires the terms to be accepted on a real terminal and runs the security check first. A verdict of suspicious or unknown (including a 150 s timeout) refuses installation; a review verdict requires the operator to type `install` (`cai` in Vietnamese). Releases are unpacked side by side; if the new page fails its checks, the previous one is restored.

`web off` first withdraws the Tailscale address and verifies that nothing in Tailscale still leads to the port, then stops the page. The systemd socket keeps the port and answers with a static notice (every API returns 503). `web on` publishes it again if it was published. The port cannot be changed while the page is published. Tailscale Funnel is refused. Publishing uses HTTPS port 10443. `web remove` keeps photos, Immich, backups, history and the tool, and asks about the paired-device list.

### 23.4 Pairing, sessions, PIN

- The pairing code has 26 characters, works once, for 10 minutes. A wrong code never cancels it; wrong attempts are rate limited.
- While pairing, the browser creates a non-exportable ECDSA P-256 key with WebCrypto (IndexedDB). There is no weaker fallback. A session is opened by signing a one-time challenge bound to the origin.
- A device stays paired for 30 days after its last visit. It is valid only at the origin where it was paired. A session token ends after 15 quiet minutes and at every server restart.
- The PIN is exactly 6 digits, obvious patterns rejected, stored with scrypt. It is set only at the terminal (`web install`, `web pin-reset`). Five wrong tries lock it for 15 minutes, doubling.
- The PIN is required for actions of risk `high` and for removing another device. Whoever holds an unlocked paired device can view everything and start low and medium risk actions.
- Every POST requires a matching `Origin` and, except pairing and session, a CSRF header. Unknown `Host` values are refused. Cookies are `HttpOnly`, `SameSite=Strict`. Answers pass a secret redaction rule; addresses and host names are not removed.

## 24. Actions of the control panel

| Action | Risk |
|---|---|
| `docker.start`, `immich.start`, `backup.run`, `backup.mount`, `backup.timer`, `backup.verify`, `backup.restoretest`, `tailscale.up` | low |
| `immich.repair`, `disk.clean`, `data.mount`, `tailscale.serve` | medium |
| `backup.setup`, `immich.update`, `immich.setup`, `system.update`, `tool.update` | high (PIN) |

The flow is plan, confirm, run. There is no action for restore, delete, format, downgrade, firewall, or free-form paths and commands. A run reports success only after an independent measurement. One job runs at a time. After a reboot a job left `running` becomes `interrupted` and is never restarted by itself. `disk.clean` only removes old images, journal and apt cache, never photos, databases or backups. `tailscale.serve` puts the machine name in the public certificate log.

`system.update` installs waiting packages for one of `ubuntu`, `docker`, `tailscale`. `ubuntu` runs `apt-get upgrade --with-new-pkgs`, so Docker and Tailscale are included when they wait. It removes nothing, keeps edited configuration files, does not change the Ubuntu release and does not restart the machine. It refuses with half-installed packages, less than 3 GB free on `/`, less than 300 MB on a separate `/boot` when a kernel is due, an unfinished restore or Immich update, or a database that is not in place when Docker would restart. Success needs a new simulation without any of the wanted packages, a clean `dpkg --audit`, and Docker, Immich and Tailscale running again if they ran before.

## 25. Phone alerts

Off by default and configured as root, in the terminal menu (Phone alerts) or by command:

```bash
python3 -I /opt/izz-immich/web/collector.py --setup-ntfy [URL]
python3 -I /opt/izz-immich/web/collector.py --test-alert
python3 -I /opt/izz-immich/web/collector.py --mute HOURS        # 0..720, 0 unmutes
python3 -I /opt/izz-immich/web/collector.py --alerts-off
```

The collector sends after 3 consecutive measurements, repeats a lasting problem at most once per 24 hours and reports recovery. A problem that could not be measured is never reported as recovered; an overdue integrity check or restore test holds back only the news about damaged backups, not about other backup problems. Messages contain fixed sentences and codes only; `info` findings are not sent. `web off` leaves alerts running, `web remove` stops them.

**Telegram bot** (`izz-immich telegram ...`, `web/telegram_bot.py`, `izz-immich-telegram.service`). The collector sends to ntfy only; the bot alone sends to Telegram, with the same alert rules.

- It only looks: no command changes anything, the unit has no Unix sockets (so neither `helper.sock` nor `docker.sock`), its own user `izz-tele`, outgoing long polling only, no webhook, no open port. On the server itself it reaches only the DNS of systemd-resolved.
- Token: `/var/lib/izz-immich/telegram-token` (root 0600); the bot gets a copy through `LoadCredential`. It is never on a command line, in a log or on the page.
- Pairing: a 50-bit code that works once, for 10 minutes; 10 people at most. Only the private chat of a paired person is answered; for buttons both the person and the chat are checked. Strangers get no reply. 20 questions a minute per person. Messages older than 2 minutes are dropped.
- Measurements older than 180 seconds are UNKNOWN. Messages consist of sentences in the source, numbers, versions and the tailnet address of the page.
- Offline: retries slow down to every 5 minutes, alerts wait in a queue for 12 hours. A message can arrive twice if the connection breaks just after Telegram took it. 401 and 409 are shown by `telegram status` and raise the issue `TELEGRAM_FAILED`.

## 26. Security check

Read-only. It reports:

- patches: pending security updates, required reboot, minimum versions of Docker (29.10.2) and Tailscale (1.104.4). These minimums are dated 2026-12-23 and expire on 2027-03-23;
- signs: extra UID 0 accounts, `ld.so.preload`, programs running from `/tmp` or from deleted files, an exposed Docker API, unknown privileged containers, root or `docker.sock` mounts;
- changes against a saved baseline (SSH keys, services, timers, cron, listening ports).

Key and cron files are read only when ordinary and at most 1 MB, with time limits. The check never states that a machine is clean, because root can hide. The baseline is saved from the terminal menu, only after the report was shown and a word was typed; with suspicious signs it is refused unless a separate confirmation is typed. Until one exists the check is reported as incomplete and `web install` asks for a review.

## 27. Immich v4 upgrade

Offered in the menu and on the control panel (`immich.update`, PIN). In the menu a newer v3 stays the recommended choice; the page offers v4 when no newer v3 exists. Older generations go to v3 first. Requirements: Immich v3.4.3 or later and healthy, a fresh backup, a passed restore test of that very set, VectorChord 0.4 or later (the database image may be raised to 0.4.3, still PostgreSQL 14), at least 10 GB free on the system disk. Phones need app v3 or later. The Compose file gains `./cache:/cache`. Photos, users and albums are counted before and after. The only way back is restoring the backup.

PostgreSQL 19 is a separate optional step, in the terminal menu only; the old cluster is kept as `<DB_DATA_LOCATION>/14.bak`.

## 28. Self-update of the tool

The tool accepts a release only when `izz-immich.sh.sig` verifies with `ssh-keygen -Y verify` against a key in `SU_PUBLIC_KEYS` (namespace `izz-immich-release`), and the signed file is exactly the requested, newer version. It tests the new file, keeps the old one, and puts the old one back if the new version cannot read the machine state or its page fails. In 4.1.0 `SU_PUBLIC_KEYS` is empty, so self-update is off. See `docs/SIGNING.md`. A first download cannot be verified this way.

## 29. Build and clients

`build/build.sh` joins the script, `lib/*.sh` and the web files into `dist/izz-immich.sh`; `build/sign.sh` signs it offline. The build also writes `dist/client/`: the connect blocks with the version, the SHA-256 of that very file and its download address filled in. A published build is committed unchanged under `release/vX.Y.Z/`; `tests/release-check.sh` rebuilds it and compares. It stops when a field is left unfilled or a `.ps1` file has lost its byte order mark. The file in the repository root alone does not carry the control panel.

`client/` holds blocks for Windows PowerShell and macOS or Linux terminals: connect through an SSH tunnel (the server fingerprint is checked), install only a file with the expected SHA-256, copy photos to `~/izz-inbox/` with hash comparison, and turn SSH password login off with a 10-minute rollback.

## 30. Explicit limitations and non-goals

### 30.1 Backup is not a filesystem snapshot

Database and media are captured sequentially, not from a filesystem/database-wide snapshot transaction.

### 30.2 Rootless/userns Disaster Recovery is not automatically mapped

The tool refuses unsupported ownership-mapping cases instead of assuming a host UID.

### 30.3 Foreign firewall/network stacks are not automatically merged

A host running K3s, Calico, custom iptables/nftables orchestration, or another complex network stack may be rejected by the managed Tailscale-only transaction.

### 30.4 Tailscale-only is not a tailnet ACL engine

It protects exposure from LAN/Internet and publishes Immich through Tailscale, but does not replace Tailscale ACLs/grants.

### 30.5 Air-gapped CLI identity must remain verifiable

A local image that merely has the expected tag is not considered trusted. Classic `docker save/load` is not assumed to preserve RepoDigests.

### 30.6 Full package mutation is limited to Ubuntu 24.04

Other apt/dpkg hosts are intentionally conservative until explicitly validated by the project.

### 30.7 Update does not implement automatic downgrade

Once a target release may have migrated the database, izz-immich does not treat starting an older image as a safe rollback. Recovery is based on the pre-upgrade backup set rather than automatic image downgrade.

### 30.8 Immich v4 is one-way

After the upgrade in section 27 the only way back to v3 is restoring the backup. A fresh install starts on v3, and no version after v4 is supported.

### 30.9 Interrupted restore

The recovery marker covers a killed process or a power cut. Returning to the old database is offered by Repair and is not automatic. Versions up to v3.4.0 do not know the marker: do not go back to them while a restore is unfinished.

### 30.10 Not yet available

- Self-update: no signing key in this version.
- Alerts cannot be set up or viewed from the control panel.
- "Undo" of Tailscale-only mode restores the earlier Compose snapshot, so later Compose edits are lost.
- 4.1.0 has been used in full on one real home server only; other hardware is covered by automated tests alone.

## 31. Operational security assumptions

The design assumes:

- the administrator intentionally grants root;
- the host's kernel, Docker daemon, and package manager are part of the trusted computing base;
- local root can read izz-immich state and any saved API key;
- the user verifies backups independently before relying on them as the only copy;
- important data exists on storage that the OS reports truthfully;
- external upstream services may be unavailable, therefore immutable local reuse is preferred where identity can be proven;
- upstream Immich release metadata and release pages used by Update are reachable and trustworthy enough for version discovery, while actual container identity remains controlled by exact release tags.

## 32. Versioning and documentation discipline

This specification is tied to **v4.1.0**.

Future functional or safety changes should update:

- the script version;
- both language variants of the README;
- both language variants of this Technical Specification;
- dependency pins when intentionally changed.
