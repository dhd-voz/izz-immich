# Task 01: life cycle of the interrupted-restore marker. Sourced by tests/unit.sh.
echo "== restore marker life cycle"
R01=20261201-010101
OLDID='\x11\x22\x33\x44\x55\x66\x77\x01'; HALFID='\xaa\xbb\xcc\xdd\xee\xff\x01\x02'
# r01_pg <dir> <8 bytes> <label>: a directory that looks like a Postgres cluster.
# The first 8 bytes of global/pg_control are its system identifier.
r01_pg() { mkdir -p "$1/global"; echo 14 > "$1/PG_VERSION"; printf "$2rest" > "$1/global/pg_control"; echo "$3" > "$1/MARK"; }
r01_snap() { mkdir -p "$TT/state/restore-rollback-$1"; cp "$TT/app/.env" "$TT/app/docker-compose.yml" "$TT/state/restore-rollback-$1/"; }
# r01_half: marker written, old database moved aside, a half-loaded one in place.
r01_half() {
    fresh; r01_pg "$TT/app/postgres" "$OLDID" OLD; r01_snap $R01
    run 'restore_mark "$TT/app/postgres" "$TT/app/postgres.rollback-'$R01'" "$STATE_DIR/restore-rollback-'$R01'"' > /dev/null
    mv "$TT/app/postgres" "$TT/app/postgres.rollback-$R01"; r01_pg "$TT/app/postgres" "$HALFID" HALF
}
# r01_dr: same, but the restore went onto a new disk, so there is no old database.
r01_dr() { fresh; r01_snap $R01; r01_pg "$TT/app/postgres" "$HALFID" HALF
    run 'restore_mark "$TT/app/postgres" "" "$STATE_DIR/restore-rollback-'$R01'"' > /dev/null; }
r01_live() { cat "$TT/app/postgres/MARK" 2>/dev/null || echo none; }
r01_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$2', got '$3')" "${4:-}"; fi; }
r01_marked() { grep -qx 'RESTORE_IN_PROGRESS=1' "$TT/state/state"; }
r01_keeps() { if r01_marked; then ok "$1"; else bad "$1 (marker is gone)" "${2:-}"; fi; }
r01_clears() { if r01_marked; then bad "$1 (marker still set)" "${2:-}"; else ok "$1"; fi; }
r01_nostart() { hasnt "$1" "up -d" "$(cat "$TT/docker.log")"; }
r01_cmds() { sed -nE 's/^ +[0-9]+\) //p' <<< "$1"; }
UNMOUNTED='fstab_mount_ancestor(){ echo "$TT/app"; }; '

# -- 1. The printed manual commands must really bring the old database back.
r01_half; o=$(run 'restore_fatal "$TT/app/postgres" "$TT/app/postgres.rollback-'$R01'" "$STATE_DIR/restore-rollback-'$R01'" test')
c=$(r01_cmds "$o"); [ "$(wc -l <<< "$c")" -ge 5 ] && ok "manual commands are numbered, one per line" || bad "manual commands are numbered" "$o"
hasnt "manual commands are not chained" "&&" "$c"
if grep -E '(^| )mv ' <<< "$c" | grep -qv -- ' mv -T '; then bad "every mv uses -T" "$c"; else ok "every mv uses -T"; fi
( cd "$TT"; PATH="$HERE/stubs:$PATH"; while IFS= read -r l; do eval "${l#sudo }" || exit 1; done <<< "$c" ) > "$TT/man.log" 2>&1 \
    && ok "manual commands all succeed" || bad "manual commands all succeed" "$(cat "$TT/man.log")"
