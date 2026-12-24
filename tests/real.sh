#!/usr/bin/env bash
# End-to-end test with REAL Docker, Immich and PostgreSQL. Changes the machine:
# only for a throw-away VM such as a GitHub runner.
#   sudo IZZ_THROWAWAY_VM=1 tests/real.sh
set -uo pipefail
[ "${IZZ_THROWAWAY_VM:-}" = 1 ] && [ "$(id -u)" -eq 0 ] || { echo "needs root and IZZ_THROWAWAY_VM=1 (throw-away VM only)"; exit 2; }
HERE=$(cd "$(dirname "$0")" && pwd); SRC=$(realpath "$HERE/../izz-immich.sh")
[ -e /opt/immich-app ] && { echo "/opt/immich-app exists: refusing"; exit 2; }
W=$(mktemp -d); sed '$d' "$SRC" > "$W/lib.sh"; mkdir "$W/bin"; cp "$HERE/stubs/whiptail" "$W/bin/"
export WT_ANS="$W/ans" WT_LOG="$W/wt.log"; touch "$WT_ANS" "$WT_LOG"
OLD=v3.3.5
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "✔ ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "✘ FAIL $1"; }
is()  { if [ "$2" = "$3" ]; then ok "$1 ($2)"; else bad "$1: got '$2', expected '$3'"; fi; }
# Two equal error messages are not a pass: a value counts only in the right shape.
VER_RE='^v[0-9]+\.[0-9]+\.[0-9]+$'
is_ver() { if [[ "$2" =~ $VER_RE && "$3" =~ $VER_RE ]]; then is "$@"; else bad "$1: not a version: got '$2', expected '$3'"; fi; }
is_num() { if [[ "$2" =~ ^[0-9]+$ && "$3" =~ ^[0-9]+$ ]]; then is "$@"; else bad "$1: not a number: got '$2', expected '$3'"; fi; }
summary() { echo; echo "passed: $PASS   failed: $FAIL"; }
# Later stages build on earlier ones: stop at the first broken stage.
gate() { [ "$FAIL" -eq 0 ] && return; echo "::endgroup::"; echo "STOPPED EARLY after: $1"; summary; exit 1; }
# said <text>: a dialog with this text was shown since the last drive
said() { grep -qF -- "$1" "$WT_LOG"; }
# drive <typed text> <whiptail answers> <code>
cat > "$W/pre.sh" <<X
export PATH="$W/bin:\$PATH"; source "$W/lib.sh"; clear(){ :; }; pause_return(){ :; }
mkdir -p "\$STATE_DIR"; chmod 700 "\$STATE_DIR"; WORK_DIR=\$(mktemp -d); platform_gate; scan_hardware
X
drive() { : > "$WT_LOG"; printf '%b' "$2" > "$WT_ANS"; { cat "$W/pre.sh"; echo "$3"; } > "$W/run.sh"
          timeout 1500 python3 "$HERE/ptyrun.py" "$1" bash "$W/run.sh" | tee "$W/out"; return "${PIPESTATUS[0]}"; }
q() { { cat "$W/pre.sh"; echo "$1"; } > "$W/q.sh"; python3 "$HERE/ptyrun.py" "" bash "$W/q.sh" 2>&1 | tr -d '\r' | tail -"${2:-1}"; }
count() { q 'asset_count "$(svc_cid database immich_postgres)" postgres immich'; }
ver()   { q 'get_running_version'; }
sec() { echo; echo "::group::$1"; }; end() { echo "::endgroup::"; }
# "No warning" proves nothing unless the dashboard itself was produced.
dash() { DASHOUT=$(q 'build_dashboard; printf "%b\n" "$DASH"' 40); echo "$DASHOUT"
         grep -q "Docker" <<< "$DASHOUT" && grep -q "Immich" <<< "$DASHOUT" && grep -q "Sao lưu" <<< "$DASHOUT" && return 0
         bad "$1: the dashboard was not produced"; return 1; }
shows() { dash "$1" || return; if grep -qF -- "$2" <<< "$DASHOUT"; then ok "$1"; else bad "$1"; fi; }
ping_wait() { for i in $(seq 90); do curl -sf "$B/server/ping" 2>/dev/null | grep -q pong && return 0; sleep 2; done; return 1; }

sec "test harness"
is "script runs on its own terminal" "$(q 'echo READY')" READY; gate "test harness"; end

sec "real GitHub lookups"
v=$(q 'immich_latest_in_major 3'); [[ "$v" =~ ^v3\.[0-9]+\.[0-9]+$ ]] && ok "newest v3 from GitHub: $v" || bad "newest v3: '$v'"
g=$(q 'curl(){ case "$*" in *api.github.com*) return 22;; *) command curl "$@";; esac; }; immich_latest_in_major 3'); is_ver "same answer without the API" "$g" "$v"
NEW=$v; gate "GitHub lookups"; end

