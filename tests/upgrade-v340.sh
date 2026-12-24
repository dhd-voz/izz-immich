#!/usr/bin/env bash
# The exact road of one real machine: released v3.4.0 (with its one-line fix),
# Immich v3.3.5, then "Update Immich" to v3.4.3 through the REAL menus.
# Changes the machine: only for a throw-away VM such as a GitHub runner.
#   sudo IZZ_THROWAWAY_VM=1 tests/upgrade-v340.sh /path/to/patched-izz-immich.sh
set -uo pipefail
[ "${IZZ_THROWAWAY_VM:-}" = 1 ] && [ "$(id -u)" -eq 0 ] || { echo "needs root and IZZ_THROWAWAY_VM=1 (throw-away VM only)"; exit 2; }
export LANG=C.UTF-8 LC_ALL=C.UTF-8
HERE=$(cd "$(dirname "$0")" && pwd); SRC=$(realpath "${1:?script to test}")
[ -e /opt/immich-app ] && { echo "/opt/immich-app exists: refusing"; exit 2; }
OLD=v3.3.5; NEW=v3.4.3
W=$(mktemp -d); sed '$d' "$SRC" > "$W/lib.sh"; mkdir "$W/bin"; cp "$HERE/stubs/whiptail" "$W/bin/"
cp "$SRC" "$W/izz-immich.sh"
export WT_ANS="$W/ans" WT_LOG="$W/wt.log"; touch "$WT_ANS" "$WT_LOG"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "✔ ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "✘ FAIL $1"; }
is()  { if [ -n "$2" ] && [ "$2" = "$3" ]; then ok "$1 ($2)"; else bad "$1: got '$2', expected '$3'"; fi; }
summary() { echo; echo "passed: $PASS   failed: $FAIL"; }
gate() { [ "$FAIL" -eq 0 ] && return; echo "STOPPED EARLY after: $1"; summary; exit 1; }
sec() { echo; echo "== $1"; }

# Setup steps only (install, backup job, uploads) use the script's own
# functions with stubbed dialogs. The update itself uses the real menus below.
cat > "$W/pre.sh" <<X
export PATH="$W/bin:\$PATH"; source "$W/lib.sh"; clear(){ :; }; pause_return(){ :; }
mkdir -p "\$STATE_DIR"; chmod 700 "\$STATE_DIR"; WORK_DIR=\$(mktemp -d); platform_gate; scan_hardware
X
drive() { printf '%b' "$1" > "$WT_ANS"; { cat "$W/pre.sh"; echo "$2"; } > "$W/run.sh"
          timeout 1500 python3 "$HERE/ptyrun.py" "" bash "$W/run.sh" | tee "$W/out"; }

# The registry rate-limits shared runners now and then: fetch with retries.
pull_retry() { local i; for i in $(seq 8); do docker pull -q "$1" && return 0; sleep $((i*15)); done; return 1; }
sec "fetch images"
touch "$W/.env"   # the compose file names it as env_file
for v in $OLD $NEW; do
    curl -fsSL "https://github.com/immich-app/immich/releases/download/$v/docker-compose.yml" -o "$W/compose-$v.yml" || bad "compose $v"
    for img in $(cd "$W" && IMMICH_VERSION=$v UPLOAD_LOCATION=/tmp/u DB_DATA_LOCATION=/tmp/d DB_PASSWORD=x DB_USERNAME=postgres DB_DATABASE_NAME=immich \
                 docker compose -f "compose-$v.yml" config --images 2>/dev/null); do
        pull_retry "$img" || bad "pull $img"
    done
done
pull_retry "$(sed -n 's/^IMMICH_CLI_IMAGE="\(.*\)"/\1/p' "$SRC")" || bad "pull immich-cli"
docker image inspect "ghcr.io/immich-app/immich-server:$OLD" "ghcr.io/immich-app/immich-server:$NEW" >/dev/null 2>&1 || bad "server images missing"
gate "images"

sec "install Immich $OLD with v3.4.0"
# v3.4.0 installs "latest": point its two downloads at the old release.
cat > "$W/old.sh" <<X
curl(){ local a=() x o="" p=""; for x in "\$@"; do [ "\$p" = -o ] && o="\$x"; p="\$x"; a+=("\${x/releases\/latest\/download/releases\/download\/$OLD}"); done
        command curl "\${a[@]}" || return
        case "\${a[*]}" in *example.env*) sed -i 's/^IMMICH_VERSION=.*/IMMICH_VERSION=$OLD/' "\$o";; esac; }