r01_eq "manual commands put the old database back" OLD "$(r01_live)" "$c"
r01_eq "the half-loaded database is kept beside it" HALF "$(cat "$TT"/app/postgres.failed-*/MARK 2>/dev/null)"
o=$(run "$dash"); has "the dashboard is good only after that" "$HEALTHY" "$o"; r01_clears "the marker clears itself: identity matches"
r01_half; rm -rf "$TT/app/postgres"; o=$(run 'restore_fatal "$TT/app/postgres" "$TT/app/postgres.rollback-'$R01'" "$STATE_DIR/restore-rollback-'$R01'" test')
hasnt "nothing to set aside: no such command" ".failed-" "$(r01_cmds "$o")"
r01_half; rm -rf "$TT/app/postgres.rollback-$R01"; o=$(run 'restore_fatal "$TT/app/postgres" "$TT/app/postgres.rollback-'$R01'" "$STATE_DIR/restore-rollback-'$R01'" test')
r01_eq "old database not found: no commands are printed" "" "$(r01_cmds "$o")" "$o"; has "old database not found: says to check the disk" "gắn" "$o"
r01_dr; o=$(run 'restore_fatal "$TT/app/postgres" "" "$STATE_DIR/restore-rollback-'$R01'" test')
r01_eq "no old database: no start command is printed" "" "$(r01_cmds "$o")" "$o"
# Following the old one-line advice (plain mv) nests the databases: must not look fine.
r01_half; mv "$TT/app/postgres.rollback-$R01" "$TT/app/postgres"; o=$(run "$dash")
hasnt "old database nested inside the half-loaded one is not healthy" "$HEALTHY" "$o"; r01_keeps "nested: the marker stays"

# -- 2. The marker clears itself only for the very same database on its disk.
fresh; r01_pg "$TT/app/postgres" "$OLDID" OLD
o=$(run 'restore_mark "$TT/app/postgres" "$TT/app/postgres.rollback-Y" x; state_get RESTORE_DBID; restore_interrupted; echo rc=$?')
has "the identity of the old database is saved as hex" "1122334455667701" "$o"; has "never moved: clears itself" "rc=1" "$o"; r01_clears "never moved: marker is gone" "$o"
grep -q '^RESTORE_DBID=.' "$TT/state/state" && bad "identity is cleared with the marker" || ok "identity is cleared with the marker"
fresh; r01_pg "$TT/app/postgres" "$OLDID" OLD; o=$(run "$UNMOUNTED"'restore_mark "$TT/app/postgres" "$TT/app/postgres.rollback-Y" x; restore_interrupted; echo rc=$?')
has "disk not mounted: does not clear itself" "rc=0" "$o"; r01_keeps "disk not mounted: marker stays"
fresh; r01_pg "$TT/app/postgres" "$OLDID" OLD; rm "$TT/app/postgres/global/pg_control"
o=$(run 'restore_mark "$TT/app/postgres" "$TT/app/postgres.rollback-Y" x; restore_interrupted; echo rc=$?'); has "identity unreadable: does not clear itself" "rc=0" "$o"
r01_half; o=$(run 'restore_interrupted; echo rc=$?; echo "$RI_DBDIR|$RI_DBOLD|$RI_RBDIR"'); has "half-loaded: still interrupted" "rc=0" "$o"
has "half-loaded: paths are reported" "$TT/app/postgres|$TT/app/postgres.rollback-$R01|$TT/state/restore-rollback-$R01" "$o"
# A shadow database created while the disk was away, then the disk comes back.
r01_half; mkdir "$TT/disk"; mv "$TT"/app/postgres* "$TT/disk/"; r01_pg "$TT/app/postgres" '\x01\x02\x03\x04\x05\x06\x07\x08' SHADOW
o=$(run 'restore_interrupted; echo rc=$?'); has "shadow database: still interrupted" "rc=0" "$o"
rm -r "$TT/app/postgres"; mv "$TT"/disk/postgres* "$TT/app/"; o=$(run "$dash"); hasnt "disk is back, half-loaded database is not healthy" "$HEALTHY" "$o"
r01_half; rm -r "$TT/app/postgres"; cp -a "$TT/app/postgres.rollback-$R01" "$TT/app/postgres"; o=$(run 'restore_interrupted; echo rc=$?'); has "old copy still there too: not decided silently" "rc=0" "$o"
# While another process holds the operation lock it may be that very restore.
fresh; r01_pg "$TT/app/postgres" "$OLDID" OLD; o=$(run 'restore_mark "$TT/app/postgres" "$TT/app/postgres.rollback-Y" x; exec 5>"$OP_LOCK"; flock -n 5; restore_interrupted; echo rc=$?')
has "a dashboard never clears the marker of a running restore" "rc=0" "$o"; r01_keeps "running restore: marker stays"

