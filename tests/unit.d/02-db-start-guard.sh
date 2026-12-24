# shellcheck shell=bash
# Task 02: PostgreSQL must never be started on a data directory that lost its
# database (disk not mounted, directory gone or empty, unfinished restore):
# the image would silently create an EMPTY database there and Immich would show
# the create-admin page as if every photo were gone.
echo "== database start guard"

NEW_OK='chưa từng có ảnh'
nodb() { fresh; rm -r "$TT/app/postgres"; if [ "${1:-missing}" = empty ]; then mkdir "$TT/app/postgres"; fi; }
half() { fresh; mv "$TT/app/postgres" "$TT/app/postgres.rollback-20261201-010101"; mkdir "$TT/app/postgres"
    mkdir -p "$TT/state/restore-rollback-20261201-010101"; cp "$TT/app/.env" "$TT/app/docker-compose.yml" "$TT/state/restore-rollback-20261201-010101/"; }
pg18() { nodb empty; mkdir -p "$TT/app/postgres/18/docker"; echo 18 > "$TT/app/postgres/18/docker/PG_VERSION"; }
not_started() { hasnt "$1: no container is started" "up -d" "$(cat "$TT/docker.log")"; }
is_started()  { has "$1: containers are started" "up -d" "$(cat "$TT/docker.log")"; }
# The database directory is a configured mountpoint whose disk is not attached.
UNMOUNTED='fstab_mount_ancestor(){ case "$1" in "$TT/app/postgres"*) echo "$TT/app/postgres";; esac; }; '
QUIET='install_docker_ce(){ :; }; firewall_sync_after_compose(){ :; }; '

# ---- What counts as a database ------------------------------------------------
fresh; o=$(run 'db_dir_has_cluster "$TT/app/postgres"; echo rc=$?');             has "cluster: classic layout" "rc=0" "$o"
pg18;  o=$(run 'db_dir_has_cluster "$TT/app/postgres/"; echo rc=$?');            has "cluster: Postgres 18 layout" "rc=0" "$o"
for k in missing empty; do nodb $k; o=$(run 'db_dir_has_cluster "$TT/app/postgres"; echo rc=$?'); has "cluster: $k directory is none" "rc=1" "$o"; done
nodb empty; mkdir -p "$TT/app/postgres/18/docker" "$TT/app/postgres/old/docker"; echo 14 > "$TT/app/postgres/old/docker/PG_VERSION"
o=$(run 'db_dir_has_cluster "$TT/app/postgres"; echo rc=$?; db_dir_has_cluster ""; echo empty=$?'); has "cluster: unfinished or unrelated directory is none" "rc=1" "$o"; has "cluster: empty argument is none" "empty=1" "$o"

# ---- Where the database is ----------------------------------------------------
fresh; sed -i 's#^DB_DATA_LOCATION=.*#DB_DATA_LOCATION=./postgres#' "$TT/app/.env"; o=$(run 'db_host_dir "$TT/app"'); [ "$o" = "$TT/app/postgres" ] && ok "relative path is resolved" || bad "relative path" "$o"
fresh; o=$(run 'docker(){ case "$*" in "compose config --format json") echo "{\"services\":{\"database\":{\"volumes\":[{\"type\":\"bind\",\"source\":\"/data/pg\",\"target\":\"/var/lib/postgresql/data\"}]}}}";; esac; }; db_host_dir "$TT/app"'); [ "$o" = /data/pg ] && ok "the resolved Compose bind wins over .env" || bad "compose bind" "$o"
fresh; sed -i '/^DB_DATA_LOCATION/d' "$TT/app/.env"
VOL='docker(){ echo "docker $*" >> "$FAKE_LOG"; case "$*" in "compose config --format json") echo "{\"services\":{\"database\":{\"volumes\":[{\"type\":\"volume\",\"source\":\"pg\",\"target\":\"/var/lib/postgresql/data\"}]}},\"volumes\":{\"pg\":{\"name\":\"app_pg\"}}}";; "volume inspect"*app_pg) echo "$TT/vol";; esac; }; '
mkdir "$TT/vol"; echo 14 > "$TT/vol/PG_VERSION"; o=$(run "$VOL"'refuse_unsafe_db_start "$TT/app"; echo rc=$?'); has "a database in a named volume is accepted" "rc=0" "$o"
rm "$TT/vol/PG_VERSION"; o=$(run "$VOL"'refuse_unsafe_db_start "$TT/app"; echo rc=$?'); has "an empty named volume is refused" "rc=1" "$o"
o=$(run 'refuse_unsafe_db_start "$TT/app"; echo rc=$?'); has "unknown location is refused" "rc=1" "$o"; has "unknown location is explained" "Không xác định được" "$(cat "$TT/wt.log")"

