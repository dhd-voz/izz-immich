# shellcheck shell=bash
echo "== Immich v4 and PostgreSQL 19"
# The real docker CLI resolves Compose files without a daemon; the fake cannot.
V4_REAL=$(PATH="${PATH//$HERE\/stubs:/}" type -P docker || true)
if [ -z "$V4_REAL" ] || ! "$V4_REAL" compose version >/dev/null 2>&1; then echo "  skip (needs the docker compose CLI)"; V4_REAL=""; fi

v4_yaml() { cat <<'Y'
name: immich

services:
  immich-server:
    container_name: immich_server
    image: ghcr.io/immich-app/immich-server:${IMMICH_VERSION:-release}
    # extends:
    #   file: hwaccel.transcoding.yml
    volumes:
      # Do not edit the next line
      - ${UPLOAD_LOCATION}:/data
      - /etc/localtime:/etc/localtime:ro
    env_file:
      - .env
    ports:
      - '127.0.0.1:2283:2283'
    restart: always

  immich-machine-learning:
    image: ghcr.io/immich-app/immich-machine-learning:${IMMICH_VERSION:-release}
    volumes:
      - model-cache:/cache
    environment:
      MACHINE_LEARNING_MODEL_REVISION: v2
    restart: always

  redis:
    image: docker.io/valkey/valkey:9

  database:
    container_name: immich_postgres
    image: ghcr.io/immich-app/postgres:14-vectorchord0.4.3-pgvectors0.2.0@sha256:bcf63357191b76a916ae5eb93464d65c07511da41e3bf7a8416db519b40b1c23
    environment:
      POSTGRES_PASSWORD: ${DB_PASSWORD}
    volumes:
      - ${DB_DATA_LOCATION}:/var/lib/postgresql/data
    shm_size: 128mb
    restart: always

volumes:
  model-cache:
Y
}
# Fake docker with a memory: running version, database major, row counts.
v4_pre() { cat <<X
source "$HERE/../lib/00-api.sh"; source "$HERE/../lib/35-immich-v4.sh"
X
cat <<'X'
V4_POLL=0; V4_STALL_SEC=1; API_RESULT_SENT=false; pg19_free_bytes(){ echo 99999999999; }; IZZ_ENABLE_V4=1; OP_LOCK_HELD=true
pull_guarded(){ echo "pull $* [${IMMICH_VERSION:-}]" >> "$TT/docker.log"; [ ! -e "$TT/pullfail" ]; }
firewall_sync_after_compose(){ :; }
immich_http_ok(){ [ ! -e "$TT/noanswer" ] && [ ! -e "$TT/stopped" ]; }
immich_service_state(){ [ ! -e "$TT/unhealthy" ]; }
update_backup_set_valid(){ [ ! -e "$TT/badset" ]; }
BACKUP_MOUNT="$TT/bk"; flow_args_only(){ :; }; flow_update_check(){ [ ! -e "$TT/flowbad" ] || { flow_err BACKUP_DISK_OFFLINE "chưa gắn" "not mounted"; return 1; }; }
flow_err(){ FLOW_CODE="$1"; FLOW_VI="$2"; FLOW_EN="$3"; return 1; }
image(){ awk '/^  database:/{f=1} f&&/image:/{print $2; exit}' "$TT/app/docker-compose.yml"; }
docker(){
  echo "docker $* [${IMMICH_VERSION:-}]" >> "$TT/docker.log"
  case "$*" in
    "compose config --format json") command "$V4_REAL" compose config --format json ;;
    "compose config"*) return 0 ;;
    "compose ps"*"q database") echo pg1 ;;
    "compose ps"*"q immich-server") echo srv1 ;;
    "compose stop"*)
        case "$*" in *immich-server*) touch "$TT/stopped" ;; esac
        case "$*" in *database*) touch "$TT/dbstopped" ;; esac ;;
    "compose start immich-server"*) rm -f "$TT/stopped" ;;
    "compose up -d"*)
        grep -q '^UPDATE_IN_PROGRESS=1' "$TT/state/state" && echo "marker before up" >> "$TT/docker.log"
        rm -f "$TT/dbstopped"
        case "$(image)" in
          *:19-*-upgrade*) if [ -e "$TT/pgfail" ]; then mkdir -p "$TT/app/postgres/14.bak" "$TT/app/postgres/19.tmp"; echo 140019 > "$TT/pg"; touch "$TT/pgdead"
              elif [ ! -e "$TT/app/postgres/19/PG_VERSION" ]; then
                mkdir -p "$TT/app/postgres/14.bak" "$TT/app/postgres/19"; mv "$TT/app/postgres/base" "$TT/app/postgres/PG_VERSION" "$TT/app/postgres/14.bak/"
                echo 19 > "$TT/app/postgres/19/PG_VERSION"; echo 190001 > "$TT/pg"; fi ;;
          *:19-*) echo 190001 > "$TT/pg" ;;
          *) rm -f "$TT/pgdead"; echo 140019 > "$TT/pg" ;;
        esac
        case "$*" in *"--no-deps database") ;; *) rm -f "$TT/stopped"
          grep -m1 ^IMMICH_VERSION= "$TT/app/.env" | cut -d= -f2 > "$TT/running"
          [ -e "$TT/after" ] && cp "$TT/after" "$TT/counts" ;; esac
        [ -e "$TT/dies" ] && touch "$TT/noanswer"; return 0 ;;
    inspect*Labels*) cat "$TT/running" ;;
    inspect*Running*) [ -e "$TT/dbstopped" ] && echo false || echo true ;;
    inspect*RestartCount*) if [ -e "$TT/pgdead" ] || [ -e "$TT/noanswer" ]; then echo "restarting 9"; else echo "running 0"; fi ;;
    "info -f"*) echo "$TT" ;;
    "exec pg1 pg_isready"*) [ ! -e "$TT/pgdead" ] ;;
    "exec pg1 psql"*)
        case "$*" in
          *vchord*) cat "$TT/facts" ;;
          *server_version_num*) cat "$TT/pg" ;;
          *appVersion*) cat "$TT/phones" ;;
          *"FROM album"*) [ ! -e "$TT/nocount" ] && cat "$TT/counts" ;;
        esac ;;
  esac
}
X
}
v4case() { fresh; v4_yaml > "$TT/app/docker-compose.yml"; cp "$TT/app/docker-compose.yml" "$TT/orig.yml"; mkdir "$TT/app/postgres/base"
    echo v3.4.3 > "$TT/running"; echo "12 2 1" > "$TT/counts"; echo 0 > "$TT/phones"; echo 140019 > "$TT/pg"
    echo "140019 0.4.3 0.4.3 0.8.1 0.8.1" > "$TT/facts"; export V4_REAL
    mkdir -p "$TT/bk"; printf 'time=1\nset=x\nresult=ok\n' > "$TT/bk/.izz-restoretest"; }