X
drive '0|1\n0|\n' "source '$W/old.sh'; setup_wizard"
B=http://127.0.0.1:2283/api; J='Content-Type: application/json'
ping_wait() { local i; for i in $(seq 90); do curl -sf "$B/server/ping" 2>/dev/null | grep -q pong && return 0; sleep 2; done; return 1; }
version() { curl -sf "$B/server/version" | python3 -c 'import json,sys;d=json.load(sys.stdin);print("v%d.%d.%d"%(d["major"],d["minor"],d["patch"]))'; }
ping_wait || bad "Immich does not answer"
is "installed version (API)" "$(version)" "$OLD"
gate "install"

sec "account, photos, backup on a second disk"
curl -sf "$B/auth/admin-sign-up" -H "$J" -d '{"email":"t@example.com","password":"Test-1234","name":"t"}' >/dev/null || bad "admin sign-up"
TOK=$(curl -sf "$B/auth/login" -H "$J" -d '{"email":"t@example.com","password":"Test-1234"}' | python3 -c 'import json,sys;print(json.load(sys.stdin)["accessToken"])')
KEY=$(curl -sf "$B/api-keys" -H "$J" -H "Authorization: Bearer $TOK" -d '{"name":"t","permissions":["all"]}' | python3 -c 'import json,sys;print(json.load(sys.stdin)["secret"])')
[ -n "$KEY" ] && ok "api key" || bad "api key"; gate "account"
mk() { mkdir -p "$W/$1"; local i; for i in $(seq 1 "$2"); do convert -size 640x480 plasma:fractal "$W/$1/$1-$i.jpg"; done; }
upload() { drive "" "API_KEY='$KEY'; cli_upload_unlocked '$W/$1' 2283 '$W/up.txt'; echo RC=\$?"; grep -q RC=0 "$W/out" || bad "upload $1"; }
total() { curl -sf "$B/assets/statistics" -H "x-api-key: $KEY" | python3 -c 'import json,sys;print(json.load(sys.stdin)["total"])'; }
# sha256 of every original as the server hands it back
originals() { local id; for id in $(curl -sf "$B/search/metadata" -H "x-api-key: $KEY" -H "$J" -d '{"size":1000}' | python3 -c 'import json,sys;[print(a["id"]) for a in json.load(sys.stdin)["assets"]["items"]]'); do
                  curl -sf "$B/assets/$id/original" -H "x-api-key: $KEY" | sha256sum | cut -d' ' -f1; done | sort; }
