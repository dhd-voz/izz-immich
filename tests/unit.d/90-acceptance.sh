# shellcheck shell=bash
# Independent acceptance cases for the bugs found in review of v3.4.1.
# They look only at what a user would see or lose: files on disk, the docker
# command log, exit codes, and the healthy headline. Sourced by tests/unit.sh.

echo "== acceptance: review findings"

A_TS=20261201-010101

# A valid backup set exists, so "there never were any photos" cannot apply.
acc_set() {
    local s="$TT/bk/sets/20261130-000000"
    mkdir -p "$s/config"
    printf -- '--\n-- PostgreSQL database cluster dump\n--\n' | gzip > "$s/immich-db.sql.gz"
    cp "$TT/app/.env" "$TT/app/docker-compose.yml" "$s/config/"
    printf 'immich_version=v3.4.3\ndb=ok\nlibrary=ok\nconfig=ok\n' > "$s/manifest"
}
# Minimal cluster identity: the first 8 bytes of global/pg_control.
acc_ident() { mkdir -p "$1/global"; printf '%s' "$2" > "$1/global/pg_control"; }
acc_paths() {
    A_DB="$TT/app/postgres"; A_OLD="$A_DB.rollback-$A_TS"; A_RB="$TT/state/restore-rollback-$A_TS"
}
# Restore cut in the middle, built in production order (marker, then move).
acc_half() {
    fresh; acc_paths; acc_set
    echo OLD > "$A_DB/MARK"; acc_ident "$A_DB" OLDIDENT
    mkdir -p "$A_RB"; cp "$TT/app/.env" "$TT/app/docker-compose.yml" "$A_RB/"
    run "restore_mark '$A_DB' '$A_OLD' '$A_RB'" >/dev/null
    mv "$A_DB" "$A_OLD"
    mkdir "$A_DB"; echo 14 > "$A_DB/PG_VERSION"; echo HALF > "$A_DB/MARK"; acc_ident "$A_DB" HALFIDNT
}
# Disaster recovery (no old database) cut in the middle.
acc_dr() {
    fresh; acc_paths; acc_set
    rm -r "$A_DB"; mkdir -p "$A_RB"; cp "$TT/app/.env" "$TT/app/docker-compose.yml" "$A_RB/"
    run "restore_mark '$A_DB' '' '$A_RB'" >/dev/null
    mkdir "$A_DB"; echo 14 > "$A_DB/PG_VERSION"; echo HALF > "$A_DB/MARK"; acc_ident "$A_DB" HALFIDNT
}
acc_mark() { cat "$1/MARK" 2>/dev/null; }
acc_state() { grep -m1 "^$1=" "$TT/state/state" 2>/dev/null | cut -d= -f2-; }
acc_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$2', got '$3')" "${4:-}"; fi; }
acc_no_up() { hasnt "$1" "up -d" "$(cat "$TT/docker.log")"; }
acc_not_healthy() {   # the dashboard must render AND must not claim all is well
    local d; d=$(run "$dash")
    has "$1: dashboard rendered" "todo:" "$d"; hasnt "$1: not reported healthy" "$HEALTHY" "$d"
}
# Keep Repair away from package installation; answer "yes / first choice".
A_REPAIR='install_docker_ce(){ :; }; sleep(){ :; }; module_repair; echo rc=$?'
acc_yes() { printf '0|1\n0|1\n0|1\n' > "$TT/ans"; }

echo "-- controls: a fix must not break the normal paths"
fresh; acc_yes; o=$(run "$A_REPAIR"); has "healthy install: repair still starts Immich" "up -d" "$(cat "$TT/docker.log")"
fresh; mkdir -p "$TT/app/postgres/18/docker"; mv "$TT/app/postgres/PG_VERSION" "$TT/app/postgres/18/docker/"
o=$(run "$dash"); has "PostgreSQL 18 layout is healthy" "$HEALTHY" "$o"
acc_half; acc_yes; o=$(run "$A_REPAIR")
acc_eq "interrupted restore: repair brings the old database back" OLD "$(acc_mark "$A_DB")" "$o"