v4run() { run "$(v4_pre)"$'\n'"$1"; }
same_compose() { cmp -s "$TT/orig.yml" "$TT/app/docker-compose.yml" && ok "$1" || bad "$1" "$(diff "$TT/orig.yml" "$TT/app/docker-compose.yml")"; }
v4_js='import json,sys
for l in sys.stdin: json.loads(l)
print("json ok")'

# ---- where the live cluster is ------------------------------------------------
cl() { rm -rf "$TT/d"; mkdir "$TT/d"; for x in "$@"; do mkdir -p "$TT/d/$(dirname "$x")"; echo "${x%%/*}" > "$TT/d/$x"; done; run "source '$HERE/../lib/35-immich-v4.sh'; pg_has_cluster '$TT/d' && echo \"at=\$(pg_cluster_dir '$TT/d')\" || echo none"; }
fresh
has "cluster: PostgreSQL 14 layout" "at=$TT/d" "$(cl PG_VERSION)"
has "cluster: PostgreSQL 19 on the old mount path" "at=$TT/d/19" "$(cl 19/PG_VERSION 14.bak/PG_VERSION)"
has "cluster: PostgreSQL 19 on the new mount path" "at=$TT/d/19/docker" "$(cl 19/docker/PG_VERSION)"
has "cluster: cut off while the old one was set aside" "at=$TT/d/19" "$(cl 19/PG_VERSION PG_VERSION)"
has "cluster: an unfinished copy is not a cluster" "none" "$(cl 19.tmp/PG_VERSION)"
has "cluster: only the old copy is not a cluster" "none" "$(cl 14.bak/PG_VERSION)"
has "cluster: empty folder" "none" "$(cl)"

