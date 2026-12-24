#!/usr/bin/env bash
# Immich v4 and PostgreSQL 19 with REAL Docker. Changes the machine: only for a
# throw-away VM such as a GitHub runner.
#   sudo IZZ_THROWAWAY_VM=1 tests/real-v4.sh upgrade|fresh|oldvchord
set -uo pipefail
[ "${IZZ_THROWAWAY_VM:-}" = 1 ] && [ "$(id -u)" -eq 0 ] || { echo "needs root and IZZ_THROWAWAY_VM=1 (throw-away VM only)"; exit 2; }
SCENARIO="${1:-upgrade}"; case "$SCENARIO" in upgrade|fresh|oldvchord) ;; *) echo "unknown scenario"; exit 2 ;; esac
HERE=$(cd "$(dirname "$0")" && pwd); SRC=$(realpath "$HERE/../izz-immich.sh"); APP=/opt/immich-app
[ -e $APP ] && { echo "$APP exists: refusing"; exit 2; }
W=$(mktemp -d); mkdir "$W/bin"; cp "$HERE/stubs/whiptail" "$W/bin/"
# The calls from izz-immich.sh and lib/30-flows.sh into lib/35 live in a patch
# until they are merged. This copy tests exactly that patch; afterwards nothing is applied.
mkdir "$W/src"; cp -r "$HERE/../izz-immich.sh" "$HERE/../lib" "$HERE/../tests" "$W/src/"
if grep -q '^pg_cluster_dir() {' "$W/src/izz-immich.sh"; then echo "wiring: already in the source"
else (cd "$W/src" && patch -p1 --fuzz=0 < "$HERE/v4-wiring.patch") || { echo "v4-wiring.patch does not apply"; exit 2; }; fi
sed '$d' "$W/src/izz-immich.sh" > "$W/lib.sh"; cat "$W"/src/lib/*.sh >> "$W/lib.sh"
export WT_ANS="$W/ans" WT_LOG="$W/wt.log"; touch "$WT_ANS" "$WT_LOG"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "✔ ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "✘ FAIL $1"; }
is()  { if [ -n "$2" ] && [ "$2" = "$3" ]; then ok "$1 ($2)"; else bad "$1: got '$2', expected '$3'"; fi; }
gate() { [ "$FAIL" -eq 0 ] && return; echo "::endgroup::"; echo "STOPPED EARLY after: $1"; echo "passed: $PASS   failed: $FAIL"; exit 1; }
said() { grep -qF -- "$1" "$WT_LOG"; }
sec() { echo; echo "::group::$1"; }; end() { echo "::endgroup::"; }
cat > "$W/pre.sh" <<X
export PATH="$W/bin:\$PATH" IZZ_ENABLE_V4=1; source "$W/lib.sh"; clear(){ :; }; pause_return(){ :; }
mkdir -p "\$STATE_DIR"; chmod 700 "\$STATE_DIR"; WORK_DIR=\$(mktemp -d); platform_gate; scan_hardware
# The registry rate-limits shared runners: retry the tool's own pull.
source <(declare -f pull_guarded | sed '1s/pull_guarded/pull_once/')
pull_guarded(){ local n; for n in 1 2 3 4 5; do pull_once "\$@" && return 0; sleep \$((n * 20)); done; return 1; }
X
drive() { : > "$WT_LOG"; printf '%b' "$2" > "$WT_ANS"; { cat "$W/pre.sh"; echo "$3"; } > "$W/run.sh"
          timeout 1500 python3 "$HERE/ptyrun.py" "$1" bash "$W/run.sh" | tee "$W/out"; return "${PIPESTATUS[0]}"; }
q() { { cat "$W/pre.sh"; echo "$1"; } > "$W/q.sh"; python3 "$HERE/ptyrun.py" "" bash "$W/q.sh" 2>&1 | tr -d '\r' | tail -"${2:-1}"; }
rc0() { grep -q 'RC=0' "$W/out" && ok "$1" || bad "$1"; }
nums() { q 'v4_counts'; }              # photos users albums
ver()  { q 'get_running_version'; }
pgv()  { q 'v4_pg_major'; }
dbimg() { sed -n 's/^ *image: \(.*immich-app\/postgres.*\)/\1/p' $APP/docker-compose.yml; }
B=http://127.0.0.1:2283/api; J='Content-Type: application/json'
ping_wait() { local i; for i in $(seq 90); do curl -sf "$B/server/ping" 2>/dev/null | grep -q pong && return 0; sleep 2; done; bad "no answer: $1"; }
login() { curl -sf "$B/auth/login" -H "$J" -d '{"email":"t@example.com","password":"Test-1234"}' | python3 -c 'import json,sys;print(json.load(sys.stdin)["accessToken"])'; }
post() { curl -sf "$B/$1" -H "$J" -H "Authorization: Bearer $TOK" -d "$2"; }
field() { python3 -c 'import json,sys;print(json.load(sys.stdin)["'"$1"'"])'; }
people() {
    curl -sf "$B/auth/admin-sign-up" -H "$J" -d '{"email":"t@example.com","password":"Test-1234","name":"t"}' >/dev/null || bad "admin sign-up"
    TOK=$(login); KEY=$(post api-keys '{"name":"t","permissions":["all"]}' | field secret); [ -n "$KEY" ] && ok "api key" || bad "api key"
    post admin/users '{"email":"u@example.com","password":"Test-5678","name":"u"}' >/dev/null || bad "second user"
    post albums '{"albumName":"family"}' >/dev/null || bad "album"
}
import() { # <how many new photos>
    local d="$W/pics-$RANDOM$RANDOM" i; mkdir "$d"; for i in $(seq "$1"); do convert -size 640x480 plasma:fractal -seed "$RANDOM$i" "$d/$i.jpg"; done
    drive "" "" "API_KEY='$KEY'; cli_upload_unlocked '$d' 2283 '$W/up.txt'; echo RC=\$?; echo \"PARSED=\$(parse_upload_count '$W/up.txt')\""
    grep -q "PARSED=$1" "$W/out" && ok "immich-cli reports $1 new" || bad "immich-cli result"
}
backup() { drive "" "" 'backup_run_now; echo RC=$?'; rc0 "backup: $1"; SET=$(ls -1d /mnt/immich-backup/sets/*/ | sort | tail -1); SET=${SET%/}; }
tested() { grep -qx result=ok /mnt/immich-backup/.izz-restoretest && grep -qx "set=$(basename "$1")" /mnt/immich-backup/.izz-restoretest && ok "the backup was test-restored: $2" || { bad "restore test: $2"; cat /mnt/immich-backup/.izz-restoretest; }; }
api() { drive "" "" "(api_main $1) > '$W/ev'; echo RC=\$?"; cat "$W/ev"; }   # the entry point of the web page
restore() { drive 'xoa\nkhoiphuc\n' "0|$1\n" 'restore_run'; said "KHÔI PHỤC THÀNH CÔNG" && ok "restore: $2" || bad "restore: $2"; ping_wait "after restore"; }
pull_retry() { local i; for i in $(seq 8); do docker pull -q "$1" && return 0; sleep $((i*15)); done; return 1; }
fetch() { # images of one release, with retries: the registry limits shared runners
    local img; touch "$W/.env"
    curl -fsSL "https://github.com/immich-app/immich/releases/download/$1/docker-compose.yml" -o "$W/c-$1.yml" || bad "compose $1"
    for img in $(cd "$W" && IMMICH_VERSION=$1 UPLOAD_LOCATION=/tmp/u DB_DATA_LOCATION=/tmp/d DB_PASSWORD=x DB_USERNAME=postgres DB_DATABASE_NAME=immich docker compose -f "c-$1.yml" config --images 2>/dev/null); do pull_retry "$img" || bad "pull $img"; done
}
disk() {
    truncate -s 3G "$W/bk.img"; mkfs.ext4 -q "$W/bk.img"; mkdir -p /mnt/immich-backup; mount -o loop "$W/bk.img" /mnt/immich-backup
    U=$(findmnt -no UUID /mnt/immich-backup)
    drive "" "" "state_set BACKUP_UUID $U; write_backup_script $APP $U; echo RC=\$?"; rc0 "backup is set up"
}
install() { drive "" '0|1\n0|\n' "immich_install_version(){ printf $1; }; setup_wizard"; is "installed" "$(ver)" "$1"; ping_wait "after install"; }