# ---- The guard itself ---------------------------------------------------------
fresh; o=$(run 'refuse_unsafe_db_start "$TT/app"; echo rc=$?'); [ "$o" = rc=0 ] && [ ! -s "$TT/wt.log" ] && ok "a present database passes without a word" || bad "present database" "$o"
pg18;  o=$(run 'refuse_unsafe_db_start "$TT/app"; echo rc=$?'); has "a Postgres 18 database passes" "rc=0" "$o"
for k in missing empty; do nodb $k; o=$(run 'refuse_unsafe_db_start "$TT/app"; echo rc=$?'); has "$k database is refused" "rc=1" "$o"; has "$k database: the directory is named" "$TT/app/postgres" "$(cat "$TT/wt.log")"; done
half; o=$(run 'refuse_unsafe_db_start "$TT/app"; echo rc=$?'); has "unfinished restore is refused" "rc=1" "$o"; has "unfinished restore points to Repair" "Sửa lỗi" "$(cat "$TT/wt.log")"
fresh; o=$(run "$UNMOUNTED"'refuse_unsafe_db_start "$TT/app"; echo rc=$?'); has "shadow database on an unmounted mountpoint is refused" "rc=1" "$o"; has "the mountpoint is named" "$TT/app/postgres" "$(cat "$TT/wt.log")"
fresh; o=$(run 'fstab_mount_ancestor(){ case "$1" in "$TT/app/library"*) echo "$TT/app/library";; esac; }; refuse_unsafe_db_start "$TT/app"; echo rc=$?'); has "unmounted photo disk is refused too" "rc=1" "$o"
nodb; echo "0|$NEW_OK" > "$TT/ans"; o=$(run 'refuse_unsafe_db_start "$TT/app"; echo rc=$?'); has "without 'ask' there is no question and no way through" "rc=1" "$o"

# ---- Repair -------------------------------------------------------------------
for k in missing empty; do
    nodb $k; printf '0|\n0|\n' > "$TT/ans"; o=$(run "$QUIET"'module_repair; echo rc=$?'); not_started "repair, $k database"; has "repair, $k database: fails" "rc=1" "$o"