if [ -n "$V4_REAL" ]; then
# ---- Compose edits ------------------------------------------------------------
v4case; o=$(v4run 'v4_compose_change cache; echo rc=$?'); has "cache is added" "rc=0" "$o"
has "cache: one line, nothing else" "1 added, 0 removed" "$(diff "$TT/orig.yml" "$TT/app/docker-compose.yml" | awk '/^>/{a++} /^</{r++} END{print a+0" added, "r+0" removed"}')"
v4case; o=$(v4run "v4_compose_change db-image ghcr.io/immich-app/postgres:19-x; echo rc=\$?"); has "database image is changed" "rc=0" "$o"
has "only the database image changed" "image: ghcr.io/immich-app/postgres:19-x" "$(diff "$TT/orig.yml" "$TT/app/docker-compose.yml" | grep '^>')"
v4case; printf "services:\n  database:\n    image: mine:1\n" > "$TT/app/mine.yml"; echo "COMPOSE_FILE=docker-compose.yml:mine.yml" >> "$TT/app/.env"
o=$(v4run 'v4_compose_change db-image other:2; echo rc=$?'); has "an override of the user wins: refused" "rc=1" "$o"; same_compose "refused edit leaves the file as it was"
v4case; python3 - "$TT/app/docker-compose.yml" <<'P'
import sys; p=sys.argv[1]; s=open(p).read()
s=s.replace("      - ${UPLOAD_LOCATION}:/data\n","    - type: bind\n      source: ${UPLOAD_LOCATION}\n      target: /data\n").replace("      # Do not edit the next line\n","").replace("      - /etc/localtime:/etc/localtime:ro\n","    - /etc/localtime:/etc/localtime:ro\n"); open(p,"w").write(s)
P
o=$(v4run 'v4_compose_change cache; echo rc=$?'); has "cache: long volume syntax" "rc=0" "$o"
v4case; sed -i 's/^  immich-server:/  photos:/' "$TT/app/docker-compose.yml"; cp "$TT/app/docker-compose.yml" "$TT/orig.yml"
o=$(v4run 'v4_compose_change cache; echo rc=$?'); has "unknown layout is refused" "rc=1" "$o"; same_compose "unknown layout is left alone"