sec "versions and images"
V3=$(q 'immich_latest_in_major 3'); V4=$(q 'immich_latest_in_major 4'); echo "v3=$V3 v4=$V4"
[[ "$V3" =~ ^v3\.[0-9.]+$ && "$V4" =~ ^v4\.[0-9.]+$ ]] && ok "newest: $V3, $V4" || bad "lookup"
gate "lookup"; [ "$SCENARIO" = fresh ] || fetch "$V3"; fetch "$V4"
pull_retry "$(sed -n 's/^IMMICH_CLI_IMAGE="\(.*\)"/\1/p' "$SRC")" || bad "pull immich-cli"
[ "$SCENARIO" != upgrade ] || pull_retry "$(sed -n 's/^PG19_UPGRADE_IMAGE="\(.*\)"/\1/p' "$HERE/../lib/35-immich-v4.sh")" || bad "pull pg19 upgrade"
gate "images"; end

if [ "$SCENARIO" = fresh ]; then
    sec "fresh $V4 with PostgreSQL 19"; install "$V4"; people; is "PostgreSQL" "$(pgv)" 19; import 12; is "photos users albums" "$(nums)" "12 2 1"
    [ -f $APP/postgres/19/PG_VERSION ] && ok "cluster is in postgres/19" || { bad "cluster folder"; ls -la $APP/postgres; }; gate "fresh"; end
    sec "backup and restore on 19"; disk; backup "$V4"; import 3; is "before the restore" "$(nums)" "15 2 1"
    restore "$SET" "PostgreSQL 19 set"; is "after the restore" "$(nums)" "12 2 1"; is "version" "$(ver)" "$V4"; is "PostgreSQL" "$(pgv)" 19
    [ -n "$(login)" ] && ok "old password works" || bad "login"; gate "restore on 19"; end
    sec "restore test on 19"; api "run backup.restoretest"; rc0 "restore test"; tested "$SET" "PostgreSQL 19"; gate "restore test on 19"; end
    sec "a restore cut off on 19 goes back"; import 2; is "before the cut" "$(nums)" "14 2 1"; printf '0|%s\n' "$SET" > "$WT_ANS"
    { cat "$W/pre.sh"; echo "gunzip(){ command gunzip \"\$@\" | head -c 60000; touch $W/mid; sleep 300; }"; echo restore_run; } > "$W/cut.sh"
    setsid python3 "$HERE/ptyrun.py" 'xoa\nkhoiphuc\n' bash "$W/cut.sh" > "$W/cut.log" 2>&1 & p=$!
    for i in $(seq 180); do [ -e "$W/mid" ] && break; sleep 1; done; [ -e "$W/mid" ] && ok "cut in the middle" || { bad "never reached the middle"; tail -20 "$W/cut.log"; }
    pkill -9 -f "$W/cut.sh"; kill -9 "$p" 2>/dev/null; wait "$p" 2>/dev/null
    ls -d $APP/postgres.rollback-*/19 && ok "the 19 database is set aside" || bad "no 19 rollback copy"
    drive "" '0|1\n0|\n' 'module_repair'; said "Đã quay về trạng thái trước khi khôi phục" && ok "repair returned to the old state" || bad "repair"
    ping_wait "after repair"; is "nothing is lost" "$(nums)" "14 2 1"; is "PostgreSQL" "$(pgv)" 19; is "version" "$(ver)" "$V4"; end
    echo; echo "passed: $PASS   failed: $FAIL"; [ "$FAIL" -eq 0 ]; exit
