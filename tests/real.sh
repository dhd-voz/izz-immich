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
# drive <typed text> <whiptail answers> <code>
cat > "$W/pre.sh" <<X
export PATH="$W/bin:\$PATH"; source "$W/lib.sh"; clear(){ :; }; pause_return(){ :; }
mkdir -p "\$STATE_DIR"; chmod 700 "\$STATE_DIR"; WORK_DIR=\$(mktemp -d); platform_gate; scan_hardware
X
drive() { printf '%b' "$2" > "$WT_ANS"; { cat "$W/pre.sh"; echo "$3"; } > "$W/run.sh"
          timeout 1500 python3 "$HERE/ptyrun.py" "$1" bash "$W/run.sh" | tee "$W/out"; return "${PIPESTATUS[0]}"; }
q() { { cat "$W/pre.sh"; echo "$1"; } > "$W/q.sh"; python3 "$HERE/ptyrun.py" "" bash "$W/q.sh" 2>&1 | tr -d '\r' | tail -"${2:-1}"; }
count() { q 'asset_count "$(svc_cid database immich_postgres)" postgres immich'; }
ver()   { q 'get_running_version'; }
sec() { echo; echo "::group::$1"; }; end() { echo "::endgroup::"; }

sec "real GitHub lookups"
v=$(q 'immich_latest_in_major 3'); [[ "$v" =~ ^v3\.[0-9]+\.[0-9]+$ ]] && ok "newest v3 from GitHub: $v" || bad "newest v3: '$v'"
g=$(q 'curl(){ case "$*" in *api.github.com*) return 22;; *) command curl "$@";; esac; }; immich_latest_in_major 3'); is "same answer without the API" "$g" "$v"
NEW=$v; end

sec "fresh install (older version on purpose)"
drive "" '0|1\n0|\n' "immich_install_version(){ printf $OLD; }; setup_wizard"
is "installed version" "$(ver)" "$OLD"; is "version is pinned in .env" "$(grep -m1 ^IMMICH_VERSION= /opt/immich-app/.env)" "IMMICH_VERSION=$OLD"
end
sec "account and photos"
B=http://127.0.0.1:2283/api; J='Content-Type: application/json'
curl -sf "$B/auth/admin-sign-up" -H "$J" -d '{"email":"t@example.com","password":"Test-1234","name":"t"}' >/dev/null || bad "admin sign-up"
TOK=$(curl -sf "$B/auth/login" -H "$J" -d '{"email":"t@example.com","password":"Test-1234"}' | python3 -c 'import json,sys;print(json.load(sys.stdin)["accessToken"])')
KEY=$(curl -sf "$B/api-keys" -H "$J" -H "Authorization: Bearer $TOK" -d '{"name":"t","permissions":["all"]}' | python3 -c 'import json,sys;print(json.load(sys.stdin)["secret"])')
[ -n "$KEY" ] && ok "api key" || bad "api key"
mk() { mkdir -p "$W/pics$1"; for i in $(seq 1 "$1"); do convert -size 640x480 plasma:fractal -seed "$1$i" "$W/pics$1/p$1-$i.jpg"; done; }
mk 12; drive "" "" "API_KEY='$KEY'; cli_upload_unlocked '$W/pics12' 2283 '$W/up.txt'"; is "import with the pinned immich-cli" "$(count)" 12
end

sec "backup on a separate disk"
truncate -s 3G "$W/bk.img"; mkfs.ext4 -q "$W/bk.img"; mkdir -p /mnt/immich-backup; mount -o loop "$W/bk.img" /mnt/immich-backup
U=$(findmnt -no UUID /mnt/immich-backup)
drive "" "" "state_set BACKUP_UUID $U; write_backup_script /opt/immich-app $U && backup_install_units && systemctl daemon-reload && systemctl enable --now izz-immich-backup.timer; backup_run_now; echo RC=\$?"
grep -q 'RC=0' "$W/out" && ok "backup is complete" || bad "backup"
is "photos on the backup disk" "$(find /mnt/immich-backup/library/upload /mnt/immich-backup/library/library -name '*.jpg' 2>/dev/null | wc -l)" 12
o=$(q 'build_dashboard; printf "%b\n" "$DASH"' 40); echo "$o"; grep -q "THIẾU bản vá" <<< "$o" && ok "old version raises the security warning" || bad "security warning"
end