done
fresh; echo '0|' > "$TT/ans"; o=$(run "$QUIET"'module_repair'); is_started "repair, healthy database"
pg18; echo '0|' > "$TT/ans"; o=$(run "$QUIET"'module_repair'); is_started "repair, Postgres 18 database"
fresh; echo '0|' > "$TT/ans"; o=$(run "$QUIET$UNMOUNTED"'module_repair; echo rc=$?'); not_started "repair, disk not mounted"; has "repair, disk not mounted: fails" "rc=1" "$o"
half; echo '0|' > "$TT/ans"; o=$(run "$QUIET$UNMOUNTED"'module_repair; echo rc=$?'); not_started "repair, disk not mounted, old rollback copy"
[ -f "$TT/app/postgres.rollback-20261201-010101/PG_VERSION" ] && ok "repair does not move a rollback copy under an unmounted mountpoint" || bad "rollback copy was moved" "$o"
nodb; printf '0|\n0|\n' > "$TT/ans"; o=$(FAKE_DOCKER=down run "$QUIET"'systemctl(){ echo "SYSTEMCTL $*"; }; sleep(){ :; }; module_repair; echo rc=$?'); hasnt "repair does not start Docker on a missing database (restart policies)" "SYSTEMCTL start docker" "$o"
# Docker is stopped and its containers carry "restart: always": starting the
# daemon starts PostgreSQL at once, before any "compose up" of this tool.
DAEMON='systemctl(){ case "$*" in "start docker"|"restart docker") echo DAEMON-STARTED >> "$TT/daemon"; [ -e "$TT/app/postgres/PG_VERSION" ] || { mkdir -p "$TT/app/postgres"; echo NEW > "$TT/app/postgres/PG_VERSION"; }; export FAKE_DOCKER=up;; esac; }; sleep(){ :; }; docker_pkg_broken(){ return 1; }; '
daemon() { if [ -e "$TT/daemon" ]; then echo yes; else echo no; fi; }
stays_off() { [ "$(daemon)" = no ] && ok "$1: Docker stays off" || bad "$1: Docker was started" "$o"; [ "$(cat "$TT/app/postgres/PG_VERSION" 2>/dev/null)" != NEW ] && ok "$1: no empty database appears" || bad "$1: an empty database was created"; }
for k in missing empty; do nodb $k; printf '0|\n0|\n' > "$TT/ans"; o=$(FAKE_DOCKER=down run "$DAEMON"'module_repair'); stays_off "repair, Docker off, $k database"; done
fresh; printf '0|\n0|\n' > "$TT/ans"; o=$(FAKE_DOCKER=down run "$DAEMON$UNMOUNTED"'module_repair'); stays_off "repair, Docker off, disk not mounted"
fresh; sed -i '/^DB_DATA_LOCATION/d' "$TT/app/.env"; printf '0|\n0|\n' > "$TT/ans"; o=$(FAKE_DOCKER=down run "$DAEMON"'module_repair'); stays_off "repair, Docker off, unknown location"
fresh; printf '0|\n0|\n' > "$TT/ans"; o=$(FAKE_DOCKER=down run "$DAEMON"'module_repair'); [ "$(daemon)" = yes ] && ok "repair, Docker off, healthy database: Docker is started" || bad "healthy database: Docker not started" "$o"
fresh; echo '0|' > "$TT/ans"; o=$(run 'install_docker_ce(){ rm -r "$TT/app/postgres"; }; module_repair; echo rc=$?'); not_started "repair, database lost while working"

# ---- A new database only when there never were photos -------------------------
nodb; printf '0|%s\n0|\n' "$NEW_OK" > "$TT/ans"; o=$(run "$QUIET"'module_repair'); is_started "typed 'never had photos'"
nodb; printf '0|  Chua tung  co anh \n0|\n' > "$TT/ans"; o=$(run "$QUIET"'module_repair'); is_started "typed without accents"
nodb; printf '0|co\n0|\n' > "$TT/ans"; o=$(run "$QUIET"'module_repair'); not_started "wrong words typed"
nodb; printf '1|%s\n0|\n' "$NEW_OK" > "$TT/ans"; o=$(run "$QUIET"'module_repair'); not_started "cancelled"
past() {   # past <label> <setup code>: evidence of old photos closes the way to a new database
    nodb; eval_past "$2"; printf '0|%s\n0|%s\n0|\n' "$NEW_OK" "$NEW_OK" > "$TT/ans"; o=$(run "$QUIET"'module_repair; echo rc=$?'); not_started "$1"; has "$1: fails" "rc=1" "$o"; }
eval_past() { case "$1" in
    set)      mkdir -p "$TT/bk/sets/20261201-000000"; touch "$TT/bk/sets/20261201-000000/immich-db.sql.gz" ;;
    failed)   mkdir "$TT/app/postgres.failed-1"; echo 14 > "$TT/app/postgres.failed-1/PG_VERSION" ;;
    renamed)  mkdir -p "$TT/app/postgres.old/18/docker"; echo 18 > "$TT/app/postgres.old/18/docker/PG_VERSION" ;;
    photo)    mkdir -p "$TT/app/library/upload/u"; touch "$TT/app/library/upload/u/a.jpg" ;;
    bkphoto)  mkdir -p "$TT/bk/library/upload"; touch "$TT/bk/library/upload/a.jpg" ;;
    bkgone)   sed -i 's/^BACKUP_UUID=.*/BACKUP_UUID=not-attached/' "$TT/state/state" ;;
    esac; }