fi

sec "$V3 with photos, two users, one album"
install "$V3"
if [ "$SCENARIO" = oldvchord ]; then
    # What an installation from early 2025 still has: VectorChord 0.3.
    (cd $APP && docker compose down) && rm -rf ${APP:?}/postgres && sed -i 's#image: ghcr.io/immich-app/postgres:.*#image: ghcr.io/immich-app/postgres:14-vectorchord0.3.0-pgvectors0.2.0#' $APP/docker-compose.yml
    pull_retry ghcr.io/immich-app/postgres:14-vectorchord0.3.0-pgvectors0.2.0 || bad "pull old database image"
    (cd $APP && docker compose up -d); ping_wait "with the old database image"
    is "VectorChord before" "$(q "v4_sql \"SELECT extversion FROM pg_extension WHERE extname='vchord'\"")" 0.3.0
fi
people; import 12; is "photos users albums" "$(nums)" "12 2 1"; is "PostgreSQL" "$(pgv)" 14; disk; cp $APP/docker-compose.yml "$W/v3.yml"; gate "v3"; end

sec "$V3 -> $V4 in the terminal"
drive "" '0|1\n' "IMMICH_MAX_MAJOR=3; module_update; echo RC=\$?"; is "the normal update never leaves v3" "$(ver)" "$V3"
drive "$V4\n" '0|3\n0|\n0|\n' "module_update; echo RC=\$?"; rc0 "upgrade verified"
is "version" "$(ver)" "$V4"; is "nothing is lost" "$(nums)" "12 2 1"; is "PostgreSQL is still" "$(pgv)" 14
docker exec immich_server sh -c 'touch /cache/t && rm /cache/t' && ok "/cache is writable" || bad "/cache"
SET3=$(ls -1d /mnt/immich-backup/sets/*/ | sort | tail -1); SET3=${SET3%/}; is "backup is from" "$(sed -n 's/^immich_version=//p' "$SET3/manifest")" "$V3"; tested "$SET3" "before v4"
[ -n "$(login)" ] && ok "login on v4" || bad "login on v4"; import 3; is "import on v4 with the pinned immich-cli" "$(nums)" "15 2 1"
[ "$SCENARIO" != oldvchord ] || is "VectorChord after" "$(q "v4_sql \"SELECT extversion FROM pg_extension WHERE extname='vchord'\"")" 0.4.3
gate "v4"; end
if [ "$SCENARIO" = oldvchord ]; then echo; echo "passed: $PASS   failed: $FAIL"; exit 0; fi

sec "back to $V3 from the backup"
restore "$SET3" "$V3 set"; is "version" "$(ver)" "$V3"; is "photos users albums" "$(nums)" "12 2 1"
cmp -s "$W/v3.yml" $APP/docker-compose.yml && ok "Compose is exactly the old one" || { bad "Compose"; diff "$W/v3.yml" $APP/docker-compose.yml; }
[ -n "$(login)" ] && ok "login on v3" || bad "login on v3"; gate "back to v3"; end

sec "a failed download leaves $V3 alone"
drive "" "" "pull_guarded(){ return 1; }; v4_apply $V3 $V4 $SET3; echo RC=\$?"; grep -q RC=1 "$W/out" && ok "stopped" || bad "not stopped"
cmp -s "$W/v3.yml" $APP/docker-compose.yml && ok "Compose is unchanged" || bad "Compose changed"; is "version" "$(ver)" "$V3"; ping_wait "after the stop"; gate "failed download"; end

sec "$V3 -> $V4 through the API"
api "plan immich.update version=$V4"; rc0 "api plan"; grep -q '"risk":"high"' "$W/ev" && grep -q "/cache" "$W/ev" && ok "it is the v4 plan" || bad "plan"; is "a plan changes nothing" "$(ver)" "$V3"
api "run immich.update version=$V4"; rc0 "api run"
python3 -c 'import json,sys
e=[json.loads(l) for l in open(sys.argv[1])]; assert e[0]["type"]=="steps" and e[-1]["type"]=="result" and e[-1]["state"]=="succeeded" and any(x["type"]=="no_return" for x in e)' "$W/ev" && ok "events are complete" || bad "events"
SETA=$(ls -1d /mnt/immich-backup/sets/*/ | sort | tail -1); tested "${SETA%/}" "through the API"
is "version" "$(ver)" "$V4"; is "nothing is lost" "$(nums)" "12 2 1"; gate "api"; end