# -- 3. Restore onto a new disk: there is no old database.
r01_dr; o=$(run "$dash"); hasnt "new disk: dashboard does not promise an old database" "quay lại database cũ" "$o"; has "new disk: dashboard says run Restore again" "chạy lại Khôi phục" "$o"; has "new disk: do not create an account" "ĐỪNG tạo tài khoản mới" "$o"
r01_dr; rm -r "$TT/app/postgres"; mkdir "$TT/app/postgres"; o=$(run 'module_repair; echo rc=$?'); has "new disk, empty: Repair stops" "rc=1" "$o"; has "new disk, empty: says there is no old database" "Không có database cũ" "$(cat "$TT/wt.log")"; r01_nostart "new disk, empty: nothing is started"
r01_dr; o=$(run 'restore_rollback "$TT/app/postgres" "" "$STATE_DIR/restore-rollback-'$R01'" T 2283; echo rc=$?'); has "new disk, load failed: reported as failure" "rc=1" "$o"
r01_keeps "new disk, load failed: marker stays" "$o"; hasnt "new disk, load failed: does not say it works" "hoạt động như cũ" "$(cat "$TT/wt.log")"
: > "$TT/docker.log"; echo '0|' > "$TT/ans"; o=$(run 'install_docker_ce(){ :; }; module_repair; echo rc=$?'); r01_nostart "new disk, load failed: Repair creates no empty database"; o=$(run "$dash"); hasnt "new disk, load failed: not healthy" "$HEALTHY" "$o"

# r01_restore <overrides>: the whole restore_run with a fake Docker and a real dump.
r01_set() { local s="$TT/bk/sets/20261130-031700"; mkdir -p "$s/config" "$TT/bk/library/upload"; cp "$TT/app/.env" "$TT/app/docker-compose.yml" "$s/config/"
    printf -- '-- PostgreSQL database cluster dump\nCOPY public.asset (id) FROM stdin;\na\nb\n\\.\n' | gzip > "$s/immich-db.sql.gz"
    printf 'immich_version=v3.4.3\ndb=ok\nlibrary=ok\nconfig=ok\n' > "$s/manifest"; printf '0|%s\n' "$s" > "$TT/ans"; }