# The registry rate-limits shared runners now and then: fetch with retries first.
pull_retry() { local i; for i in $(seq 8); do docker pull -q "$1" && return 0; sleep $((i*15)); done; return 1; }
sec "fetch images"
touch "$W/.env"   # the compose file names it as env_file
for v in $OLD $NEW; do
    curl -fsSL "https://github.com/immich-app/immich/releases/download/$v/docker-compose.yml" -o "$W/compose-$v.yml" || bad "compose $v"
    for img in $(cd "$W" && IMMICH_VERSION=$v UPLOAD_LOCATION=/tmp/u DB_DATA_LOCATION=/tmp/d DB_PASSWORD=x DB_USERNAME=postgres DB_DATABASE_NAME=immich \
                 docker compose -f "compose-$v.yml" config --images 2>/dev/null); do
        pull_retry "$img" || bad "pull $img"
    done
    docker image inspect "ghcr.io/immich-app/immich-server:$v" >/dev/null 2>&1 || bad "server image $v missing"
done
pull_retry "$(sed -n 's/^IMMICH_CLI_IMAGE="\(.*\)"/\1/p' "$SRC")" || bad "pull immich-cli"
gate "images"; end
sec "fresh install (older version on purpose)"
drive "" '0|1\n0|\n' "immich_install_version(){ printf $OLD; }; setup_wizard"
is_ver "installed version" "$(ver)" "$OLD"; is "version is pinned in .env" "$(grep -m1 ^IMMICH_VERSION= /opt/immich-app/.env)" "IMMICH_VERSION=$OLD"
B=http://127.0.0.1:2283/api; J='Content-Type: application/json'
ping_wait && ok "Immich answers" || bad "Immich does not answer"
gate "fresh install"; end
sec "account and photos"
curl -sf "$B/auth/admin-sign-up" -H "$J" -d '{"email":"t@example.com","password":"Test-1234","name":"t"}' >/dev/null || bad "admin sign-up"
TOK=$(curl -sf "$B/auth/login" -H "$J" -d '{"email":"t@example.com","password":"Test-1234"}' | python3 -c 'import json,sys;print(json.load(sys.stdin)["accessToken"])')
KEY=$(curl -sf "$B/api-keys" -H "$J" -H "Authorization: Bearer $TOK" -d '{"name":"t","permissions":["all"]}' | python3 -c 'import json,sys;print(json.load(sys.stdin)["secret"])')
[ -n "$KEY" ] && ok "api key" || bad "api key"
mk() { mkdir -p "$W/pics$1"; for i in $(seq 1 "$1"); do convert -size 640x480 plasma:fractal -seed "$1$i" "$W/pics$1/p$1-$i.jpg"; done; }
mk 12; drive "" "" "API_KEY='$KEY'; cli_upload_unlocked '$W/pics12' 2283 '$W/up.txt'"; is_num "import with the pinned immich-cli" "$(count)" 12
gate "account and photos"; end

sec "backup on a separate disk"
truncate -s 3G "$W/bk.img"; mkfs.ext4 -q "$W/bk.img"; mkdir -p /mnt/immich-backup; mount -o loop "$W/bk.img" /mnt/immich-backup
U=$(findmnt -no UUID /mnt/immich-backup)
drive "" "" "state_set BACKUP_UUID $U; write_backup_script /opt/immich-app $U && backup_install_units && systemctl daemon-reload && systemctl enable --now izz-immich-backup.timer; backup_run_now; echo RC=\$?"
grep -q 'RC=0' "$W/out" && ok "backup is complete" || bad "backup"
is_num "photos on the backup disk" "$(find /mnt/immich-backup/library/upload /mnt/immich-backup/library/library -name '*.jpg' 2>/dev/null | wc -l)" 12
shows "old version raises the security warning" "THIẾU bản vá"
gate "backup"; end

sec "typed v4 is refused"
V4=$(q 'immich_latest_in_major 4'); echo "newest v4: $V4"
drive "" "0|2\n0|${V4:-v4.0.0}\n" 'module_update; echo RC=$?'; grep -q RC=1 "$W/out" && said "Chưa hỗ trợ lên" && ok "v4 refused for being v4" || bad "v4 not refused"; is_ver "still on" "$(ver)" "$OLD"
gate "v4 refusal"; end
sec "update $OLD -> $NEW"
drive "$NEW\n" '0|1\n0|\n0|\n' 'module_update; echo RC=$?'; grep -q RC=0 "$W/out" && said "CẬP NHẬT IMMICH THÀNH CÔNG" && ok "update verified" || bad "update"
is_ver "running version" "$(ver)" "$NEW"; is_num "photos after the update" "$(count)" 12
if dash "after the update"; then grep -q "THIẾU bản vá" <<< "$DASHOUT" && bad "security warning still shown" || ok "security warning is gone"; fi
gate "update"; end