sec "PostgreSQL 19: a wrong count rolls back"
backup "$V4 on 14"; cp $APP/docker-compose.yml "$W/v4.yml"
drive "" "" "v4_counts(){ if [ \"\$(v4_pg_major)\" = 19 ]; then echo '0 0 0'; else echo '12 2 1'; fi; }; pg19_apply $SET; echo RC=\$?"
grep -q RC=1 "$W/out" && ok "reported as failed" || bad "not reported"; is "PostgreSQL is back to" "$(pgv)" 14; is "nothing is lost" "$(nums)" "12 2 1"
cmp -s "$W/v4.yml" $APP/docker-compose.yml && ok "Compose is back" || bad "Compose"; ls -d $APP/postgres.pg19-failed-*/19 && ok "the 19 copy is kept aside" || bad "no 19 copy"; [ ! -e $APP/postgres/14.bak ] && ok "no leftover folder" || bad "14.bak left"
gate "pg19 rollback"; end

sec "PostgreSQL 14 -> 19"
drive "" '0|4\n0|\n' 'module_update; echo RC=$?'; rc0 "database upgrade verified"; is "PostgreSQL" "$(pgv)" 19; is "nothing is lost" "$(nums)" "12 2 1"
[ -f $APP/postgres/14.bak/PG_VERSION ] && ok "old database is kept" || bad "old database"; case "$(dbimg)" in *:19-*-upgrade*|"") bad "database image: $(dbimg)" ;; *:19-*) ok "image: $(dbimg)" ;; *) bad "database image: $(dbimg)" ;; esac
is "vector search tables" "$(q "v4_sql \"SELECT count(*) FROM pg_extension WHERE extname IN ('vchord','vector')\"")" 2
(cd $APP && docker compose restart) && ping_wait "after a restart"; is "after a restart" "$(nums)" "12 2 1"; import 3; is "import on 19" "$(nums)" "15 2 1"; gate "pg19"; end

sec "backup and restore on 19, then back to $V3 on 14"
backup "$V4 on 19"; import 2; is "before the restore" "$(nums)" "17 2 1"
restore "$SET" "PostgreSQL 19 set"; is "after the restore" "$(nums)" "15 2 1"; is "PostgreSQL" "$(pgv)" 19; is "version" "$(ver)" "$V4"
restore "$SET3" "PostgreSQL 14 set over 19"; is "after the restore" "$(nums)" "12 2 1"; is "PostgreSQL" "$(pgv)" 14; is "version" "$(ver)" "$V3"
[ -n "$(login)" ] && ok "old password works" || bad "login"; end
echo; echo "passed: $PASS   failed: $FAIL"; [ "$FAIL" -eq 0 ]