r01_restore() { run 'OP_LOCK_HELD=true; dies_with_ssh(){ return 1; }; confirm_danger(){ printf "%s\n" "$1" > "$TT/danger"; }; database_bound_source(){ echo "$TT/app/postgres"; }
disaster_recovery_runtime_ok(){ :; }; svc_cid_all(){ echo pg1; }; pull_guarded(){ :; }; firewall_sync_after_compose(){ :; }; df(){ printf "Avail\n99999999999999\n"; }; sleep(){ :; }
rsync(){ :; }; asset_count(){ echo "${GOT:-2}"; }; verify_immich(){ return 0; }
'"$1"' restore_run; echo rc=$?'; }
LOADS='docker(){ case "$*" in "exec -i"*) cat >/dev/null; mkdir -p "$TT/app/postgres/global"; echo 14 > "$TT/app/postgres/PG_VERSION"; printf "NEWIDNEWrest" > "$TT/app/postgres/global/pg_control"; echo NEW > "$TT/app/postgres/MARK";; *) command docker "$@";; esac; }; '
r01_dr; r01_set; echo '0|' >> "$TT/ans"; o=$(r01_restore "$LOADS"); r01_eq "new disk, Restore again: the new database is live" NEW "$(r01_live)" "$o"; r01_clears "new disk, Restore again: verified, marker cleared" "$o"
r01_eq "new disk, Restore again: the unfinished one is kept as failed" HALF "$(cat "$TT"/app/postgres.failed-*/MARK 2>/dev/null)" "$o"
[ -z "$(ls -d "$TT"/app/postgres.rollback-* 2>/dev/null)" ] && ok "new disk, Restore again: no fake 'old database'" || bad "a half-loaded database was kept as the old one" "$o"
r01_dr; r01_set; echo '0|' >> "$TT/ans"; o=$(GOT=1 r01_restore "$LOADS"); r01_keeps "new disk, Restore fails again: marker stays" "$o"; r01_eq "new disk, Restore fails again: no database in place" none "$(r01_live)" "$o"
r01_eq "new disk, Restore fails again: both unfinished ones are kept" "HALF NEW" "$(cat "$TT"/app/postgres.failed-*/MARK 2>/dev/null | sort | paste -sd' ')" "$o"
hasnt "new disk, Restore fails again: does not say it works" "hoạt động như cũ" "$(cat "$TT/wt.log")"; r01_nostart "new disk, Restore fails again: nothing is started"
r01_dr; r01_set; echo '0|' >> "$TT/ans"; o=$(r01_restore 'state_write_pairs(){ return 1; };'); r01_nostart "new disk, marker cannot be written: nothing is started"; r01_eq "new disk, marker cannot be written: nothing moved" HALF "$(r01_live)" "$o"

# -- An ordinary restore, every way out.
r01_ord() { fresh; mkdir "$TT/app/library/upload"; r01_pg "$TT/app/postgres" "$OLDID" OLD; r01_set; }
r01_ord; printf '0|\n1|\n' >> "$TT/ans"; o=$(r01_restore "$LOADS"); r01_eq "restore works: the new database is live" NEW "$(r01_live)" "$o"; r01_clears "restore works: marker cleared" "$o"; r01_eq "restore works: the old database is kept" OLD "$(cat "$TT"/app/postgres.rollback-*/MARK 2>/dev/null)"
r01_ord; o=$(GOT=1 r01_restore "$LOADS"); r01_eq "count mismatch: the old database is back" OLD "$(r01_live)" "$o"; r01_clears "count mismatch: marker cleared" "$o"; r01_eq "count mismatch: the failed one is kept" NEW "$(cat "$TT"/app/postgres.failed-*/MARK 2>/dev/null)"
r01_ord; o=$(r01_restore 'chown(){ return 1; };'); r01_eq "cannot prepare the new folder: old database back" OLD "$(r01_live)" "$o"; r01_clears "cannot prepare the new folder: marker cleared" "$o"
r01_ord; o=$(r01_restore 'mv(){ [ "$1" = -T ] && return 1; command mv "$@"; };'); has "cannot move the database: says so" "Không chuyển được database cũ" "$o"; r01_eq "cannot move the database: untouched" OLD "$(r01_live)" "$o"; r01_clears "cannot move the database: marker cleared" "$o"
r01_ord; o=$(r01_restore "$LOADS"'verify_immich(){ kill -9 $BASHPID; };'); r01_keeps "killed before verification: marker stays"; o=$(run "$dash"); hasnt "killed before verification: not healthy" "$HEALTHY" "$o"
r01_half; r01_set; o=$(r01_restore ''); has "ordinary interrupted restore: a new Restore is refused" "rc=1" "$o"; r01_eq "refused: nothing moved" HALF "$(r01_live)"
r01_ord; o=$(r01_restore 'docker(){ case "$*" in "compose create") touch "$TT/broken"; return 1;; "compose down") [ ! -e "$TT/broken" ] || cmp -s "$TT/app/docker-compose.yml" "$TT/orig.yml" || return 1; command docker "$@";; *) command docker "$@";; esac; }; cp "$TT/app/docker-compose.yml" "$TT/orig.yml"; echo "# set" >> "$TT/bk/sets/20261130-031700/config/docker-compose.yml"; ')
r01_eq "the set's Compose file is broken: old database still comes back" OLD "$(r01_live)" "$o"

# -- 4. No marker: a leftover copy is not proof of an interrupted restore.
r01_left() { fresh; r01_pg "$TT/app/postgres" "$OLDID" OLD; mv "$TT/app/postgres" "$TT/app/postgres.rollback-20250131-040500"; mkdir "$TT/app/postgres"; r01_snap 20250131-040500; }
r01_left; o=$(run 'fstab_mount_ancestor(){ echo "$TT/app/postgres"; }; restore_interrupted; echo rc=$?'); has "disk not mounted: an old copy is not mistaken for the database" "rc=1" "$o"
r01_left; o=$(run "$dash"); has "leftover copy: dashboard shows its date" "31/01/2025 04:05" "$o"; hasnt "leftover copy: not healthy" "$HEALTHY" "$o"
r01_left; echo '1|' > "$TT/ans"; o=$(run 'module_repair; echo rc=$?'); w=$(cat "$TT/wt.log"); has "leftover copy: Repair shows its date" "31/01/2025 04:05" "$w"; hasnt "leftover copy: not claimed to be the database before the restore" "Database trước khi khôi phục" "$w"; r01_nostart "leftover copy: declined, nothing is started"
r01_left; echo '0|' > "$TT/ans"; echo 'EDITED=1' >> "$TT/app/.env"; o=$(run 'verify_immich(){ return 0; }; module_repair; echo rc=$?'); r01_eq "leftover copy: used after a yes" OLD "$(r01_live)" "$o"; hasnt "leftover copy: does not claim the state before the restore" "hoạt động như cũ" "$(cat "$TT/wt.log")"
grep -rq 'EDITED=1' "$TT/state/" && ok "the replaced configuration is kept" || bad "the replaced configuration was lost" "$o"
fresh; r01_pg "$TT/app/postgres" "$OLDID" OLD; mv "$TT/app/postgres" "$TT/app/postgres.rollback-mine"; o=$(run "$dash"); has "a copy without a date says so" "không rõ ngày" "$o"

# -- 5. Keep the current database.
KEEPSQL='docker(){ case "$*" in *"compose ps -q database"*) echo pg1;; *pg_control_system*) echo "${SQLID:-144678064441047978}";; *"count(*) FROM asset"*) echo 1234;; *) command docker "$@";; esac; }; '
r01_half; printf '0|2\n0|giu\n' > "$TT/ans"; o=$(run "$KEEPSQL"'module_repair; echo rc=$?'); has "keep: shows the measured count" "1234" "$(cat "$TT/wt.log")"; r01_clears "keep: marker cleared after typing" "$o"
r01_eq "keep: current database untouched" HALF "$(r01_live)"; r01_eq "keep: the old database stays" OLD "$(cat "$TT/app/postgres.rollback-$R01/MARK" 2>/dev/null)"
r01_half; printf '0|2\n0|yes\n' > "$TT/ans"; o=$(run "$KEEPSQL"'module_repair; echo rc=$?'); r01_keeps "keep: a wrong word changes nothing" "$o"
r01_half; printf '0|2\n1|\n' > "$TT/ans"; o=$(run "$KEEPSQL"'module_repair; echo rc=$?'); r01_keeps "keep: cancelling changes nothing" "$o"
r01_half; printf '0|2\n1|\n' > "$TT/ans"; o=$(run 'module_repair; echo rc=$?'); has "keep: database not running, says it could not measure" "Không đo được" "$(cat "$TT/wt.log")"
r01_half; printf '0|2\n1|\n' > "$TT/ans"; o=$(SQLID=5 run "$KEEPSQL"'module_repair; echo rc=$?'); w=$(cat "$TT/wt.log"); has "keep: another database is running, count not used" "Không đo được" "$w"; hasnt "keep: wrong count is not shown" "1234" "$w"
r01_dr; printf '0|2\n0|giu\n' > "$TT/ans"; o=$(run "$KEEPSQL"'state_write_pairs UPDATE_IN_PROGRESS 1 UPDATE_TARGET_VERSION v3.9.9; module_repair; echo rc=$?'); r01_clears "new disk, loaded by hand: can be kept" "$o"; hasnt "new disk: does not offer an old database" "Quay lại database" "$(cat "$TT/wt.log")"
o=$(run "$dash"); has "new disk, kept: dashboard is good again" "$HEALTHY" "$o"; grep -q '^UPDATE_IN_PROGRESS=1' "$TT/state/state" && bad "keep: an old Update marker would upgrade it" || ok "keep: the old Update marker is dropped"
r01_half; printf '0|1\n' > "$TT/ans"; o=$(run 'verify_immich(){ return 0; }; module_repair; echo rc=$?'); r01_eq "return: the old database is back" OLD "$(r01_live)" "$o"; r01_clears "return: marker cleared" "$o"; r01_eq "return: the half-loaded one is kept" HALF "$(cat "$TT"/app/postgres.failed-*/MARK 2>/dev/null)"
r01_half; printf '0|1\n' > "$TT/ans"; o=$(run "$UNMOUNTED"'module_repair; echo rc=$?'); r01_eq "disk not mounted: Repair moves nothing" HALF "$(r01_live)" "$o"; r01_keeps "disk not mounted: Repair keeps the marker"; r01_nostart "disk not mounted: Repair starts nothing"

# -- 6. Docker stopped.
r01_half; printf '0|1\n' > "$TT/ans"; o=$(FAKE_DOCKER=down run 'sleep(){ :; }; module_repair; echo rc=$?'); has "Docker down: Repair fails" "rc=1" "$o"; hasnt "Docker down: no manual commands" "mv " "$o"; has "Docker down: says why" "Docker" "$(cat "$TT/wt.log")"
r01_eq "Docker down: nothing moved" HALF "$(r01_live)"; r01_keeps "Docker down: marker stays"
r01_half; o=$(run 'sleep(){ :; }; docker(){ [ -e "$TT/up" ] || return 1; command docker "$@"; }; systemctl(){ touch "$TT/up"; }; verify_immich(){ return 0; }; restore_rollback "$TT/app/postgres" "$TT/app/postgres.rollback-'$R01'" "$STATE_DIR/restore-rollback-'$R01'" T 2283'); r01_eq "Docker stopped but startable: started, then rolled back" OLD "$(r01_live)" "$o"
r01_half; o=$(FAKE_DOCKER=down run 'sleep(){ :; }; restore_rollback "$TT/app/postgres" "$TT/app/postgres.rollback-'$R01'" "$STATE_DIR/restore-rollback-'$R01'" T 2283; echo rc=$?'); has "Docker down: rollback stops" "rc=1" "$o"; hasnt "Docker down: rollback prints no manual commands" "mv " "$o"; r01_eq "Docker down: rollback moves nothing" HALF "$(r01_live)"

# -- 7. /tmp/review/r1.sh case 4 on the REAL path: new disk, cut off, Repair, then
# two failing restores and Repair again. The half-loaded database never goes live.
r01_dr; printf '0|\n' > "$TT/ans"; o=$(run 'module_repair'); r01_keeps "new disk, whole story: Repair keeps the marker" "$o"
for n in 1 2; do r01_set; printf '0|\n' >> "$TT/ans"; o=$(GOT=1 r01_restore "$LOADS"); r01_eq "new disk, whole story: nothing goes live after failure $n" none "$(r01_live)" "$o"; grep -qx 'RESTORE_DBOLD=' "$TT/state/state" && ok "new disk, whole story: no old database is recorded ($n)" || bad "a half-loaded database was recorded as old" "$o"; done
printf '0|1\n' > "$TT/ans"; o=$(run 'install_docker_ce(){ :; }; module_repair; echo rc=$?'); r01_eq "new disk, whole story: Repair brings nothing half-loaded back" none "$(r01_live)" "$o"; r01_nostart "new disk, whole story: Immich is never started"
o=$(run "$dash"); hasnt "new disk, whole story: not healthy" "$HEALTHY" "$o"

# -- 8. Starting Docker also starts containers by restart policy: on an empty
# folder PostgreSQL would then create a new, empty database.
AUTOPG='sleep(){ :; }; verify_immich(){ return 0; }; docker(){ [ -e "$TT/up" ] || return 1; command docker "$@"; }; systemctl(){ case "$*" in "start docker") touch "$TT/up"; echo START >> "$TT/docker.log"; if [ -z "$(ls -A "$TT/app/postgres" 2>/dev/null)" ]; then mkdir -p "$TT/app/postgres"; echo 14 > "$TT/app/postgres/PG_VERSION"; touch "$TT/INITDB"; fi;; esac; }; '
r01_noinit() { if [ -e "$TT/INITDB" ]; then bad "$1" "${2:-}"; else ok "$1"; fi; }
r01_half; rm -r "$TT/app/postgres"; mkdir "$TT/app/postgres"; echo '0|' > "$TT/ans"; o=$(run "$AUTOPG"'module_repair'); r01_noinit "Docker off, empty folder: no database is created" "$o"; r01_eq "Docker off, empty folder: old database back" OLD "$(r01_live)" "$o"; r01_clears "Docker off, empty folder: marker cleared" "$o"; has "Docker off, empty folder: Immich started afterwards" "up -d" "$(cat "$TT/docker.log")"
r01_half; rm -r "$TT/app/postgres"; echo '0|' > "$TT/ans"; o=$(run "$AUTOPG"'module_repair'); r01_noinit "Docker off, folder missing: no database is created" "$o"; r01_eq "Docker off, folder missing: old database back" OLD "$(r01_live)" "$o"
r01_left; echo '0|' > "$TT/ans"; o=$(run "$AUTOPG"'module_repair'); r01_noinit "Docker off, leftover copy: no database is created" "$o"; r01_eq "Docker off, leftover copy: used" OLD "$(r01_live)" "$o"
r01_left; echo '1|' > "$TT/ans"; o=$(run "$AUTOPG"'module_repair'); hasnt "leftover copy declined: Docker is not started" "START" "$(cat "$TT/docker.log")"
r01_dr; rm -r "$TT/app/postgres"; o=$(run "$AUTOPG"'module_repair'); hasnt "new disk, empty: Docker is not started" "START" "$(cat "$TT/docker.log")"
r01_half; rm -r "$TT/app/postgres"; echo '0|' > "$TT/ans"; o=$(FAKE_DOCKER=down run 'sleep(){ :; }; module_repair; echo rc=$?'); r01_eq "Docker cannot start, empty folder: old database is back" OLD "$(r01_live)" "$o"; has "Docker cannot start: still a failure" "rc=1" "$o"; has "Docker cannot start: says the database is back" "đã về đúng chỗ" "$(cat "$TT/wt.log")"; r01_nostart "Docker cannot start: Immich not started"
# The daemon is down but a PostgreSQL process still works in that directory.
r01_half; rm -r "$TT/app/postgres"; echo '0|' > "$TT/ans"; ( cd "$TT/app/postgres.rollback-$R01" && exec sleep 120 ) & r01_p=$!; sleep 0.3
o=$(FAKE_DOCKER=down run 'sleep(){ :; }; module_repair; echo rc=$?'); kill "$r01_p"; wait "$r01_p" 2>/dev/null; r01_eq "old database still in use: not moved" OLD "$(cat "$TT/app/postgres.rollback-$R01/MARK" 2>/dev/null)" "$o"; r01_keeps "old database still in use: marker stays"
r01_half; rm -r "$TT/app/postgres"; echo '0|' > "$TT/ans"; o=$(run "$AUTOPG"'docker(){ [ -e "$TT/up" ] || return 1; [ "$*" != "compose down" ] || return 1; command docker "$@"; }; module_repair; echo rc=$?'); has "database back but Immich will not stop: failure" "rc=1" "$o"; has "database back but Immich will not stop: says where it is" "Database cũ đã về đúng chỗ" "$o"; r01_nostart "database back but Immich will not stop: not started"