past "a backup set exists" set
past "a failed restore left a database" failed
past "a renamed database directory exists" renamed
past "photos are in the library" photo
past "photos are in the backup" bkphoto
past "the backup disk is not attached (unknown)" bkgone; has "the missing backup disk is named" "Ổ sao lưu" "$(cat "$TT/wt.log")"
nodb; mkdir -p "$TT/app/library/upload"; touch "$TT/app/library/upload/.immich"; printf '0|%s\n0|\n' "$NEW_OK" > "$TT/ans"; o=$(run "$QUIET"'module_repair'); is_started "Immich's own marker files are not photos"

# ---- Setup: reinstall, adopt, resume, fresh -----------------------------------
WIZ='preflight_setup(){ :; }; install_docker_ce(){ :; }; firewall_sync_after_compose(){ :; }; '
nodb; printf '0|2\n0|\n0|\n' > "$TT/ans"; o=$(run "$WIZ"'setup_wizard; echo rc=$?'); not_started "reinstall, missing database"
fresh; printf '0|2\n0|\n0|\n' > "$TT/ans"; o=$(run "$WIZ"'setup_wizard; echo rc=$?'); is_started "reinstall, healthy database"
fresh; printf '0|2\n0|\n0|\n' > "$TT/ans"; o=$(run "$WIZ$UNMOUNTED"'setup_wizard; echo rc=$?'); not_started "reinstall, disk not mounted"
fresh; printf '0|2\n0|\n0|\n' > "$TT/ans"; o=$(run "$WIZ"'pull_guarded(){ rm -r "$TT/app/postgres"; }; setup_wizard; echo rc=$?'); not_started "reinstall, database lost during the download"
nodb; printf 'PENDING_WORKFLOW=setup\nPENDING_APP_DIR=%s\nPENDING_PORT=2283\nPENDING_MODE=reinstall\n' "$TT/app" >> "$TT/state/state"; printf '0|\n0|\n' > "$TT/ans"
o=$(run "$WIZ"'resume_pending; echo rc=$?'); not_started "resumed reinstall, missing database"
# The state no longer knows the installation, the files are still there.
ADOPT="$WIZ"'APP_DIR=/nonexistent; setup_wizard; echo rc=$?'
forget() { printf 'ACCEPTED_TERMS=5\n' > "$TT/state/state"; printf '0|1\n0|\n0|\n0|\n' > "$TT/ans"; }
for k in missing empty; do nodb $k; printf '0|2\n0|\n0|\n' > "$TT/ans"; o=$(FAKE_DOCKER=down run "$DAEMON"'preflight_setup(){ :; }; setup_wizard'); stays_off "reinstall, Docker off, $k database"; done
nodb; eval_past photo; forget; o=$(FAKE_DOCKER=down run "$DAEMON"'preflight_setup(){ :; }; APP_DIR=/nonexistent; setup_wizard'); stays_off "adopting, Docker off, photos without database"
nodb; forget; o=$(run "$ADOPT"); is_started "adopting a setup that never had a database"
nodb empty; forget; o=$(run "$ADOPT"); is_started "adopting a setup with an empty database directory"
half; forget; o=$(run "$ADOPT"); not_started "adopting an unfinished restore"; has "the adopted folder is remembered, so Repair can work on it" "APP_DIR=$TT/app" "$(cat "$TT/state/state")"
half; forget; printf 'RESTORE_IN_PROGRESS=1\nRESTORE_DBDIR=%s\nRESTORE_DBOLD=%s\n' "$TT/app/postgres" "$TT/app/postgres.rollback-20261201-010101" >> "$TT/state/state"; echo 14 > "$TT/app/postgres/PG_VERSION"
o=$(run "$ADOPT"); not_started "adopting a half-loaded database"
nodb; eval_past photo; forget; o=$(run "$ADOPT"); not_started "adopting photos without their database"
nodb; eval_past set; forget; o=$(run "$ADOPT"); not_started "adopting with a backup set on hand"
fresh; forget; o=$(run "$UNMOUNTED$ADOPT"); not_started "adopting, disk not mounted"
pg18; forget; sed -i 's/^IMMICH_VERSION=.*/IMMICH_VERSION=release/' "$TT/app/.env"; o=$(FAKE_VERSION='<no value>' run "$ADOPT"); not_started "adopting a Postgres 18 database of unknown version"
FRESH='curl(){ local o=""; while [ $# -gt 0 ]; do [ "$1" = -o ] && { o="$2"; shift; }; shift; done; [ -n "$o" ] && echo x > "$o"; }; immich_install_version(){ echo v3.4.3; }; apply_hwaccel(){ :; }; verify_immich(){ return 1; }; '
fresh; forget; rm -r "$TT/app"; eval_past set; o=$(run "$WIZ$FRESH"'APP_DIR=/nonexistent; setup_wizard; echo rc=$?'); is_started "fresh installation"
fresh; forget; rm -r "$TT/app"; o=$(run "$WIZ$FRESH"'fstab_mount_ancestor(){ echo "$TT/app"; }; APP_DIR=/nonexistent; setup_wizard; echo rc=$?'); not_started "fresh installation below an unmounted mountpoint"