echo "-- 1: the printed manual rescue works when followed exactly"
acc_half; acc_yes
o=$(run 'docker(){ [ "$*" = "compose down" ] && return 1; command docker "$@"; }; '"$A_REPAIR")
a_n=0; a_fail=""
while IFS= read -r a_cmd; do
    a_cmd="${a_cmd%"${a_cmd##*[![:space:]]}"}"
    # Only ever execute a plain two-argument mv inside this sandbox (we are root).
    a_re="^mv( -[A-Za-z-]+)*( '?${TT}/[A-Za-z0-9._/-]+'?){2}$"
    if [[ "$a_cmd" =~ $a_re ]] && [[ "$a_cmd" != *"/.."* ]]; then
        a_n=$((a_n+1)); bash -c "$a_cmd" >/dev/null 2>&1 || a_fail="$a_fail [$a_cmd]"
    else a_fail="$a_fail [not runnable as printed: $a_cmd]"; fi
done < <(grep -E '(^|[[:space:]])mv[[:space:]]' <<< "$o" | sed -E 's/^.*(^|[[:space:]])mv[[:space:]]/mv /')
[ "$a_n" -ge 1 ] && ok "manual mv commands are printed" || bad "no manual mv command printed" "$o"
acc_eq "every printed mv runs" "" "$a_fail" "$o"
acc_eq "old database is back in the live folder" OLD "$(acc_mark "$A_DB")" "$o"
a_nested=$(find "$A_DB" -mindepth 1 -maxdepth 1 -name 'postgres*' 2>/dev/null)
acc_eq "nothing is nested inside the live database" "" "$a_nested"
grep -rqx HALF "$TT/app" && ok "unfinished database is kept, not deleted" || bad "unfinished database lost"
o=$(run 'restore_interrupted; echo rc=$?'); has "marker clears once the old database is back" "rc=1" "$o"

echo "-- 1b: Docker stopped and not startable"
acc_half; acc_yes; o=$(FAKE_DOCKER=down run "$A_REPAIR")
acc_eq "old database untouched" OLD "$(acc_mark "$A_OLD")" "$o"
acc_eq "unfinished database untouched" HALF "$(acc_mark "$A_DB")" "$o"
acc_eq "still marked interrupted" 1 "$(acc_state RESTORE_IN_PROGRESS)"
hasnt "stops cleanly, no manual-rescue dump" "sudo mv" "$o"

echo "-- 2: marker does not clear on the wrong database"
for a_k in "no-identity" "other-identity"; do
    acc_half; mv "$A_DB" "$TT/disk.db"; mv "$A_OLD" "$TT/disk.old"       # disk unmounted
    mkdir "$A_DB"; echo 14 > "$A_DB/PG_VERSION"                          # shadow database
    [ "$a_k" = other-identity ] && acc_ident "$A_DB" SHADOWID
    o=$(run 'restore_interrupted; echo rc=$?')
    acc_eq "shadow database ($a_k): marker survives" 1 "$(acc_state RESTORE_IN_PROGRESS)" "$o"
    acc_not_healthy "shadow database ($a_k)"
    rm -r "$A_DB"; mv "$TT/disk.db" "$A_DB"; mv "$TT/disk.old" "$A_OLD"  # disk back
    o=$(run 'restore_interrupted; echo rc=$?'); has "disk back ($a_k): still interrupted" "rc=0" "$o"
    acc_not_healthy "disk back ($a_k)"
done

echo "-- 2b: stale rollback copy while the database disk is not mounted"
fresh; acc_paths; acc_set; mkdir -p "$A_RB"; cp "$TT/app/.env" "$TT/app/docker-compose.yml" "$A_RB/"
echo OLD > "$A_DB/MARK"; mv "$A_DB" "$A_OLD"; mkdir "$A_DB"; acc_yes
o=$(run 'fstab_mount_ancestor(){ printf "%s" "'"$A_DB"'"; }; '"$A_REPAIR")
acc_eq "stale copy is not moved onto the mount point" OLD "$(acc_mark "$A_OLD")" "$o"
acc_eq "mount point stays empty" "" "$(ls -A "$A_DB" 2>/dev/null)" "$o"
acc_no_up "nothing is started"

echo "-- 3: database folder missing or empty, no rollback copy"
for a_k in missing empty; do
    fresh; acc_set; rm -r "$TT/app/postgres"; [ $a_k = empty ] && mkdir "$TT/app/postgres"
    acc_not_healthy "database $a_k"
    acc_yes; o=$(run "$A_REPAIR"); acc_no_up "database $a_k: repair starts nothing"
    [ -z "$(ls -A "$TT/app/postgres" 2>/dev/null)" ] && ok "database $a_k: no new database created" || bad "database $a_k: folder was filled" "$o"
done

echo "-- 4: second disaster-recovery restore that fails too"
acc_dr
a_set="$TT/bk/sets/20261130-000000"
# Answer by content, not by order: pick the set in its menu, say yes elsewhere.
o=$(run 'whiptail(){ printf "%s\n" "$*" >> "$WT_LOG"; case "$*" in *--menu*"'"$a_set"'"*) printf "%s" "'"$a_set"'" >&2 ;; *--menu*) printf 1 >&2 ;; esac; return 0; }
dies_with_ssh(){ return 1; }; ensure_json_parser(){ :; }; disaster_recovery_runtime_ok(){ :; }
database_bound_source(){ realpath -m "'"$A_DB"'"; }; confirm_danger(){ :; }; pull_guarded(){ :; }; sleep(){ :; }
df(){ command /usr/bin/df "$@"; }
docker(){ [ "$*" = "compose create" ] && { echo "docker compose create" >> "$FAKE_LOG"; return 1; }; command docker "$@"; }
restore_run; echo rc=$?')
has "the second restore really ran" "compose create" "$(cat "$TT/docker.log")"
[ "$(acc_mark "$A_DB")" != HALF ] && ok "half-loaded database is not left live" || bad "half-loaded database is live again" "$o"
a_rb=$(grep -lx HALF "$TT"/app/postgres.rollback-*/MARK 2>/dev/null)
acc_eq "half-loaded database is never treated as the old one" "" "$a_rb"
grep -rqx HALF "$TT/app" && ok "half-loaded database is kept for inspection" || bad "half-loaded database was deleted" "$o"
acc_no_up "nothing is started"
hasnt "no claim that the old database is back" "hoạt động như cũ" "$(cat "$TT/wt.log")"
acc_not_healthy "after failed second restore"

echo "-- 5: disaster recovery marker with a database the user loaded by hand"
acc_dr; echo GOOD > "$A_DB/MARK"
: > "$TT/ans"; o=$(run "$A_REPAIR")                       # every question declined
acc_eq "declined: marker stays" 1 "$(acc_state RESTORE_IN_PROGRESS)" "$o"
acc_eq "declined: database untouched" GOOD "$(acc_mark "$A_DB")"
acc_no_up "declined: nothing is started"
a_ui=$(cat "$TT/wt.log")
if grep -qE -- '--(yesno|menu|inputbox|radiolist)' <<< "$a_ui"; then ok "repair offers a way out (keep this database)"
else bad "repair offers no choice: the user is stuck forever" "$a_ui"; fi
d=$(run "$dash")
hasnt "dashboard: not healthy while marked" "$HEALTHY" "$d"
hasnt "dashboard: no old database to go back to" "quay lại database cũ" "$d"

echo "-- 6: failed disaster recovery, then Repair"
fresh; acc_paths; acc_set; echo HALF > "$A_DB/MARK"
mkdir -p "$A_RB"; cp "$TT/app/.env" "$TT/app/docker-compose.yml" "$A_RB/"
o=$(run "restore_mark '$A_DB' '' '$A_RB'; restore_rollback '$A_DB' '' '$A_RB' T 2283")
[ "$(acc_mark "$A_DB")" != HALF ] && ok "failed database is moved aside" || bad "failed database left live" "$o"
: > "$TT/docker.log"; acc_yes; o=$(run "$A_REPAIR"); acc_no_up "repair does not create an empty database"
[ -z "$(ls -A "$A_DB" 2>/dev/null)" ] && ok "database folder not filled" || bad "database folder was filled" "$o"
acc_not_healthy "after failed disaster recovery"

echo "-- 7: other start paths while a restore is interrupted"
acc_half; acc_yes; o=$(run 'boot_mode(){ echo bios; }; sleep(){ :; }; migrate_recover')
acc_no_up "migration recovery starts nothing"
acc_eq "migration recovery leaves the old database alone" OLD "$(acc_mark "$A_OLD")" "$o"
acc_half; sed -i '/^APP_DIR=/d' "$TT/state/state"; printf '0|1\n0|\n0|\n' > "$TT/ans"
o=$(run 'APP_DIR=/nonexist; preflight_setup(){ :; }; install_docker_ce(){ :; }; ss(){ :; }; sleep(){ :; }; DEFAULT_APP_DIR="$TT/app"; setup_wizard; echo rc=$?')
acc_no_up "adopt starts nothing"
acc_eq "adopt leaves the old database alone" OLD "$(acc_mark "$A_OLD")" "$o"
fresh; acc_set; rm -r "$TT/app/postgres"; mkdir "$TT/app/postgres"
for a_kv in PENDING_WORKFLOW=setup "PENDING_APP_DIR=$TT/app" PENDING_PORT=2283 PENDING_MODE=reinstall; do echo "$a_kv" >> "$TT/state/state"; done
o=$(run 'preflight_setup(){ :; }; install_docker_ce(){ :; }; pull_guarded(){ :; }; sleep(){ :; }; setup_wizard resume; echo rc=$?')
acc_no_up "resumed reinstall with an empty database starts nothing"

echo "-- 8: related requirements"
fresh; printf 'IMMICH_VERSION=release\nUPLOAD_LOCATION=%s\n' "$TT/app/library" > "$TT/app/.env"; echo ACCEPTED_TERMS=5 > "$TT/state/state"
printf '0|2\n0|%s\n0|2299\n0|\n0|\n' "$TT/app" > "$TT/ans"
o=$(FAKE_VERSION=v4.0.1 run 'APP_DIR=/nonexist; validate_app_dir(){ VALID_DIR=$1; }; validate_port(){ :; }; preflight_setup(){ :; }; install_docker_ce(){ :; }; pull_guarded(){ echo "pull [IMMICH_VERSION=${IMMICH_VERSION:-}]" >> "$FAKE_LOG"; }; sleep(){ :; }; setup_wizard; echo rc=$?')
hasnt "adopt never downgrades a running v4" "IMMICH_VERSION=v3" "$(grep -E 'pull|up -d' "$TT/docker.log")"
hasnt "adopt never pins v3 over a running v4" "IMMICH_VERSION=v3" "$(cat "$TT/app/.env")"

cp "$(command -v bash)" "$T/tailscaled"
fresh; printf 'source "%s/lib.sh"; dies_with_ssh; echo rc=$?\n' "$T" > "$TT/s.sh"
o=$(setsid -w "$T/tailscaled" -c "bash '$TT/s.sh'; true" 2>&1); has "a Tailscale SSH session is recognised" "rc=0" "$o"

# The generated nightly job must not record "ok" over an interrupted restore.
# install/mv are replaced so nothing is written to /usr/local/bin.
acc_half
o=$(run 'install(){ cp "$3" "$TT/job.sh"; }; mv(){ :; }; write_backup_script "$APP_DIR" u-1')
if [ -s "$TT/job.sh" ]; then
    printf 'time=1\nset=before\nresult=failed\nuuid=u-1\n' > "$TT/bk/.izz-last-status"
    o=$(PATH="$HERE/stubs:$PATH" timeout 60 bash "$TT/job.sh" 2>&1); a_rc=$?
    acc_eq "nightly backup skips with exit 75" 75 "$a_rc" "$o"
    has "nightly backup leaves the last status alone" "set=before" "$(cat "$TT/bk/.izz-last-status")"
else bad "backup job was not generated" "$o"; fi