# ---- preflight ----------------------------------------------------------------
pf='v4_preflight "$(get_running_version)" v4.0.1; echo rc=$?; v4_notes block; v4_notes change; v4_notes warn'
v4case; o=$(v4run "$pf"); has "ready machine passes" "rc=0" "$o"; has "plan names the cache folder" "/cache" "$o"; has "plan warns about phone app v2" "điện thoại" "$o"; has "plan says there is no way back" "không quay lại" "$o"
v4case; o=$(v4run "IZZ_ENABLE_V4=0; $pf"); has "off without the switch" "rc=1" "$o"
v4case; echo v3.4.1 > "$TT/running"; o=$(v4run "$pf"); has "older v3 must go to v3.4.3 first" "rc=1" "$o"; has "and says so" "v3.4.3" "$o"
v4case; echo v4.0.0 > "$TT/running"; o=$(v4run "$pf"); has "already on v4: not this way" "rc=1" "$o"
v4case; touch "$TT/unhealthy"; o=$(v4run "$pf"); has "unhealthy machine is blocked" "rc=1" "$o"
v4case; echo UPDATE_IN_PROGRESS=1 >> "$TT/state/state"; o=$(v4run "$pf"); has "unfinished update blocks" "rc=1" "$o"
v4case; : > "$TT/facts"; o=$(v4run "$pf"); has "unreadable database blocks" "rc=1" "$o"; has "and says unknown" "không đọc được" "$o"
v4case; echo "140012 0.3.0 0.3.0 0.8.0 0.8.0" > "$TT/facts"; o=$(v4run "$pf"); has "VectorChord 0.3 on PostgreSQL 14 can be raised" "rc=0" "$o"; has "the raise is in the plan" "VectorChord 0.3.0" "$o"
v4case; echo "160004 0.3.0 0.3.0 0.8.0 0.8.0" > "$TT/facts"; o=$(v4run "$pf"); has "VectorChord 0.3 elsewhere blocks" "rc=1" "$o"
v4case; echo "140012 0.10.0 0.10.0 0.8.0 0.8.0" > "$TT/facts"; o=$(v4run "$pf"); has "0.10 is newer than 0.4" "rc=0" "$o"; hasnt "0.10 needs no raise" "VectorChord 0.10" "$o"
v4case; echo 3 > "$TT/phones"; o=$(v4run "$pf"); has "old phones are counted" "3 điện thoại" "$o"
v4case; sed -i 's/^  database:/  db:/' "$TT/app/docker-compose.yml"; o=$(v4run "$pf"); has "external database blocks" "rc=1" "$o"

# ---- the upgrade itself -------------------------------------------------------
ap='v4_apply v3.4.3 v4.0.1 "$TT/bk/sets/x"; echo rc=$?; echo "progress=[$(state_get UPDATE_IN_PROGRESS)] last=[$(state_get LAST_UPDATE_TO)]"'
v4case; o=$(v4run "$ap"); has "upgrade succeeds" "rc=0" "$o"; has "marker is cleared" "progress=[] last=[v4.0.1]" "$o"
has "target is pinned" "IMMICH_VERSION=v4.0.1" "$(cat "$TT/app/.env")"; has "marker was written before the start" "marker before up" "$(cat "$TT/docker.log")"
has "cache mount is in place" "./cache:/cache" "$(cat "$TT/app/docker-compose.yml")"; has "database image is unchanged" ":14-vectorchord0.4.3" "$(cat "$TT/app/docker-compose.yml")"
v4case; touch "$TT/pullfail"; o=$(v4run "$ap"); has "failed download stops" "rc=1" "$o"; same_compose "failed download: Compose is as before"
has "failed download: still v3" "IMMICH_VERSION=v3.4.3" "$(cat "$TT/app/.env")"; hasnt "failed download starts nothing" "up -d" "$(cat "$TT/docker.log")"; hasnt "failed download stops nothing" "compose stop" "$(cat "$TT/docker.log")"
v4case; touch "$TT/nocount"; o=$(v4run "$ap"); has "no count, no upgrade" "rc=1" "$o"; same_compose "no count: Compose is as before"; hasnt "no count: v4 never started" "up -d" "$(cat "$TT/docker.log")"
[ ! -e "$TT/stopped" ] && ok "no count: Immich runs again" || bad "no count: Immich left stopped" "$o"
v4case; echo "11 2 1" > "$TT/after"; o=$(v4run "$ap"); has "a missing photo is not a success" "rc=2" "$o"; has "a missing photo keeps the marker" "progress=[1]" "$o"; has "and the target pin" "IMMICH_VERSION=v4.0.1" "$(cat "$TT/app/.env")"
v4case; echo "14 2 1" > "$TT/after"; o=$(v4run "$ap"); has "a photo uploaded meanwhile is fine" "rc=0" "$o"
v4case; touch "$TT/dies"; o=$(v4run "$ap"); has "no answer is not a success" "rc=2" "$o"; has "no answer keeps the marker" "progress=[1]" "$o"
v4case; touch "$TT/badset"; o=$(v4run "$ap"); has "invalid backup stops" "rc=1" "$o"; hasnt "invalid backup: nothing pulled" "pull" "$(cat "$TT/docker.log")"
v4case; echo "140012 0.3.0 0.3.0 0.8.0 0.8.0" > "$TT/facts"; sed -i 's/14-vectorchord0.4.3-pgvectors0.2.0@sha256:[0-9a-f]*/14-vectorchord0.3.0-pgvectors0.2.0/' "$TT/app/docker-compose.yml"
o=$(v4run "$ap"); has "old VectorChord: upgrade succeeds" "rc=0" "$o"; has "old VectorChord: image is raised" "14-vectorchord0.4.3" "$(cat "$TT/app/docker-compose.yml")"