# ---- Migration, including menu item R -----------------------------------------
MIG='boot_mode(){ echo bios; }; firewall_sync_after_compose(){ :; }; '
fresh; o=$(run "$MIG"'migrate_recover'); is_started "migration, healthy database"
nodb; o=$(run "$MIG"'migrate_recover; echo rc=$?'); not_started "migration, missing database"
half; o=$(run "$MIG"'migrate_recover; echo rc=$?'); not_started "migration, unfinished restore"
half; echo PENDING_WORKFLOW=migrate >> "$TT/state/state"; o=$(run "$MIG"'resume_pending; echo rc=$?'); not_started "item R, unfinished restore"
fresh; o=$(run "$MIG$UNMOUNTED"'migrate_recover; echo rc=$?'); not_started "migration, disk not mounted"
nodb; echo MIGRATE_NORESTART=1 >> "$TT/state/state"; cp "$TT/app/docker-compose.yml" "$TT/state/migration-compose.before"; echo 'cid1|immich_postgres|always' > "$TT/state/migration-restart-policies"
o=$(run "$MIG"'migrate_recover; echo rc=$?'); hasnt "migration keeps automatic start off while the database is missing" "docker update" "$(cat "$TT/docker.log")"

nodb; printf '0|\n0|\n' > "$TT/ans"; o=$(run "$MIG$DAEMON"'GPU_TYPE=NVIDIA; GPU_READY=false; install_nvidia_stack(){ systemctl restart docker; }; migrate_recover'); stays_off "migration, GPU driver step, missing database"

# ---- Tailscale-only mode ------------------------------------------------------
TSO='ts_require(){ :; }; TS_HOST=box.ts.net; ssh_origin(){ echo local; }; foreign_firewall(){ :; }; serve_root_target(){ :; }; ufw(){ echo "UFW $*"; }; pkg_installed(){ :; }; sleep(){ :; }
fw_snapshot(){ echo SNAPSHOT; }; write_fw_rollback(){ :; }; arm_deadman(){ :; }; fw_unfinished(){ return 1; }; apply_port_binding(){ :; }; install_ufw_docker(){ :; }; fw_rollback_now(){ echo ROLLBACK; FW_TXN_ACTIVE=false; }; '
nodb; printf '0|\n0|\n' > "$TT/ans"; o=$(run "$TSO"'security_tailscale_only; echo rc=$?'); not_started "tailscale-only, missing database"; hasnt "tailscale-only, missing database: nothing is changed" "SNAPSHOT" "$o"
fresh; printf '0|\n0|\n' > "$TT/ans"; o=$(run "$TSO"'security_tailscale_only'); is_started "tailscale-only, healthy database"
fresh; printf '0|\n0|\n' > "$TT/ans"; o=$(run "$TSO"'install_ufw_docker(){ rm -rf "$TT/app/postgres"; }; security_tailscale_only'); not_started "tailscale-only, database lost while working"; has "tailscale-only, database lost while working: rolled back" "ROLLBACK" "$o"

