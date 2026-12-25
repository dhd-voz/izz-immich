#!/usr/bin/env bash
# Behaviour tests with fake docker/systemctl/GitHub. No system change is made.
#   sudo tests/unit.sh [path/to/izz-immich.sh]
# Run it against v3.4.0 and it must FAIL: that proves the tests see the bugs.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
SRC=$(realpath "${1:-$HERE/../izz-immich.sh}")
[ "$(id -u)" -eq 0 ] || { echo "run as root (sudo)"; exit 2; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; chmod 755 "$T"
# The tool without its last line (main "$@"), with private paths.
sed -e '$d' -e "s#^STATE_DIR=.*#STATE_DIR=\"\$TT/state\"#" -e "s#^LOG_FILE=.*#LOG_FILE=\"\$TT/log\"#" \
    -e "s#^DEFAULT_APP_DIR=.*#DEFAULT_APP_DIR=\"\$TT/app\"#" -e "s#^BACKUP_MOUNT=.*#BACKUP_MOUNT=\"\$TT/bk\"#" \
    -e "s#^OP_LOCK=.*#OP_LOCK=\"\$TT/op.lock\"#" "$SRC" > "$T/lib.sh"
tail -1 "$SRC" | grep -q '^main "\$@"$' || { echo "unexpected last line"; exit 2; }
PASS=0; FAIL=0
TU="izzt$$"; SOCK="izz$$"          # unique names: suites may run in parallel
fresh() {   # new sandbox: a healthy installation with a good backup
    TT=$(mktemp -d "$T/case.XXXX"); export TT; chmod 755 "$TT"
    mkdir -p "$TT/state" "$TT/app/postgres" "$TT/app/library" "$TT/bk/sets"
    printf 'UPLOAD_LOCATION=%s\nDB_DATA_LOCATION=%s\nIMMICH_VERSION=v3.4.3\nDB_PASSWORD=x\n' "$TT/app/library" "$TT/app/postgres" > "$TT/app/.env"
    printf "services:\n  immich-server:\n    ports:\n      - '127.0.0.1:2283:2283'\n" > "$TT/app/docker-compose.yml"
    echo 14 > "$TT/app/postgres/PG_VERSION"; mkdir "$TT/app/postgres/global"; printf IDENTITY > "$TT/app/postgres/global/pg_control"
    printf 'APP_DIR=%s\nBACKUP_UUID=u-1\nACCEPTED_TERMS=5\n' "$TT/app" > "$TT/state/state"
    printf 'time=%s\nset=x\nresult=ok\nuuid=u-1\n' "$(date +%s)" > "$TT/bk/.izz-last-status"
    export WT_ANS="$TT/ans" WT_LOG="$TT/wt.log" FAKE_LOG="$TT/docker.log"; : > "$WT_ANS"; : > "$WT_LOG"; : > "$FAKE_LOG"
}
# run <code>: source the tool in a clean shell and execute code
run() { PATH="$HERE/stubs:$PATH" timeout 60 bash -c 'source "'"$T"'/lib.sh"; pause_return(){ :; }; clear(){ :; }; WORK_DIR=$(mktemp -d "$TT/w.XXXX"); APP_DIR="$TT/app"; PLATFORM_CAN_MUTATE=false
'"$1" 2>&1; }
ok()  { PASS=$((PASS+1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL $1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | tail -6 | sed 's/^/         /'; }
has() { if grep -qF -- "$2" <<< "$3"; then ok "$1"; else bad "$1 (missing: $2)" "$3"; fi; }
hasnt() { if grep -qF -- "$2" <<< "$3"; then bad "$1 (must not contain: $2)" "$3"; else ok "$1"; fi; }
HEALTHY='Mọi thứ đang hoạt động tốt'
dash='IMMICH_INSTALLED=true; build_dashboard; printf "%b\n" "$DASH"; printf "todo:%s\n" ${#H_TODO[@]}'

echo "== health says what is true"
fresh; o=$(run "$dash");                                   has   "healthy machine is reported healthy" "$HEALTHY" "$o"
fresh; o=$(FAKE_DOCKER=down run "$dash");                  hasnt "docker down is not healthy" "$HEALTHY" "$o"; has "docker down is named" "Docker KHÔNG chạy" "$o"
fresh; o=$(FAKE_IMMICH=down FAKE_PING=no run "$dash");     hasnt "immich down is not healthy" "$HEALTHY" "$o"
fresh; o=$(FAKE_IMMICH=partial FAKE_PING=no run "$dash");  hasnt "partial is not healthy" "$HEALTHY" "$o"
fresh; o=$(FAKE_PING=no run "$dash");                      hasnt "no ping answer is not healthy" "$HEALTHY" "$o"
for f in 0 3 19; do fresh; o=$(FAKE_FREE=$f run "$dash");  hasnt "${f}GB free is not healthy" "$HEALTHY" "$o"
    if grep 'Ổ đĩa' <<< "$o" | grep -q '●'; then bad "${f}GB free: disk light is green" "$o"; else ok "${f}GB free: disk light is not green"; fi; done
fresh; sed -i "s/result=ok/result=failed/" "$TT/bk/.izz-last-status"; o=$(run "$dash"); hasnt "failed backup is not healthy" "$HEALTHY" "$o"
fresh; o=$(FAKE_UUID=other run "$dash");                   hasnt "wrong backup disk is not healthy" "$HEALTHY" "$o"
fresh; now=$(date +%s); o=$(FAKE_SVC_RESULT=exit-code FAKE_SVC_START=$((now-7200)) run "$dash"); has "manual backup after a failed one counts" "$HEALTHY" "$o"
fresh; now=$(date +%s); sed -i "s/^time=.*/time=$((now-7200))/" "$TT/bk/.izz-last-status"; o=$(FAKE_SVC_RESULT=exit-code FAKE_SVC_START=$((now-60)) run "$dash"); hasnt "unit failure newer than the status is shown" "$HEALTHY" "$o"
fresh; o=$(FAKE_VERSION=v3.3.5 run "$dash");               has "missing security fix is reported" "THIẾU bản vá" "$o"
fresh; o=$(FAKE_VERSION=v4.0.1 run "$dash");               hasnt "v4 is not reported as lacking the v3 fix" "THIẾU bản vá" "$o"
fresh; mkdir -p "$TT/my photos"; sed -i "s#^UPLOAD_LOCATION=.*#UPLOAD_LOCATION=$TT/my photos#" "$TT/app/.env"
o=$(run 'df(){ case "$*" in *"my photos") printf "A\n 2G /m\n";; *avail,target*) printf "A\n 200G /\n";; *) printf "A\n 500G\n";; esac; }; '"$dash"); hasnt "library path with a space is monitored" "$HEALTHY" "$o"

echo "== manual input does not kill the tool"
fresh; printf '0|2\n0|v3.4.3\n' > "$TT/ans"
o=$(FAKE_VERSION=v3.3.5 FAKE_TAGS="v3.3.5 v3.4.3" run 'update_preupgrade_backup(){ echo REACHED; return 1; }; module_update; echo rc=$?'); has "typed update version reaches the backup step" "REACHED" "$o"; hasnt "no unbound variable (update)" "unbound" "$o"
fresh; rm "$TT/app/.env"; printf '0|2\n0|%s/new\n0|2299\n1|\n' "$TT" > "$TT/ans"
o=$(run 'validate_app_dir(){ echo "DIR=$1"; VALID_DIR="$1"; }; validate_port(){ echo "PORT=$1"; }; setup_wizard; echo rc=$?'); has "custom folder is read" "DIR=$TT/new" "$o"; has "custom port is read" "PORT=2299" "$o"; hasnt "no unbound variable (setup)" "unbound" "$o"

echo "== versions stay inside the tested major"
TAGS="v3.4.1 v3.4.3 v3.4.2 v3.10.0-rc.1 v4.0.0 v4.0.1 v2.9.1"
fresh; o=$(FAKE_TAGS="$TAGS" run 'immich_latest_in_major 3'); [ "$o" = v3.4.3 ] && ok "newest v3 is v3.4.3" || bad "newest v3" "$o"
fresh; o=$(FAKE_TAGS="$TAGS" FAKE_API=down run 'immich_latest_in_major 3'); [ "$o" = v3.4.3 ] && ok "same answer without the API" || bad "git fallback" "$o"
fresh; o=$(FAKE_TAGS="v3.4.3 v3.4.10 v3.4.9" run 'immich_latest_in_major 3'); [ "$o" = v3.4.10 ] && ok "numeric order (3.4.10 > 3.4.9)" || bad "numeric order" "$o"
fresh; o=$(FAKE_TAGS="v3.4.3 v3.5.0" FAKE_RELEASES="v3.4.3" run 'immich_latest_in_major 3'); [ "$o" = v3.4.3 ] && ok "a tag without a release is skipped" || bad "tag without release" "$o"
fresh; o=$(FAKE_API=down FAKE_GIT=down run 'immich_install_version'); [ "$o" = v3.4.3 ] && ok "offline install falls back to the security floor" || bad "offline fallback" "$o"
fresh; o=$(FAKE_TAGS="v4.0.1" run 'immich_install_version'); [ "$o" = v3.4.3 ] && ok "fresh install never picks v4" || bad "fresh install" "$o"
fresh; printf '0|2\n0|v5.0.0\n' > "$TT/ans"
o=$(FAKE_VERSION=v3.4.3 FAKE_TAGS="$TAGS" run 'update_preupgrade_backup(){ echo REACHED; return 1; }; module_update; echo rc=$?'); hasnt "typed v5 is refused" "REACHED" "$o"; has "typed v5 returns failure" "rc=1" "$o"
fresh; printf '0|1\n' > "$TT/ans"
o=$(FAKE_VERSION=v3.3.5 FAKE_TAGS="$TAGS" run 'update_preupgrade_backup(){ echo REACHED; return 0; }; update_confirm(){ echo "TARGET=$2"; return 1; }; module_update'); has "recommended update goes to v3.4.3" "TARGET=v3.4.3" "$o"
fresh; o=$(FAKE_VERSION=v5.0.0 FAKE_TAGS="$TAGS" run 'module_update; echo rc=$?'); has "running v5: update declines" "rc=1" "$o"
fresh; sed -i 's/^IMMICH_VERSION=.*/IMMICH_VERSION=release/' "$TT/app/.env"; printf '0|2\n' > "$TT/ans"
o=$(FAKE_VERSION='<no value>' run 'setup_wizard; echo rc=$?'); has "reinstall with unknown version stops" "rc=1" "$o"; hasnt "reinstall with unknown version pulls nothing" "pull" "$(cat "$TT/docker.log")"

echo "== interrupted restore"
interrupted() { fresh; mv "$TT/app/postgres" "$TT/app/postgres.rollback-20261201-010101"; mkdir "$TT/app/postgres"
    mkdir -p "$TT/state/restore-rollback-20261201-010101"; cp "$TT/app/.env" "$TT/app/docker-compose.yml" "$TT/state/restore-rollback-20261201-010101/"; }
interrupted; o=$(run "$dash"); has "empty database after a cut is reported" "ĐỪNG tạo tài khoản mới" "$o"
interrupted; echo '1|' > "$TT/ans"; o=$(run 'module_repair; echo rc=$?'); hasnt "repair does not start containers on it" "up -d" "$(cat "$TT/docker.log")"
interrupted; o=$(FAKE_VERSION=v3.3.5 run 'module_update; echo rc=$?'); has "update refuses" "rc=1" "$o"; hasnt "update starts nothing" "up -d" "$(cat "$TT/docker.log")"
interrupted; echo '0|' > "$TT/ans"; o=$(run 'module_repair; echo rc=$?')
[ "$(cat "$TT/app/postgres/PG_VERSION" 2>/dev/null)" = 14 ] && ok "repair puts the old database back" || bad "old database not back" "$o"
[ -z "$(ls -d "$TT"/app/postgres.rollback-* 2>/dev/null)" ] && ok "no rollback copy left behind" || bad "rollback copy left"
o=$(run 'restore_interrupted; echo rc=$?'); has "state is clean afterwards" "rc=1" "$o"
fresh; mv "$TT/app/postgres" "$TT/app/postgres.rollback-X"; mkdir "$TT/app/postgres"; echo 14 > "$TT/app/postgres/PG_VERSION"; mkdir "$TT/rb"
o=$(run 'restore_mark "$TT/app/postgres" "$TT/app/postgres.rollback-X" "$TT/rb"; restore_interrupted; echo rc=$?'); has "half-loaded database is recognised by its marker" "rc=0" "$o"
fresh; o=$(run 'restore_mark "$TT/app/postgres" "$TT/app/postgres.rollback-Y" "$TT/rb"; restore_interrupted; echo rc=$?; state_get RESTORE_IN_PROGRESS'); has "marker clears itself when the database never moved" "rc=1" "$o"
cp "$(command -v bash)" "$T/sshd"
fresh; cat > "$TT/s.sh" <<X
source "$T/lib.sh"; dies_with_ssh; echo rc=\$?
X
o=$("$T/sshd" -c "bash '$TT/s.sh'; true" 2>&1); has "a session under sshd is recognised" "rc=0" "$o"
o=$(setsid -w bash "$TT/s.sh" 2>&1); 
grep -q sshd <<< "$(ps -o comm= -p $PPID)" || has "a local session is not" "rc=1" "$o"
fresh; mkdir -p "$TT/bk/sets/20261201-000000/config"; touch "$TT/bk/sets/20261201-000000/immich-db.sql.gz"; printf 'db=ok\n' > "$TT/bk/sets/20261201-000000/manifest"
for i in $(seq 10 30); do mkdir -p "$TT/bk/sets/202612$i-000000"; touch "$TT/bk/sets/202612$i-000000/immich-db.sql.gz"; echo db=failed > "$TT/bk/sets/202612$i-000000/manifest"; done
o=$(run 'restore_list_sets; echo "n=${#RS_ITEMS[@]}"'); has "good set behind 21 failed ones is offered" "n=2" "$o"

echo "== secrets and files"
id $TU >/dev/null 2>&1 || useradd -m $TU; H=$(getent passwd $TU | cut -d: -f6)
mkdir -p "$H/Desktop"; chown $TU: "$H/Desktop"; echo SECRET > "$T/rootfile"; chmod 600 "$T/rootfile"
fresh; sudo -u $TU ln -sfn "$T/rootfile" "$H/Desktop/evil.desktop"
o=$(SUDO_USER=$TU run 'make_desktop_link evil http://x n c')
[ "$(cat "$T/rootfile")" = SECRET ] && [ "$(stat -c %U%a "$T/rootfile")" = root600 ] && ok "shortcut cannot overwrite a root file via symlink" || bad "SYMLINK ATTACK WORKED" "$(stat -c %U%a "$T/rootfile")"
[ -f "$H/Desktop/evil.desktop" ] && [ ! -L "$H/Desktop/evil.desktop" ] && [ "$(stat -c %U "$H/Desktop/evil.desktop")" = $TU ] && ok "shortcut itself is created, owned by the user" || bad "shortcut not created" "$o"
fresh; printf 'KEYabcdefgh1234' > "$TT/state/api-key"; echo '0|' > "$TT/ans"
o=$(run 'get_api_key; echo "key=$API_KEY"'); has "saved key is used" "key=KEYabcdefgh1234" "$o"; hasnt "saved key never reaches a command line" "KEYabcdefgh1234" "$(cat "$TT/wt.log")"
o=$(printf '%s\n' 'user a.b@mail.example.com' 'host box.tail1234.ts.net' 'lan 192.168.1.20:2283 pub 203.0.113.9' 'ts 100.101.2.3' 'listen 127.0.0.1:2283 0.0.0.0:22' '{"password":"hunter2","apiKey": "zzz9"}' 'DB_PASSWORD=p4ss' 'v6 fd7a:115c:a1e0::1234:5678' 'image v3.4.3 time 12:34:56' > "$T/in"; fresh; run "redact_report < '$T/in'")
for x in mail.example tail1234 192.168.1.20 203.0.113.9 100.101.2.3 hunter2 zzz9 p4ss fd7a:115c; do hasnt "report hides $x" "$x" "$o"; done
for x in 127.0.0.1:2283 0.0.0.0:22 v3.4.3 12:34:56; do has "report keeps $x" "$x" "$o"; done
rm -rf "$H/Desktop"; userdel -r $TU >/dev/null 2>&1

# Extra case files share the helpers above (fresh, run, has, hasnt, ok, bad).
for f in "$HERE"/unit.d/*.sh; do [ -f "$f" ] && . "$f"; done
[ -n "${SKIP_MENUS:-}" ] && { echo; echo "passed: $PASS   failed: $FAIL"; [ "$FAIL" -eq 0 ]; exit; }

echo "== menus fit the window"
if command -v tmux >/dev/null && [ -x /usr/bin/whiptail ]; then
  for size in 80x24 100x30 140x50; do for st in up down; do
    fresh; printf 'UI_MODE=simple\n' >> "$TT/state/state"
    cat > "$TT/m.sh" <<X
export PATH="$HERE/stubs:\$PATH" FAKE_IMMICH=$st FAKE_VERSION=v3.3.5 LANG=C.UTF-8
source "$T/lib.sh"; whiptail(){ /usr/bin/whiptail "\$@"; }; APP_DIR="$TT/app"
menu_simple
X
    tmux -L "$SOCK" kill-server >/dev/null 2>&1; tmux -u -L "$SOCK" new-session -d -x ${size%x*} -y ${size#*x} "TT='$TT' bash '$TT/m.sh'" >/dev/null 2>&1 < /dev/null; sleep 2.5
    scr=$(tmux -L "$SOCK" capture-pane -p); tmux -L "$SOCK" kill-server 2>/dev/null
    [ -n "${SHOW:-}" ] && { echo "--- $size $st"; echo "$scr"; }
    if [ $st = down ]; then has "$size: the stopped state is visible" "Immich ĐÃ DỪNG" "$scr"; else has "$size: the security warning is visible" "bản vá bảo mật" "$scr"; fi
    has "$size: menu entries are visible" "Đưa ảnh" "$scr"; has "$size: buttons are visible" "<Ok>" "$scr"
  done; done
else echo "  skip (needs tmux and whiptail)"; fi

echo; echo "passed: $PASS   failed: $FAIL"; [ "$FAIL" -eq 0 ]
