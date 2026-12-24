# shellcheck shell=bash
# One-click fixes (lib/20-actions.sh), driven through api_main like the web does.
# The fake docker below has a memory: what was started is what runs.
echo "== one-click fixes"
a15_new() {
    fresh; mkdir -p "$TT/bin" "$TT/d" "$TT/uuid" "$TT/apt" "$TT/app/library/upload"; : > "$TT/events.log"
    echo photo1 > "$TT/app/library/upload/a.jpg"; touch -d '2 days ago' "$TT/app/library/upload/a.jpg"
    touch "$TT/d/up"; echo v3.4.3 > "$TT/d/version"; touch "$TT/uuid/u-1"; touch "$TT/timer"
    cat > "$TT/bin/docker" <<'D'
#!/usr/bin/env bash
a="$*"; d="$TT/d"; echo "docker $a [IMMICH_VERSION=${IMMICH_VERSION:-}]" >> "$FAKE_LOG"
case "$a" in
  "compose config --format json") [ -f "$d/cfg" ] && { cat "$d/cfg"; exit 0; }; exit 1 ;;    # needs no daemon
esac
[ -f "$d/hang" ] && exec /usr/bin/sleep 300
[ -f "$d/up" ] || exit 1
all='immich-server immich-machine-learning redis database'
case "$a" in
  "info --format {{.DockerRootDir}}") echo / ;;
  info*|"compose version"*) echo ok ;;
  "compose config --services") [ -f "$d/nosvc" ] && exit 1; printf '%s\n' $all ;;
  "compose config --images") [ -f "$d/noconfig" ] && exit 1; v=${IMMICH_VERSION:-v3.4.3}; echo "ghcr.io/immich-app/immich-server:$v"; echo "ghcr.io/immich-app/postgres:14" ;;
  "compose config"*) exit 1 ;;
  "compose ps --status running --services") if [ -f "$d/running" ]; then printf '%s\n' $all; fi ;;
  "compose ps --all -q immich-server"|"compose ps -aq") echo cid1 ;;
  "compose ps -q database"|"ps -q --filter label"*) if [ -f "$d/running" ]; then echo cid1; fi ;;
  "compose ps"*|"compose logs"*) ;;
  "compose up"*) [ -f "$d/upfail" ] && { echo "Error: boom"; exit 1; }; [ -f "$d/uplie" ] || touch "$d/running" ;;
  "compose stop"*) [ -f "$d/stoplie" ] || rm -f "$d/running" ;;
  "compose pull"*) [ -f "$d/pullfail" ] || rm -f "$d/noimg" ;;
  exec*pg_stat_activity*) [ -f "$d/nosql" ] && exit 1; cat "$d/busy" 2>/dev/null || echo 0 ;;
  inspect*RestartCount*) n=$(cat "$d/rc" 2>/dev/null || echo 0); [ -f "$d/loop" ] && echo $((n+1)) > "$d/rc"; echo "$n" ;;
  inspect*Labels*) cat "$d/version" ;;
  inspect*Config.Image*) echo "sha256:pg ghcr.io/immich-app/postgres:14" ;;
  "ps -aq --no-trunc") echo cid1 ;;
  "image ls -q --no-trunc") cut -d'|' -f1 "$d/images" ;;
  "image inspect --format {{.Id}} "*) awk -F'|' -v r="${!#}" 'index($4, r " ") { print $1; f=1 } END { exit !f }' "$d/images" ;;
  "image inspect --format"*) cat "$d/images" ;;
  "image inspect"*) [ ! -f "$d/noimg" ] ;;
  "image rm"*) echo "$3" >> "$d/removed"; [ -f "$d/rmlie" ] || { awk -F'|' -v r="$3" '$1 != r && !index($4, r " ")' "$d/images" > "$d/i2"; mv "$d/i2" "$d/images"; } ;;
  *) exit 0 ;;
esac
D
    cat > "$TT/bin/systemctl" <<'D'
#!/usr/bin/env bash
echo "systemctl $*" >> "$TT/events.log"
case "$*" in
  "start docker") [ -f "$TT/d/broken" ] || touch "$TT/d/up" ;;
  "enable --now izz-immich-backup.timer") [ -f "$TT/timerlie" ] || touch "$TT/timer" ;;
  *is-enabled*timer|*is-active*timer) [ -f "$TT/timer" ] ;;
  "is-active --quiet docker") [ -f "$TT/d/up" ] ;;
  *NextElapse*) [ -f "$TT/nonext" ] || echo "Thu 2026-12-24 03:17:00 UTC" ;;
esac
D
    cat > "$TT/bin/curl" <<'D'