# ---- The unattended firewall rollback -----------------------------------------
# The generated script edits /etc and /usr/local/bin, so every such path is
# moved into the sandbox before it runs.
rollback() {
    mkdir -p "$TT/snap" "$TT/etc/default" "$TT/ulb" "$TT/bin"; touch "$TT/etc/fstab"
    for f in ufw-installed:no ufw-state:inactive ufw-dir-had:no default-ufw-had:no ufw-docker-had:no serve-added:no; do echo "${f#*:}" > "$TT/snap/${f%%:*}"; done
    { cat "$TT/app/docker-compose.yml"; echo "# before"; } > "$TT/snap/compose.yml"
    for f in ufw apt-get dpkg-query; do printf '#!/bin/sh\nexit 0\n' > "$TT/bin/$f"; done
    printf '#!/bin/sh\necho "$*" >> "%s/logger"\n' "$TT" > "$TT/bin/logger"
    printf '#!/bin/bash\ncase "$*" in *--fstab*) echo "${FAKE_FSTAB:-/}";; *) exec /usr/bin/findmnt "$@";; esac\n' > "$TT/bin/findmnt"
    chmod +x "$TT/bin/"*
    run 'FW_SNAP="$TT/snap"; install(){ return 1; }; write_fw_rollback; cat "$WORK_DIR/izz-firewall-rollback.sh.new" > "$TT/rb.raw"' >/dev/null
    sed -e "s#/etc/#$TT/etc/#g" -e "s#/usr/local/bin#$TT/ulb#g" "$TT/rb.raw" > "$TT/rb.sh"
    if [ ! -s "$TT/rb.sh" ] || grep -E '(^|[^[:alnum:]./_-])/(etc|usr/local)' "$TT/rb.sh"; then bad "sandboxing the rollback script"; return 1; fi
    o=$(cd / && env -i PATH="$TT/bin:$HERE/stubs:/usr/bin:/bin" FAKE_LOG="$FAKE_LOG" FAKE_FSTAB="${1:-/}" timeout 60 bash "$TT/rb.sh" 2>&1; echo rc=$?)
}
rolled_back() { has "$1: firewall is rolled back" "ufw=ok" "$(cat "$TT/snap/rollback-result")"; has "$1: compose file is restored" "# before" "$(cat "$TT/app/docker-compose.yml")"; hasnt "$1: every command exists" "not found" "$o"; hasnt "$1: no unbound variable" "unbound" "$o"; }
fresh; rollback; rolled_back "rollback, healthy"; is_started "rollback, healthy"; has "rollback, healthy: succeeds" "rc=0" "$o"
pg18; rollback; is_started "rollback, Postgres 18"
for k in missing empty; do nodb $k; rollback; rolled_back "rollback, $k database"; not_started "rollback, $k database"
    has "rollback, $k database: result file says so" "start=skipped" "$(cat "$TT/snap/rollback-result")"; has "rollback, $k database: logged" "$TT/app/postgres" "$(cat "$TT/log" "$TT/logger")"; done
fresh; echo RESTORE_IN_PROGRESS=1 >> "$TT/state/state"; rollback; rolled_back "rollback, unfinished restore"; not_started "rollback, unfinished restore"
fresh; rollback "$TT/app/postgres"; rolled_back "rollback, disk not mounted"; not_started "rollback, disk not mounted"

# ---- Dashboard ----------------------------------------------------------------
for k in missing empty; do nodb $k; o=$(run "$dash"); hasnt "dashboard, $k database is not healthy" "$HEALTHY" "$o"; has "dashboard, $k database: what to do" "ĐỪNG tạo tài khoản mới" "$o"; done
fresh; o=$(run "$UNMOUNTED$dash"); hasnt "dashboard, unmounted disk is not healthy" "$HEALTHY" "$o"; has "dashboard, unmounted disk is named" "$TT/app/postgres" "$o"
fresh; sed -i '/^DB_DATA_LOCATION/d' "$TT/app/.env"; o=$(run "$dash"); hasnt "dashboard, unknown database location is not healthy" "$HEALTHY" "$o"
pg18; o=$(run "$dash"); has "dashboard, Postgres 18 database is healthy" "$HEALTHY" "$o"
fresh; rm "$TT/app/.env"; o=$(run 'fstab_mount_ancestor(){ echo "$TT/app"; }; '"$dash"); hasnt "dashboard, installation on a detached disk is not 'not installed'" "Chưa cài Immich" "$o"; has "dashboard, installation on a detached disk" "CHƯA được gắn" "$o"
[ -s "$TT/log" ] && [ "$(grep -c FAIL "$TT/log")" -gt 0 ] && bad "drawing the dashboard fills the log" || ok "drawing the dashboard does not fill the log"