# ---- API ----------------------------------------------------------------------
api='exec 3>&1 1>>"$TT/log" 2>&1; API_OUT=3; API_MODE=true; API_ACTIONS[immich.update]=high; msg(){ :; }; update_preupgrade_backup(){ UPDATE_BACKUP_SET="$TT/bk/sets/x"; }; OP_LOCK_HELD=false; declare -A API_ARG=([version]=v4.0.1)
api_run_backup_restoretest(){ [ "${#API_ARG[@]}" = 0 ] || return 1; printf "time=2\nset=x\nresult=ok\n" > "$TT/bk/.izz-restoretest"; ev_result succeeded a b; };'
v4case; o=$(v4run "$api v4_api_plan v4.0.1"); has "plan is JSON" "json ok" "$(python3 -c "$v4_js" <<< "$o" 2>&1)"; has "plan is high risk" '"risk":"high"' "$o"
v4case; echo v3.4.0 > "$TT/running"; o=$(v4run "$api v4_api_plan v4.0.1"); has "blocked plan is an error" '"error":"V4_NOT_READY"' "$o"
v4case; o=$(v4run "$api v4_api_run v4.0.1"); has "run: events are JSON" "json ok" "$(python3 -c "$v4_js" <<< "$o" 2>&1)"
has "run: steps come first" '"type":"steps"' "$(head -1 <<< "$o")"; has "run: verified result comes last" '"state":"succeeded"' "$(tail -1 <<< "$o")"
has "run: no return is announced" "no_return" "$o"
v4case; echo "11 2 1" > "$TT/after"; o=$(v4run "$api v4_api_run v4.0.1"); has "run: missing photo is verify_failed" '"state":"verify_failed"' "$(tail -1 <<< "$o")"
v4case; touch "$TT/pullfail"; o=$(v4run "$api v4_api_run v4.0.1"); has "run: failed download is failed" '"state":"failed"' "$(tail -1 <<< "$o")"; hasnt "run: and never passed the point of no return" "no_return" "$o"
v4case; o=$(v4run "$api api_run_backup_restoretest(){ ev_result failed a b; return 1; }; v4_api_run v4.0.1"); has "run: failed restore test stops" '"state":"failed"' "$(tail -1 <<< "$o")"; hasnt "run: before any change" "up -d" "$(cat "$TT/docker.log")"