#!/usr/bin/env bash
case "$*" in
  *https://*ping*) [ -f "$TT/https" ] && echo '{"res":"pong"}' || exit 7 ;;
  *ping*) [ -f "$TT/d/running" ] && [ ! -f "$TT/noping" ] && echo '{"res":"pong"}' || exit 7 ;;
  *server/config*) [ -f "$TT/noinit" ] && exit 7; [ -f "$TT/empty" ] && echo '{"isInitialized":false}' || echo '{"isInitialized":true}' ;;
  *) exit 7 ;;
esac
D
    # Mount table: $TT/fstab and $TT/mounts hold "<mount point> <uuid> <options>".
    cat > "$TT/bin/findmnt" <<'D'
#!/usr/bin/env bash
a="$*"
case "$a" in
  "--fstab --list"*) [ -f "$TT/fstab" ] && cut -d' ' -f1 "$TT/fstab" ;;
  --fstab*) mp=$(sed -E 's/.*-M ([^ ]+).*/\1/' <<< "$a"); awk -v m="$mp" '$1==m { print ($2 ~ /^\//) ? $2 : "UUID=" $2 }' "$TT/fstab" 2>/dev/null ;;
  *"-M "*) mp=$(sed -E 's/.*-M ([^ ]+).*/\1/' <<< "$a"); l=$(grep "^$mp " "$TT/mounts" 2>/dev/null) || exit 1
     case "$a" in *UUID*) cut -d' ' -f2 <<< "$l";; *OPTIONS*) cut -d' ' -f3 <<< "$l";; esac ;;
  "-no UUID "*) grep "^${!#} " "$TT/mounts" 2>/dev/null | cut -d' ' -f2 | grep . ;;
  *) exit 1 ;;
esac
D
    cat > "$TT/bin/mount" <<'D'
#!/usr/bin/env bash
echo "mount $*" >> "$TT/events.log"
[ "$1" = -o ] && shift 2
[ -f "$TT/mountlie" ] && exit 0
[ $# -eq 2 ] && { echo "$2 ${1#UUID=} rw" >> "$TT/mounts"; exit 0; }
echo "$1 $(awk -v m="$1" '$1==m { print $2 }' "$TT/fstab") $(cat "$TT/mountopt" 2>/dev/null || echo rw)" >> "$TT/mounts"
D
    printf '#!/usr/bin/env bash\ngrep -q "^${!#} " "$TT/mounts" 2>/dev/null\n' > "$TT/bin/mountpoint"
    printf '#!/usr/bin/env bash\nexit 1\n' > "$TT/bin/pgrep"
    printf '#!/usr/bin/env bash\ncase "$*" in *vacuum*) echo "$*" >> "$TT/events.log"; [ -f "$TT/jlie" ] || echo 400.0M > "$TT/journal";; *disk-usage*) echo "Archived and active journals take up $(cat "$TT/journal" 2>/dev/null || echo 1.5G) in the file system.";; esac\n' > "$TT/bin/journalctl"
    printf '#!/usr/bin/env bash\ncase "$*" in *avail,target*) printf "A M\\n %%s /\\n" "$(cat "$TT/free" 2>/dev/null || echo 204800M)";; *) exec /usr/bin/df "$@";; esac\n' > "$TT/bin/df"
    # A backup job that really copies. FAKE knobs are files, as everywhere here.
    cat > "$TT/bin/job" <<'D'
#!/usr/bin/env bash
B="$TT/bk"; D=20261223-190000; S="$B/sets/$D"
echo ran >> "$TT/jobruns"
[ -f "$TT/jobbusy" ] && { echo "another izz-immich operation is running"; exit 75; }
[ -f "$TT/joblie" ] && exit 0
mkdir -p "$S" "$B/library"; echo "=== backup $D start ==="
{ echo "-- PostgreSQL database cluster dump"; [ -f "$TT/dumpcut" ] || echo "-- PostgreSQL database cluster dump complete"; } | gzip > "$S/immich-db.sql.gz"
echo "OK database 1M"
[ -f "$TT/copylie" ] || cp -a "$TT/app/library/." "$B/library/"
echo "OK library"; echo "OK config"
[ -f "$TT/suspect" ] && { printf 'set=%s\ndb=ok\nlibrary=ok\nconfig=ok\nsuspect=assets:900>3\n' "$D" > "$S/manifest"; exit 76; }
printf 'set=%s\ndb=ok\nlibrary=ok\nconfig=ok\n' "$D" > "$S/manifest"
printf 'time=%s\nset=%s\nresult=ok\nuuid=u-1\n' "$(date +%s)" "$D" > "$B/.izz-last-status"
D
    # Login appears after "tailscale up"; it completes when $TT/ts/accept exists.
    mkdir -p "$TT/ts"; echo Running > "$TT/ts/state"
    cat > "$TT/bin/tailscale" <<'D'
#!/usr/bin/env bash
t="$TT/ts"; echo "tailscale $*" >> "$TT/events.log"
[ -f "$t/hang" ] && [ "$1" != ip ] && exec /usr/bin/sleep 300
case "$*" in
  "status --json") s=$(cat "$t/state"); on=false; url=""; [ "$s" = Running ] && on=true; [ "$s" = NeedsLogin ] && [ -f "$t/asked" ] && url=https://login.tailscale.com/a/abc123
     printf '{"BackendState":"%s","AuthURL":"%s","TailscaleIPs":["100.64.0.5"],"Self":{"Online":%s,"DNSName":"box.t.ts.net."%s}}' "$s" "$url" "$on" "$(cat "$t/key" 2>/dev/null)" ;;
  up) touch "$t/asked"; [ -f "$t/accept" ] && { /usr/bin/sleep 1; echo Running > "$t/state"; }; [ -f "$t/lie" ] && exit 0; exec /usr/bin/sleep 5 ;;
  "serve status --json") [ -f "$t/unreadable" ] && exit 1; cat "$t/serve" 2>/dev/null || echo null ;;
  "serve --bg "*) [ -f "$t/consent" ] && { echo "To enable, visit: https://login.tailscale.com/f/serve?node=n1"; exit 0; }
     printf '{"TCP":{"443":{"HTTPS":true}},"Web":{"box.t.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:%s"}}}}}' "$3" > "$t/serve" ;;
  "ip -4") echo 100.64.0.5 ;;