sums() { (cd "$W" && find "$@" -name '*.jpg' -exec sha256sum {} + | cut -d' ' -f1 | sort); }
mk first 12; upload first
is "photos uploaded" "$(total)" 12
truncate -s 40G "$W/bk.img"; mkfs.ext4 -q "$W/bk.img"; mkdir -p /mnt/immich-backup; mount -o loop "$W/bk.img" /mnt/immich-backup || bad "mount"
U=$(findmnt -no UUID /mnt/immich-backup)
drive "" "state_set BACKUP_UUID $U; write_backup_script /opt/immich-app $U && backup_install_units && systemctl daemon-reload && systemctl enable --now izz-immich-backup.timer; echo RC=\$?"
grep -q RC=0 "$W/out" || bad "backup setup"
# A backup that really works, before item 8 is touched
drive "" 'backup_run_now; echo RC=$?'; grep -q RC=0 "$W/out" && ok "a backup runs completely" || bad "backup run"
FIRST_SET=$(ls -1d /mnt/immich-backup/sets/*/ 2>/dev/null | sort | tail -1); FIRST_SET=${FIRST_SET%/}
[ -s "$FIRST_SET/immich-db.sql.gz" ] && grep -q '^db=ok' "$FIRST_SET/manifest" && grep -q '^library=ok' "$FIRST_SET/manifest" \
    && grep -q '^config=ok' "$FIRST_SET/manifest" && ok "backup set is complete: $(basename "$FIRST_SET")" || bad "no complete backup set"
df -BG --output=size,avail /mnt/immich-backup /
free=$(df -BG --output=avail /mnt/immich-backup | tail -1 | tr -dc '0-9')
[ "${free:-0}" -ge 20 ] && ok "backup disk has ${free}GB free" || bad "backup disk has only ${free}GB free"
# What a person has already answered on a machine in daily use
drive "" 'state_set LANG_UI vi; state_set ACCEPTED_TERMS "$TERMS_VERSION"; state_set QR_DECLINED 1'
gate "photos and backup"

sec "Update Immich through the real menus"
T0=$(date +%s)
tmux -u new-session -d -s izz -x 160 -y 50 "env LANG=C.UTF-8 LC_ALL=C.UTF-8 TERM=xterm bash '$W/izz-immich.sh'; echo EXITED=\$?; sleep 3600" || bad "tmux"
tmux pipe-pane -t izz -o "cat >> '$W/pane.raw'"
screen() { tmux capture-pane -p -t izz; }
key() { sleep 1; tmux send-keys -t izz "$@"; }
# await <seconds> <fixed text>: wait until the screen shows it
await() { local i; for i in $(seq "$1"); do screen | grep -qF -- "$2" && { echo "--- screen: $2"; screen | grep -v '^[[:space:]]*$'; return 0; }; sleep 1; done
          bad "screen never showed: $2"; screen; return 1; }
downs() { local i; for i in $(seq "$1"); do tmux send-keys -t izz Down; sleep 0.2; done; }
menus() {
    await 120 "Chuyển sang chế độ nâng cao" || return
    sleep 1; downs 6; key Enter
    await 30 "Bạn chắc chắn?" || return
    key Enter                      # Yes is the focused button
    await 60 "VIỆC THƯỜNG NGÀY" || return
    sleep 1; downs 9; key Enter
    await 90 "Đang chạy: $OLD" || return
    sleep 1; downs 1; key Enter
    await 30 "Nhập ví dụ" || return
    key -l "$NEW"; key Enter
    await 600 "muốn tiếp tục" || return
    key Enter
    await 30 "Gõ chính xác phiên bản" || return
    key -l "$NEW"; key Enter
    local i
    for i in $(seq 900); do screen | grep -qE "THÀNH CÔNG|CHƯA ĐƯỢC XÁC|thất bại|HUỶ" && break; sleep 1; done
    await 1 "CẬP NHẬT IMMICH THÀNH CÔNG" || return
    key Enter
    await 30 "quay lại menu" || return
    key Enter
    await 90 "VIỆC THƯỜNG NGÀY" || return
    key Escape
    await 30 "EXITED=0" || return
    ok "the menus led through the whole update"
}
menus
tmux kill-session -t izz
gate "the update dialogs"

sec "what is true after the update"
ping_wait || bad "Immich does not answer"
is "version (API)" "$(version)" "$NEW"
is "version (container label)" "$(docker inspect immich_server --format '{{index .Config.Labels "org.opencontainers.image.version"}}')" "$NEW"
is "photos" "$(total)" 12
is "originals download identical" "$(originals)" "$(sums first)"
is ".env is pinned" "$(grep -m1 ^IMMICH_VERSION= /opt/immich-app/.env)" "IMMICH_VERSION=$NEW"
st() { grep -m1 "^$1=" /var/lib/izz-immich/state | cut -d= -f2-; }
[ -s /var/lib/izz-immich/state ] && [ -z "$(st UPDATE_IN_PROGRESS)" ] && ok "UPDATE_IN_PROGRESS is empty" || bad "UPDATE_IN_PROGRESS='$(st UPDATE_IN_PROGRESS)'"
is "recorded update" "$(st LAST_UPDATE_TO)" "$NEW"
SET=$(st LAST_UPDATE_BACKUP_SET); echo "pre-update backup set: $SET"
[ "$SET" != "$FIRST_SET" ] && ok "the update made its own backup" || bad "the update reused the earlier set"
m() { grep -m1 "^$1=" "$SET/manifest" | cut -d= -f2-; }
is "backup set: version before the update" "$(m immich_version)" "$OLD"
is "backup set: database" "$(m db)" ok; is "backup set: library" "$(m library)" ok; is "backup set: config" "$(m config)" ok
gzip -t "$SET/immich-db.sql.gz" && ok "backup set: dump is readable" || bad "dump"
[ "$(stat -c %Y "$SET/immich-db.sql.gz")" -ge "$T0" ] && ok "backup set was taken by this update" || bad "backup set is older than the update"
curl -sf "$B/auth/login" -H "$J" -d '{"email":"t@example.com","password":"Test-1234"}' >/dev/null && ok "old password still works" || bad "login"
mk second 3; upload second
is "photos after a new upload" "$(total)" 15
is "all originals identical" "$(originals)" "$(sums first second)"
summary; [ "$FAIL" -eq 0 ]