v4case; o=$(v4run "$api unset -f api_run_backup_restoretest; v4_api_run v4.0.1"); has "run: no restore test, no upgrade" '"state":"failed"' "$(tail -1 <<< "$o")"; hasnt "run: untested backup changes nothing" "up -d" "$(cat "$TT/docker.log")"
v4case; o=$(v4run "$api api_run_backup_restoretest(){ printf 'set=older\nresult=ok\n' > \"\$TT/bk/.izz-restoretest\"; }; v4_api_run v4.0.1"); has "run: a test of another backup does not count" '"state":"failed"' "$(tail -1 <<< "$o")"; hasnt "run: other backup changes nothing" "up -d" "$(cat "$TT/docker.log")"
v4case; touch "$TT/flowbad"; o=$(v4run "$api v4_api_plan v4.0.1"); has "plan: backup disk away is refused early" "BACKUP_DISK_OFFLINE" "$o"
v4case; touch "$TT/flowbad"; o=$(v4run "$api v4_api_run v4.0.1"); has "run: backup disk away is refused" '"state":"failed"' "$(tail -1 <<< "$o")"; hasnt "run: refused before the backup" '"id":"backup","state":"run"' "$o"
for x in none skipped other; do v4case; case $x in none) rm "$TT/bk/.izz-restoretest" ;; skipped) printf 'set=x\nresult=skipped\n' > "$TT/bk/.izz-restoretest" ;; other) printf 'set=y\nresult=ok\n' > "$TT/bk/.izz-restoretest" ;; esac
    o=$(v4run "$ap"); has "restore test $x: the upgrade itself refuses" "rc=1" "$o"; hasnt "restore test $x: nothing pulled" "pull" "$(cat "$TT/docker.log")"; done
v4case; touch "$TT/dies"; o=$(v4run "state_write_pairs UPDATE_ASSETS 999; $ap; echo assets=[\$(state_get UPDATE_ASSETS)]"); has "old photo count is replaced" "assets=[12]" "$o"
v4case; o=$(v4run 'for p in "v3.4.3 v4.0.1" "v3.4.3 v3.4.4" "v4.0.0 v4.0.1" "v2.1.0 v4.0.1" " v4.0.1"; do set -- $p; v4_is_move "${2:+$1}" "${2:-$1}" && echo -n Y || echo -n n; done; echo; IZZ_ENABLE_V4=; v4_is_move v3.4.3 v4.0.1 && echo open || echo closed')
has "only a move from below v4 takes the v4 road" "YnnYY" "$o"; has "without the switch it still routes there, and is refused there" "open" "$o"

# ---- PostgreSQL 19 ------------------------------------------------------------
v4pg() { v4case; echo v4.0.1 > "$TT/running"; sed -i 's/^IMMICH_VERSION=.*/IMMICH_VERSION=v4.0.1/' "$TT/app/.env"; echo keep > "$TT/app/postgres/base/1"; }
pp='pg19_preflight; echo rc=$?; v4_notes block; v4_notes change'
v4pg; o=$(v4run "$pp"); has "pg19: ready machine passes" "rc=0" "$o"
v4pg; echo v3.4.3 > "$TT/running"; o=$(v4run "$pp"); has "pg19: only after v4" "rc=1" "$o"
v4pg; mkdir "$TT/app/postgres/14.bak"; o=$(v4run "$pp"); has "pg19: an older copy in the way blocks" "rc=1" "$o"
v4pg; sed -i 's/    shm_size: 128mb/    shm_size: 128mb\n    command: postgres -c x=1/' "$TT/app/docker-compose.yml"; o=$(v4run "$pp"); has "pg19: custom command blocks" "rc=1" "$o"
v4pg; sed -i 's#ghcr.io/immich-app/postgres:14[^ ]*#postgres:14#' "$TT/app/docker-compose.yml"; o=$(v4run "$pp"); has "pg19: foreign image blocks" "rc=1" "$o"
v4pg; o=$(v4run "pg19_free_bytes(){ echo 1000; }; $pp"); has "pg19: not enough space blocks" "rc=1" "$o"
pa='pg19_apply "$TT/bk/sets/x"; echo rc=$?; echo "marker=[$(state_get PG19_IN_PROGRESS)]"'
v4pg; o=$(v4run "$pa"); has "pg19: succeeds" "rc=0" "$o"; has "pg19: marker cleared" "marker=[]" "$o"; has "pg19: old database is kept" "keep" "$(cat "$TT/app/postgres/14.bak/base/1")"
has "pg19: ends on the normal image" "19-vectorchord" "$(grep 'postgres:' "$TT/app/docker-compose.yml")"; hasnt "pg19: not on the upgrade image" "-upgrade" "$(cat "$TT/app/docker-compose.yml")"
v4pg; cp "$TT/app/docker-compose.yml" "$TT/orig.yml"; touch "$TT/pgfail"; o=$(v4run "$pa"); has "pg19: failure is reported" "rc=1" "$o"; same_compose "pg19 failure: old image is back"
has "pg19 failure: old database untouched" "keep" "$(cat "$TT/app/postgres/base/1")"; [ ! -e "$TT/app/postgres/19.tmp" ] && [ ! -e "$TT/app/postgres/14.bak" ] && ok "pg19 failure: leftovers are gone" || bad "pg19 leftovers" "$(ls "$TT/app/postgres")"
has "pg19 failure: marker cleared" "marker=[]" "$o"; [ ! -e "$TT/stopped" ] && ok "pg19 failure: Immich runs again" || bad "pg19 failure: Immich stopped" "$o"
v4pg; echo "11 2 1" > "$TT/lost"; o=$(v4run "v4_counts(){ if [ -e \"\$TT/app/postgres/19/PG_VERSION\" ]; then echo '11 2 1'; else echo '12 2 1'; fi; }; $pa"); has "pg19: a missing photo rolls back" "rc=1" "$o"; has "pg19: rolled back to 14" "14" "$(cat "$TT/app/postgres/PG_VERSION" 2>&1)"
[ -n "$(compgen -G "$TT/app/postgres.pg19-failed-*")" ] && ok "pg19: the new copy is kept aside" || bad "pg19: new copy lost" "$(ls "$TT/app")"
fi