esac
D
    chmod 755 "$TT/bin/"*
    : > "$TT/d/images"; echo "$TT/bk u-1 rw" > "$TT/mounts"
    printf '%s\n' 'sha256:srv|900|1|ghcr.io/immich-app/immich-server:v3.4.3 ' 'sha256:pg|500|1|ghcr.io/immich-app/postgres:14 ' > "$TT/d/images"
}
# a15 <plan|run> <action> [k=v]: prints the JSON lines, then "rc=N".
a15() {
    run 'PATH="$TT/bin:$PATH"; . "'"$HERE"'/../lib/00-api.sh"; . "'"$HERE"'/../lib/20-actions.sh"
sleep() { :; }; ACT_VOLUMES="$TT/volumes"; ACT_BY_UUID="$TT/uuid"; ACT_APT_CACHE="$TT/apt"; ACT_BACKUP_SCRIPT="$TT/bin/job"; ACT_BACKUP_TIMER_FILE="$TT/bin/job"
apt_get() { [ -f "$TT/aptlie" ] || rm -f "$TT"/apt/*.deb; }; lspci() { return 1; }
'"${A15_PRE:-}"'
api_main '"$*"'; echo "rc=$?" >&3'
}
a15_json() { if grep -v '^rc=' <<< "$2" | python3 -I -c 'import json,sys
e=[json.loads(l) for l in sys.stdin if l.strip()]
assert e[0]["type"]=="steps", "steps first"
assert e[-1]["type"]=="result" and sum(x["type"]=="result" for x in e)==1, "one result, last"
ids=[s["id"] for s in e[0]["steps"]]
assert all(x["id"] in ids for x in e if x["type"] in ("step","progress","no_return")), "known step ids"
if e[-1]["state"]=="succeeded": assert [x["id"] for x in e if x["type"]=="step" and x["state"]=="ok"]==ids, "all steps ok"
else: assert any(x["type"]=="step" and x["state"]=="fail" for x in e) or "khác" in e[-1]["title"]["vi"], "a failed step"' 2>"$T/a15.err"; then ok "$1: events follow the contract"; else bad "$1: events" "$(tail -1 "$T/a15.err") $2"; fi; }
# a15_is <name> <state> <output>
a15_is() { has "$1" "\"type\":\"result\",\"state\":\"$2\"" "$3"; if [ "$2" = succeeded ]; then has "$1: exit code" "rc=0" "$3"; else has "$1: exit code" "rc=1" "$3"; fi; a15_json "$1" "$3"; }
a15_noup() { hasnt "$1: database not started" "compose up" "$(cat "$TT/docker.log")"; }
a15_busy='exec 8>"$OP_LOCK"; flock -n 8; '

# docker.start
a15_new; rm "$TT/d/up"; o=$(a15 run docker.start);                         a15_is "docker.start" succeeded "$o"
a15_new; rm "$TT/d/up"; touch "$TT/d/broken"; o=$(a15 run docker.start);   a15_is "docker.start, command says ok but docker is off" failed "$o"
a15_new; rm "$TT/d/up"; o=$(A15_PRE="$a15_busy" a15 run docker.start); a15_is "docker.start, busy" failed "$o"; hasnt "docker.start, busy: daemon stays off" "start docker" "$(cat "$TT/events.log")"
a15_guard() {   # a15_guard <name> <shell code>: Docker must not be touched
    a15_new; rm "$TT/d/up"; bash -c "$2"; o=$(a15 run docker.start); a15_is "docker.start, $1" failed "$o"
    hasnt "docker.start, $1: daemon stays off" "start docker" "$(cat "$TT/events.log")"
    o=$(a15 plan docker.start); has "docker.start plan, $1: refused" '"error"' "$o"; }
a15_guard "database missing"    'rm "$TT/app/postgres/PG_VERSION"'
a15_guard "restore interrupted" 'echo RESTORE_IN_PROGRESS=1 >> "$TT/state/state"'
a15_guard "data disk missing"   'echo "$TT/app/library u-9" > "$TT/fstab"'
a15_guard "app disk missing"    'echo "$TT/app u-9" > "$TT/fstab"; rm "$TT/app/.env"'
a15_guard "app disk missing, nothing recorded" 'echo "$TT/app u-9" > "$TT/fstab"; rm "$TT/app/.env" "$TT/state/state"'
a15_guard "database on another missing disk" 'echo "{\"services\":{\"database\":{\"volumes\":[{\"type\":\"bind\",\"source\":\"$TT/db9\",\"target\":\"/var/lib/postgresql/data\"}]}}}" > "$TT/d/cfg"; mkdir "$TT/db9"; echo "$TT/db9 u-9" > "$TT/fstab"'
has "docker.start: the missing disk is named as the reason" DATA_MOUNT_MISSING "$o"
# A database in a Docker volume: only the files can answer while Docker is off.
a15_vol='echo "{\"services\":{\"database\":{\"volumes\":[{\"type\":\"volume\",\"source\":\"pg\",\"target\":\"/var/lib/postgresql/data\"}]}},\"volumes\":{\"pg\":{\"name\":\"app_pg\"}}}" > "$TT/d/cfg"; mkdir -p "$TT/volumes/app_pg/_data"'
a15_guard "database volume without a database" "$a15_vol"; has "docker.start: an unknown database is not called missing" DB_UNKNOWN "$o"
a15_new; rm "$TT/d/up"; bash -c "$a15_vol"; echo 14 > "$TT/volumes/app_pg/_data/PG_VERSION"; o=$(a15 run docker.start); a15_is "docker.start, database in a volume" succeeded "$o"

# immich.start
a15_new; o=$(a15 run immich.start); a15_is "immich.start" succeeded "$o"
has "immich.start keeps containers and version" "compose up -d --no-recreate --pull never [IMMICH_VERSION=v3.4.3]" "$(cat "$TT/docker.log")"
a15_new; touch "$TT/d/uplie"; o=$(a15 run immich.start);  a15_is "immich.start, up returns 0 but nothing runs" verify_failed "$o"
a15_new; touch "$TT/noping"; o=$(a15 run immich.start);   a15_is "immich.start, no ping" verify_failed "$o"
a15_new; touch "$TT/d/loop"; o=$(a15 run immich.start);   a15_is "immich.start, restart loop" verify_failed "$o"
a15_new; touch "$TT/empty"; o=$(a15 run immich.start);    a15_is "immich.start, empty database" verify_failed "$o"; has "it warns about accounts" "ĐỪNG tạo tài khoản mới" "$o"
a15_new; touch "$TT/d/upfail"; o=$(a15 run immich.start); a15_is "immich.start, up fails" failed "$o"
a15_new; rm "$TT/d/up"; o=$(a15 run immich.start);        a15_is "immich.start, docker off" failed "$o"; has "docker off is named" "DOCKER_DOWN" "$o"
a15_new; o=$(A15_PRE="$a15_busy" a15 run immich.start);   a15_is "immich.start, busy" failed "$o"; a15_noup "immich.start, busy"
a15_new; rm "$TT/app/postgres/PG_VERSION"; o=$(a15 run immich.start); a15_is "immich.start, database missing" failed "$o"; a15_noup "immich.start, database missing"
a15_new; touch "$TT/d/nosvc"; o=$(a15 plan immich.start); hasnt "plan does not claim services it could not measure" "Mọi dịch vụ đang chạy" "$o"
a15_new; echo UPDATE_IN_PROGRESS=1 >> "$TT/state/state"; echo UPDATE_TARGET_VERSION=v3.4.3 >> "$TT/state/state"; o=$(a15 run immich.start); a15_is "immich.start, update unfinished" failed "$o"; a15_noup "immich.start, update unfinished"
a15_new; o=$(a15 run immich.start x=1); has "unknown argument is refused" "BAD_ARGUMENT" "$o"; a15_noup "unknown argument"

# immich.repair
a15_new; sed -i 's/^IMMICH_VERSION=.*/IMMICH_VERSION=release/' "$TT/app/.env"; o=$(a15 run immich.repair); a15_is "immich.repair" succeeded "$o"
has "repair pins the running version" "IMMICH_VERSION=v3.4.3" "$(cat "$TT/app/.env")"; has "repair recreates" "--force-recreate --pull never [IMMICH_VERSION=v3.4.3]" "$(cat "$TT/docker.log")"
a15_new; touch "$TT/d/noimg" "$TT/d/pullfail"; o=$(a15 run immich.repair); a15_is "immich.repair, pull returns 0 but images are missing" failed "$o"; a15_noup "immich.repair without images"
a15_new; sed -i 's/^IMMICH_VERSION=.*/IMMICH_VERSION=release/' "$TT/app/.env"; echo '<no value>' > "$TT/d/version"; o=$(a15 run immich.repair); a15_is "immich.repair, unknown version" failed "$o"; a15_noup "unknown version"
a15_new; printf 'UPDATE_IN_PROGRESS=1\nUPDATE_TARGET_VERSION=v3.4.4\n' >> "$TT/state/state"; o=$(a15 run immich.repair); a15_is "immich.repair, wrong version runs afterwards" verify_failed "$o"; has "point of no return is announced" '"no_return"' "$o"; has "update marker is kept" "UPDATE_IN_PROGRESS=1" "$(cat "$TT/state/state")"
a15_upd() { a15_new; touch "$TT/d/running"; printf 'UPDATE_IN_PROGRESS=1\nUPDATE_FROM_VERSION=v3.3.5\nUPDATE_TARGET_VERSION=v3.4.3\n' >> "$TT/state/state"; }
a15_upd; o=$(a15 run immich.repair); a15_is "immich.repair, unfinished update, database quiet" succeeded "$o"; hasnt "the marker is cleared once verified" "UPDATE_IN_PROGRESS=1" "$(cat "$TT/state/state")"
a15_upd; echo 1 > "$TT/d/busy"; o=$(a15 run immich.repair); a15_is "immich.repair, migration still running" failed "$o"; a15_noup "migration still running"; has "it points to the update of the same version" "Cập nhật Immich, đúng phiên bản v3.4.3" "$o"
o=$(a15 plan immich.repair); has "plan refuses it too" "MIGRATION_RUNNING" "$o"
a15_upd; touch "$TT/d/nosql"; o=$(a15 run immich.repair); a15_is "immich.repair, unfinished update, database gives no answer" failed "$o"; a15_noup "database gives no answer"
a15_upd; touch "$TT/d/noimg"; o=$(A15_PRE='pull_guarded() { rm "$TT/d/noimg"; echo 1 > "$TT/d/busy"; }' a15 run immich.repair); a15_is "immich.repair, migration starts during the download" failed "$o"; a15_noup "migration starts during the download"
# The update was prepared but the old version still runs: repairing would be the update itself.
a15_old() { a15_upd; echo v3.3.5 > "$TT/d/version"; echo "UPDATE_STAGE=$1" >> "$TT/state/state"; }
a15_old prepared; o=$(a15 run immich.repair); a15_is "immich.repair, update not started" failed "$o"; a15_noup "update not started"; has "it points to the update" "Cập nhật Immich, đúng phiên bản v3.4.3" "$o"
# Update refuses this state and sends people here, so Repair must not send them back.
a15_old starting; echo 1 > "$TT/d/busy"; o=$(a15 plan immich.repair); hasnt "old version at work is not a migration" MIGRATION_RUNNING "$o"; has "and the plan says the database may be converted" "database có thể được chuyển đổi" "$o"
a15_new; o=$(A15_PRE="$a15_busy" a15 run immich.repair); a15_is "immich.repair, busy" failed "$o"

# disk.clean
a15_img() { a15_new; printf '%s\n' 'sha256:old|3000000000|1|ghcr.io/immich-app/immich-server:v3.3.5 ' 'sha256:cuda|1|1|ghcr.io/immich-app/immich-machine-learning:v3.4.3-cuda ' 'sha256:mine|1|0|my-own-build:1 ' 'sha256:dang|1|0|' >> "$TT/d/images"; touch "$TT/apt/x.deb"; }
a15_img; o=$(a15 plan disk.clean); has "plan names the image" "immich-server:v3.3.5" "$o"; hasnt "plan spares a local build" "my-own-build" "$o"; [ ! -f "$TT/d/removed" ] && ok "plan deletes nothing" || bad "plan deleted"
a15_img; o=$(a15 run disk.clean); a15_is "disk.clean" succeeded "$o"
[ "$(sort "$TT/d/removed" | tr '\n' ' ')" = "ghcr.io/immich-app/immich-server:v3.3.5 sha256:dang " ] && ok "only unused images are deleted" || bad "wrong images" "$(cat "$TT/d/removed")"
hasnt "never with force" "rm -f" "$(cat "$TT/docker.log")"; [ -f "$TT/app/library/upload/a.jpg" ] && ok "photos stay" || bad "photo gone"
a15_img; echo 15360M > "$TT/free"; o=$(a15 run disk.clean); a15_is "disk.clean, still under 20 GB" verify_failed "$o"; has "the measured value is told" "15.0 GB" "$o"
a15_img; touch "$TT/d/rmlie"; o=$(a15 run disk.clean items=images); a15_is "disk.clean, rm returns 0 but the image stays" verify_failed "$o"
a15_img; touch "$TT/jlie"; o=$(a15 run disk.clean items=journal); a15_is "disk.clean, journal not smaller" verify_failed "$o"
a15_img; touch "$TT/aptlie"; o=$(a15 run disk.clean items=apt); a15_is "disk.clean, apt cache not empty" verify_failed "$o"
a15_img; touch "$TT/d/noconfig"; o=$(a15 run disk.clean items=images); a15_is "disk.clean, images to keep unknown" verify_failed "$o"; [ ! -f "$TT/d/removed" ] && ok "then nothing is deleted" || bad "deleted blindly"
a15_img; rm "$TT/d/up"; o=$(a15 run disk.clean); a15_is "disk.clean, docker off" verify_failed "$o"; [ ! -f "$TT/apt/x.deb" ] && ok "the rest is still cleaned" || bad "apt not cleaned"
a15_img; o=$(A15_PRE="$a15_busy" a15 run disk.clean); a15_is "disk.clean, busy" failed "$o"
a15_img; o=$(a15 run disk.clean items=photos); has "unknown item is refused" "BAD_ARGUMENT" "$o"; a15_json "unknown item" "$o"

# data.mount
a15_disk() { a15_new; touch "$TT/d/running" "$TT/uuid/u-9"; echo "$TT/app/library u-9" > "$TT/fstab"; }
a15_disk; o=$(a15 plan data.mount); has "plan warns about files under the mount point" "ghi nhầm" "$o"
a15_disk; o=$(a15 run data.mount); a15_is "data.mount" succeeded "$o"; has "Immich was stopped first" "compose stop" "$(cat "$TT/docker.log")"
a15_disk; touch "$TT/mountlie"; o=$(a15 run data.mount); a15_is "data.mount, mount returns 0 but nothing is mounted" failed "$o"; a15_noup "data.mount failed"
a15_disk; echo ro > "$TT/mountopt"; o=$(a15 run data.mount); a15_is "data.mount, read-only disk" failed "$o"; a15_noup "read-only disk"
a15_disk; touch "$TT/d/stoplie"; o=$(a15 run data.mount); a15_is "data.mount, Immich does not stop" failed "$o"; hasnt "then nothing is mounted" "mount " "$(cat "$TT/events.log")"
a15_disk; rm "$TT/uuid/u-9"; o=$(a15 run data.mount); a15_is "data.mount, disk absent" failed "$o"; has "Immich is not stopped for nothing" "running" "$(ls "$TT/d")"
a15_disk; echo "$TT/app/library /dev/sdb1" > "$TT/fstab"; o=$(a15 plan data.mount); has "a device name is not an identity" "DATA_NOT_BY_UUID" "$o"
a15_disk; echo "$TT/app/library u-7 rw" >> "$TT/mounts"; o=$(a15 plan data.mount); has "another disk there is refused" "WRONG_DISK" "$o"
a15_disk; rm "$TT/d/up" "$TT/d/running"; o=$(a15 run data.mount); a15_is "data.mount, docker off" succeeded "$o"
a15_disk; o=$(A15_PRE="$a15_busy" a15 run data.mount); a15_is "data.mount, busy" failed "$o"

# backup.mount, backup.timer
a15_new; : > "$TT/mounts"; o=$(a15 run backup.mount); a15_is "backup.mount" succeeded "$o"; has "mounted by UUID" "mount -o nosuid,nodev UUID=u-1" "$(cat "$TT/events.log")"
a15_new; : > "$TT/mounts"; touch "$TT/mountlie"; o=$(a15 run backup.mount); a15_is "backup.mount, mount returns 0 but nothing is mounted" failed "$o"
a15_new; : > "$TT/mounts"; o=$(A15_PRE="$a15_busy" a15 run backup.mount); a15_is "backup.mount, busy" failed "$o"
a15_new; echo "$TT/bk u-7 rw" > "$TT/mounts"; o=$(a15 run backup.mount); a15_is "backup.mount, another disk" failed "$o"
a15_new; rm "$TT/timer"; o=$(a15 run backup.timer); a15_is "backup.timer" succeeded "$o"; has "next run is told" "2026-12-24" "$o"
a15_new; rm "$TT/timer"; touch "$TT/timerlie"; o=$(a15 run backup.timer); a15_is "backup.timer, enable returns 0 but it is off" failed "$o"
a15_new; touch "$TT/nonext"; o=$(a15 run backup.timer); a15_is "backup.timer, no next run" verify_failed "$o"

# backup.run
a15_bk() { a15_new; touch "$TT/d/running"; }
a15_bk; o=$(a15 run backup.run); a15_is "backup.run" succeeded "$o"
a15_bk; touch "$TT/joblie"; o=$(a15 run backup.run); a15_is "backup.run, job returns 0 without a backup" verify_failed "$o"
a15_bk; touch "$TT/copylie"; o=$(a15 run backup.run); a15_is "backup.run, a photo is missing" verify_failed "$o"; has "missing files are counted" "Còn 1 tệp" "$o"
a15_bk; mv "$TT/app/library/upload/a.jpg" "$TT/app/library/upload/Ảnh Tết.jpg"; touch "$TT/copylie"; o=$(a15 run backup.run); a15_is "backup.run, a photo with an accented name is missing" verify_failed "$o"
a15_bk; mv "$TT/app/library/upload/a.jpg" "$TT/app/library/upload/a"$'\n'"b.jpg"; touch "$TT/copylie"; o=$(a15 run backup.run); a15_is "backup.run, a photo with a line break in its name is missing" verify_failed "$o"
a15_bk; touch "$TT/copylie"; o=$(A15_PRE='date() { if [ "$*" = +%s ]; then stat -c %Z "$TT/app/library/upload/a.jpg"; else command date "$@"; fi; }' a15 run backup.run); a15_is "backup.run, a photo added in the second it began is missing" verify_failed "$o"
a15_bk; touch "$TT/dumpcut"; o=$(a15 run backup.run); a15_is "backup.run, truncated dump" verify_failed "$o"
a15_bk; touch "$TT/suspect"; o=$(a15 run backup.run); a15_is "backup.run, suspicious change" verify_failed "$o"; has "the suspicion is named" "đáng ngờ" "$o"
a15_bk; touch "$TT/jobbusy"; o=$(a15 run backup.run); a15_is "backup.run, busy" failed "$o"
a15_bk; rm "$TT/d/up"; o=$(a15 run backup.run); a15_is "backup.run, docker off" failed "$o"; [ ! -f "$TT/jobruns" ] && ok "job not started without docker" || bad "job ran"
a15_bk; : > "$TT/mounts"; o=$(a15 run backup.run); has "backup disk offline is named" "BACKUP_DISK_OFFLINE" "$o"

# tailscale
a15_new; o=$(a15 run tailscale.up); a15_is "tailscale.up, already connected" succeeded "$o"
a15_new; echo NeedsLogin > "$TT/ts/state"; touch "$TT/ts/accept"; o=$(A15_PRE='sleep() { /usr/bin/sleep 0.1; }' a15 run tailscale.up); a15_is "tailscale.up with sign-in" succeeded "$o"; has "sign-in link is sent" "https://login.tailscale.com/a/abc123" "$o"; hasnt "no setting is changed" "tailscale up -" "$(cat "$TT/events.log")"
a15_new; echo NeedsLogin > "$TT/ts/state"; touch "$TT/ts/lie"; o=$(a15 run tailscale.up); a15_is "tailscale.up returns 0 but is not signed in" failed "$o"
a15_new; echo ',"KeyExpiry":"'"$(date -u -d '+5 days' +%FT%TZ)"'"' > "$TT/ts/key"; o=$(A15_PRE='sleep() { /usr/bin/sleep 0.01; }' a15 run tailscale.up); a15_is "tailscale.up, key about to expire" verify_failed "$o"
a15_sv() { a15_new; touch "$TT/d/running" "$TT/https"; }
a15_sv; o=$(a15 run tailscale.serve); a15_is "tailscale.serve" succeeded "$o"; has "address is told" "https://box.t.ts.net" "$o"
for f in empty noinit; do a15_sv; touch "$TT/$f"; o=$(a15 run tailscale.serve); a15_is "tailscale.serve, administrator account: $f" failed "$o"; hasnt "$f: no address is created" "serve --bg" "$(cat "$TT/events.log")"; done
a15_sv; rm "$TT/https"; o=$(a15 run tailscale.serve); a15_is "tailscale.serve, no answer over HTTPS" verify_failed "$o"
a15_sv; touch "$TT/ts/consent"; o=$(a15 run tailscale.serve); a15_is "tailscale.serve returns 0 but needs consent" failed "$o"; [ "$(grep -c '"type":"link"' <<< "$o")" = 1 ] && ok "consent link is sent once" || bad "consent link" "$o"
for h in '{"Proxy":"http://127.0.0.1:8090"}' '{"Path":"/srv/www"}' '{"Text":"hi"}'; do
    a15_sv; echo '{"TCP":{"443":{"HTTPS":true}},"Web":{"box.t.ts.net:443":{"Handlers":{"/":'"$h"'}}}}' > "$TT/ts/serve"; o=$(a15 run tailscale.serve); a15_is "tailscale.serve, taken by $h" failed "$o"; hasnt "not overwritten" "serve --bg" "$(cat "$TT/events.log")"; done
a15_sv; echo '{"TCP":{"443":{"TCPForward":"127.0.0.1:22"}}}' > "$TT/ts/serve"; o=$(a15 plan tailscale.serve); has "a TCP forward is respected" "PORT_IN_USE" "$o"
a15_sv; echo '{"AllowFunnel":{"box.t.ts.net:443":true}}' > "$TT/ts/serve"; o=$(a15 plan tailscale.serve); has "Funnel is refused" "FUNNEL_ON" "$o"
a15_sv; touch "$TT/ts/unreadable"; o=$(a15 run tailscale.serve); a15_is "tailscale.serve, state unreadable" failed "$o"; hasnt "nothing is changed then" "serve --bg" "$(cat "$TT/events.log")"
a15_sv; o=$(A15_PRE="$a15_busy" a15 run tailscale.serve); a15_is "tailscale.serve, busy" failed "$o"
a15_new; rm "$TT/d/up"; o=$(a15 run tailscale.serve); a15_is "tailscale.serve, docker off" failed "$o"

# every plan is one valid Plan object and changes nothing
for x in docker.start immich.start immich.repair disk.clean backup.run backup.mount backup.timer tailscale.up tailscale.serve data.mount; do
    a15_sv; [ $x = data.mount ] && { touch "$TT/uuid/u-9"; echo "$TT/app/library u-9" > "$TT/fstab"; }
    o=$(a15 plan $x)
    if grep -v '^rc=' <<< "$o" | python3 -I -c 'import json,sys; p=json.loads(sys.stdin.read()); assert p["action"]==sys.argv[1] and p["risk"] in ("low","medium") and p["changes"] and all(set(c)=={"vi","en"} for c in p["changes"]+p["warnings"])' $x 2>/dev/null; then ok "plan $x"; else bad "plan $x" "$o"; fi
    hasnt "plan $x changes nothing" "compose up" "$(cat "$TT/docker.log")$(grep -E '^(mount|tailscale (up|serve --bg)|systemctl (start|enable))' "$TT/events.log" | sed 's/^/compose up /')"
done

# The control panel gives up on a plan after 55 seconds, so a program that hangs must not use them up.
a15_slow() {   # a15_slow <action> <marker file>: the plan answers with valid JSON in time
    local t0=$SECONDS o; a15_sv; touch "$TT/$2"; [ "$1" = data.mount ] && { touch "$TT/uuid/u-9"; echo "$TT/app/library u-9" > "$TT/fstab"; }
    bash -c "$a15_vol"; echo 14 > "$TT/volumes/app_pg/_data/PG_VERSION"
    o=$(A15_PRE='ACT_PLAN_SECONDS=4; ACT_INFO_SECONDS=2' a15 plan "$1")
    if [ $((SECONDS - t0)) -lt 20 ] && grep -v '^rc=' <<< "$o" | python3 -I -c 'import json,sys; json.loads(sys.stdin.read())' 2>/dev/null; then ok "plan $1 with a hanging ${2%%/*}: in time"; else bad "plan $1 with a hanging ${2%%/*} took $((SECONDS - t0)) s" "$o"; fi; }
for x in docker.start immich.start immich.repair disk.clean backup.run tailscale.serve data.mount; do a15_slow $x d/hang; done
for x in tailscale.up tailscale.serve; do a15_slow $x ts/hang; done