sec "stopped Immich is reported and repaired"
(cd /opt/immich-app && docker compose stop) >/dev/null 2>&1 || bad "docker compose stop"
curl -sf "$B/server/ping" >/dev/null && bad "Immich still answers after stop" || ok "Immich is really stopped"
shows "stopped state shown" "ĐÃ DỪNG"
drive "" '0|\n' 'module_repair'; ping_wait && ok "Immich answers after repair" || bad "no answer after repair"
is_ver "repair keeps the version" "$(ver)" "$NEW"; is_num "photos after repair" "$(count)" 12
gate "repair"; end
sec "docker daemon stopped"
systemctl stop docker.socket docker || bad "could not stop docker"
docker info >/dev/null 2>&1 && bad "docker still answers" || ok "docker is really stopped"
shows "docker stopped is shown" "Docker KHÔNG chạy"
systemctl start docker; ping_wait && ok "Immich is back with docker" || bad "Immich did not come back"
gate "docker stopped"; end

sec "restore cut off half-way, twice"
drive "" "" 'backup_run_now; echo RC=$?'; grep -q RC=0 "$W/out" || bad "backup before the restore"; SET=$(ls -1d /mnt/immich-backup/sets/*/ | sort | tail -1); SET=${SET%/}
mk 3; drive "" "" "API_KEY='$KEY'; cli_upload_unlocked '$W/pics3' 2283 '$W/up.txt'" >/dev/null; is_num "photos before the restore" "$(count)" 15
[ -s "$SET/immich-db.sql.gz" ] && ok "backup set to restore: $(basename "$SET")" || bad "no backup set"
gate "before the restore"
cut_at() { # <name> <override that signals $W/mid and then hangs> [menu answer]
    rm -f "$W/mid"; printf '0|%s\n' "$SET" > "$WT_ANS"; { cat "$W/pre.sh"; echo "$2"; echo 'restore_run'; } > "$W/cut.sh"
    setsid python3 "$HERE/ptyrun.py" 'xoa\nkhoiphuc\n' bash "$W/cut.sh" > "$W/cut.log" 2>&1 & local p=$!
    for i in $(seq 180); do [ -e "$W/mid" ] && break; sleep 1; done
    [ -e "$W/mid" ] || { bad "$1: never reached the middle"; tail -20 "$W/cut.log"; }
    pkill -9 -f "$W/cut.sh"; kill -9 "$p" 2>/dev/null; wait "$p" 2>/dev/null
    [ -d "$(ls -d /opt/immich-app/postgres.rollback-* 2>/dev/null | head -1)" ] && ok "$1: old database is set aside at the cut" || bad "$1: no rollback copy"
    shows "$1: dashboard warns" "ĐỪNG tạo tài khoản mới"
    # A half-loaded database is in place in the database phase: Repair then shows
    # a menu, and "1" is "return to the database from before the restore".
    drive "" "0|${3:-}\n" 'module_repair'
    said "Đã quay về trạng thái trước khi khôi phục" && ok "$1: repair returned to the old state" || bad "$1: repair did not report recovery"
    ping_wait || bad "$1: no answer after recovery"
    is_num "$1: photos after recovery" "$(count)" 15; is_ver "$1: version" "$(ver)" "$NEW"
    curl -sf "$B/server/config" | grep -q '"isInitialized":true' && ok "$1: Immich does not ask for a new admin" || bad "$1: Immich looks uninitialised"
}
cut_at "library phase"  "rsync(){ touch $W/mid; sleep 300; }"
gate "recovery, library phase"
cut_at "database phase" "gunzip(){ command gunzip \"\$@\" | head -c 60000; touch $W/mid; sleep 300; }" 1
gate "recovery, database phase"; end
sec "complete restore"
drive 'xoa\nkhoiphuc\n' "0|$SET\n" 'restore_run'; said "KHÔI PHỤC THÀNH CÔNG" && ok "restore reports success" || bad "restore did not report success"
ping_wait || bad "no answer after the restore"; is_num "photos after the restore" "$(count)" 12
is "no restore marker left" "$(q 'echo "[$(state_get RESTORE_IN_PROGRESS)]"')" "[]"
curl -sf "$B/auth/login" -H "$J" -d '{"email":"t@example.com","password":"Test-1234"}' >/dev/null && ok "old password still works" || bad "login after restore"
end
summary; [ "$FAIL" -eq 0 ]