# ---- putting the old cluster back, from every place a cut can leave it ---------
pb='pg19_put_back "$TT/p" 14 T; echo rc=$?'
pbcase() { fresh; mkdir -p "$TT/p"; }
pbrun() { run "source '$HERE/../lib/35-immich-v4.sh'; $pb"; }
pbok() { [ "$(cat "$TT/p/PG_VERSION" 2>/dev/null)" = 14 ] && [ -f "$TT/p/base/1" ] && [ ! -e "$TT/p/14.bak" ] && [ ! -e "$TT/p/19" ] && [ ! -e "$TT/p/19.tmp" ] && ok "$1" || bad "$1" "$o $(find "$TT/p")"; }
pbcase; mkdir -p "$TT/p/14.bak/base" "$TT/p/19"; echo 14 > "$TT/p/14.bak/PG_VERSION"; echo a > "$TT/p/14.bak/base/1"; echo 19 > "$TT/p/19/PG_VERSION"; o=$(pbrun); pbok "put back: after a finished upgrade"
[ -f "$TT/p.pg19-failed-T/19/PG_VERSION" ] && ok "put back: the 19 copy is kept" || bad "put back: 19 copy lost" "$(find "$TT")"
pbcase; mkdir -p "$TT/p/14.bak" "$TT/p/base" "$TT/p/19.tmp"; echo 14 > "$TT/p/PG_VERSION"; echo a > "$TT/p/base/1"; o=$(pbrun); pbok "put back: before the switch"
pbcase; mkdir -p "$TT/p/14.bak/base" "$TT/p/19"; echo 14 > "$TT/p/PG_VERSION"; echo a > "$TT/p/14.bak/base/1"; echo 19 > "$TT/p/19/PG_VERSION"; o=$(pbrun); pbok "put back: cut while files were moving"
pbcase; mkdir -p "$TT/p/14.bak/base" "$TT/p/base"; echo 14 > "$TT/p/14.bak/PG_VERSION"; o=$(pbrun); has "put back: a conflict stops" "rc=1" "$o"; [ -d "$TT/p/14.bak/base" ] && [ -d "$TT/p/base" ] && ok "put back: a conflict loses nothing" || bad "conflict lost data"
pbcase; mkdir -p "$TT/p/19"; echo 19 > "$TT/p/19/PG_VERSION"; o=$(pbrun); has "put back: no old database, no move" "rc=1" "$o"; [ -f "$TT/p/19/PG_VERSION" ] && ok "put back: the only database stays" || bad "only database moved" "$(find "$TT/p")"