sec "typed v4 is refused"
V4=$(q 'immich_latest_in_major 4'); echo "newest v4: $V4"
drive "" "0|2\n0|${V4:-v4.0.0}\n" 'module_update; echo RC=$?'; grep -q RC=1 "$W/out" && ok "v4 refused" || bad "v4 not refused"; is "still on" "$(ver)" "$OLD"
end
sec "update $OLD -> $NEW"
drive "$NEW\n" '0|1\n0|\n0|\n' 'module_update; echo RC=$?'; grep -q RC=0 "$W/out" && ok "update verified" || bad "update"
is "running version" "$(ver)" "$NEW"; is "photos after the update" "$(count)" 12
o=$(q 'build_dashboard; printf "%b\n" "$DASH"' 40); echo "$o"; grep -q "THIẾU bản vá" <<< "$o" && bad "warning still shown" || ok "security warning is gone"
end

sec "stopped Immich is reported and repaired"
(cd /opt/immich-app && docker compose stop) >/dev/null 2>&1
o=$(q 'build_dashboard; printf "%b\n" "$DASH"' 40); echo "$o"; grep -q "ĐÃ DỪNG" <<< "$o" && ok "stopped state shown" || bad "stopped state"
drive "" '0|\n' 'module_repair'; is "repair keeps the version" "$(ver)" "$NEW"; is "photos after repair" "$(count)" 12
end
sec "docker daemon stopped"
systemctl stop docker.socket docker; o=$(q 'build_dashboard; printf "%b\n" "$DASH"' 40); echo "$o"; systemctl start docker
grep -q "Docker KHÔNG chạy" <<< "$o" && ok "docker stopped is shown" || bad "docker stopped"
for i in $(seq 60); do curl -sf "$B/server/ping" >/dev/null && break; sleep 2; done
end

sec "restore cut off half-way, twice"
drive "" "" 'backup_run_now'; SET=$(ls -1d /mnt/immich-backup/sets/*/ | sort | tail -1); SET=${SET%/}
mk 3; drive "" "" "API_KEY='$KEY'; cli_upload_unlocked '$W/pics3' 2283 '$W/up.txt'" >/dev/null; is "photos before the restore" "$(count)" 15
cut_at() { # <name> <override that signals $W/mid and then hangs>
    rm -f "$W/mid"; printf '0|%s\n' "$SET" > "$WT_ANS"; { cat "$W/pre.sh"; echo "$2"; echo 'restore_run'; } > "$W/cut.sh"
    setsid python3 "$HERE/ptyrun.py" 'xoa\nkhoiphuc\n' bash "$W/cut.sh" > "$W/cut.log" 2>&1 & local p=$!
    for i in $(seq 180); do [ -e "$W/mid" ] && break; sleep 1; done
    [ -e "$W/mid" ] || { bad "$1: never reached the middle"; tail -20 "$W/cut.log"; }
    pkill -9 -f "$W/cut.sh"; kill -9 "$p" 2>/dev/null; wait "$p" 2>/dev/null
    [ -d "$(ls -d /opt/immich-app/postgres.rollback-* 2>/dev/null | head -1)" ] && ok "$1: old database is set aside at the cut" || bad "$1: no rollback copy"
    o=$(q 'build_dashboard; printf "%b\n" "$DASH"' 40); grep -q "ĐỪNG tạo tài khoản mới" <<< "$o" && ok "$1: dashboard warns" || { bad "$1: no warning"; echo "$o"; }
    drive "" '0|\n' 'module_repair'
    is "$1: photos after recovery" "$(count)" 15; is "$1: version" "$(ver)" "$NEW"
    curl -sf "$B/server/config" | grep -q '"isInitialized":true' && ok "$1: Immich does not ask for a new admin" || bad "$1: Immich looks uninitialised"
}
cut_at "library phase"  "rsync(){ touch $W/mid; sleep 300; }"
cut_at "database phase" "gunzip(){ command gunzip \"\$@\" | head -c 60000; touch $W/mid; sleep 300; }"
end
sec "complete restore"
drive 'xoa\nkhoiphuc\n' "0|$SET\n" 'restore_run'; is "photos after the restore" "$(count)" 12
is "no restore marker left" "$(q 'echo "[$(state_get RESTORE_IN_PROGRESS)]"')" "[]"
curl -sf "$B/auth/login" -H "$J" -d '{"email":"t@example.com","password":"Test-1234"}' >/dev/null && ok "old password still works" || bad "login after restore"
end
echo; echo "passed: $PASS   failed: $FAIL"; [ "$FAIL" -eq 0 ]
