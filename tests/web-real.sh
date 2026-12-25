#!/usr/bin/env bash
# The control panel on a real machine: real systemd, Docker, Immich and Chromium.
# Changes the machine: only for a throw-away VM such as a GitHub runner.
#   sudo IZZ_THROWAWAY_VM=1 tests/web-real.sh <folder for screenshots>
# Tests the ONE file made by build/build.sh. The browser runs as the ordinary
# user behind sudo, who needs python3 with playwright and its Chromium.
set -uo pipefail
[ "${IZZ_THROWAWAY_VM:-}" = 1 ] && [ "$(id -u)" -eq 0 ] || { echo "needs root and IZZ_THROWAWAY_VM=1 (throw-away VM only)"; exit 2; }
HERE=$(cd "$(dirname "$0")" && pwd); SHOTS="${1:-}"
[ -e /opt/immich-app ] && { echo "/opt/immich-app exists: refusing"; exit 2; }
BU="${SUDO_USER:?run it with sudo}"; [ "$BU" != root ] || { echo "the browser needs an ordinary user"; exit 2; }
W=$(mktemp -d); chmod 755 "$W"
"$HERE/../build/build.sh" --out "$W/dist" || exit 2
SRC="$W/dist/izz-immich.sh"; TOOL=/usr/local/bin/izz-immich
cp "$SRC" "$W/release.sh"
# GitHub's own agent runs from /tmp, which the tool rightly calls suspicious. The
# test first proves that refusal with the real file (section "web install"), and
# then goes on with a copy that knows this one program. Nothing else differs.
sed -i 's#^            /tmp/\*|/var/tmp/\*|/dev/shm/\*) sec_crit#            /tmp/provjobd*) ;;  \# test copy\n&#' "$SRC"
[ "$(diff "$W/release.sh" "$SRC" | grep -c '^[<>]')" = 1 ] || { echo "the test copy is not what it should be"; exit 2; }
export TERM=xterm
sed '$d' "$SRC" > "$W/lib.sh"; mkdir "$W/bin"; cp "$HERE/stubs/whiptail" "$W/bin/"
export WT_ANS="$W/ans" WT_LOG="$W/wt.log"; touch "$WT_ANS" "$WT_LOG"
OLD=v3.3.5; PIN=402718; PORT=8686; RUN=/run/izz-immich; JOBS=/var/lib/izz-immich-jobs
PASS=0; FAIL=0; FAILED=()
ok()  { PASS=$((PASS+1)); echo "✔ ok   $1"; }
bad() { FAIL=$((FAIL+1)); FAILED+=("$1"); echo "✘ FAIL $1"; [ -z "${2:-}" ] || printf '%s\n' "$2" | cut -c1-3000 | sed 's/^/       /'; }
is()  { if [ -n "$2" ] && [ "$2" = "$3" ]; then ok "$1 ($2)"; else bad "$1: got '$2', expected '$3'"; fi; }
yes() { local n="$1"; shift; if "$@"; then ok "$n"; else bad "$n"; fi; }
no()  { local n="$1"; shift; if "$@"; then bad "$n"; else ok "$n"; fi; }
sec() { FS=$FAIL; echo; echo "::group::$1"; }; end() { echo "::endgroup::"; }
summary() { local f; echo; for f in "${FAILED[@]+"${FAILED[@]}"}"; do echo "::error title=web-real::${f:0:300}"; echo "FAILED: ${f:0:300}"; done
            echo "::notice title=web-real::passed $PASS, failed $FAIL"; echo "passed: $PASS   failed: $FAIL"; }
gate() { [ "$FAIL" -eq "$FS" ] && return; echo "::endgroup::"; echo "STOPPED EARLY after: $1"; summary; exit 1; }

# ---- the terminal of the server, as in tests/real.sh ----------------------------
cat > "$W/pre.sh" <<X
export PATH="$W/bin:\$PATH"; source "$W/lib.sh"; clear(){ :; }; pause_return(){ :; }
mkdir -p "\$STATE_DIR"; chmod 700 "\$STATE_DIR"; WORK_DIR=\$(mktemp -d); platform_gate; scan_hardware
X
drive() { : > "$WT_LOG"; printf '%b' "$2" > "$WT_ANS"; { cat "$W/pre.sh"; echo "$3"; } > "$W/run.sh"
          timeout 1500 python3 "$HERE/ptyrun.py" "$1" bash "$W/run.sh" | tee "$W/out"; return "${PIPESTATUS[0]}"; }
q() { { cat "$W/pre.sh"; echo "$1"; } > "$W/q.sh"; python3 "$HERE/ptyrun.py" "" bash "$W/q.sh" 2>&1 | tr -d '\r' | tail -"${2:-1}"; }
count() { q 'asset_count "$(svc_cid database immich_postgres)" postgres immich'; }
ver()   { q 'get_running_version'; }
# web <command...>: the real command on a real terminal; every question gets the answer of the owner.
ANSWERS='[["Choose language \\[[12]\\]: $", "1"], ["dongy.*: $", "dongy"], ["Gõ .cai. để cài.*: $", "cai"], ["Gõ .nho.*: $", "nho"], ["Mã PIN mới.*: $", "'$PIN'"], ["Gõ lại: $", "'$PIN'"], ["Gõ .go. .*: $", "go"], ["Gõ .giu.*: $", ""]]'
web() { local t="$TOOL"; [ -x "$t" ] && [ "$1" != install ] || t="$SRC"
        python3 "$HERE/ptyexpect.py" 600 "$ANSWERS" bash "$t" web "$@" 2>&1 | tr -d '\r' | tee "$W/web.out"; return "${PIPESTATUS[0]}"; }
code() { sed -nE 's/^ +(([A-Z2-7]{5} ){4}[A-Z2-7]{6})$/\1/p' "$W/web.out" | tail -1; }

# ---- the browser of the owner ----------------------------------------------------
PROFILE=$(sudo -u "$BU" mktemp -d); [ -z "$SHOTS" ] || { mkdir -p "$SHOTS"; chown "$BU" "$SHOTS"; }
page() { sudo -u "$BU" -H timeout 1800 "${WEB_PYTHON_PW:-python3}" "$HERE/web-real.py" "$PROFILE" "$@" ${SHOTS:+--shots "$SHOTS"} > "$W/page.json" 2> "$W/page.err"; local rc=$?
         [ -s "$W/page.json" ] || { echo '{}' > "$W/page.json"; tail -5 "$W/page.err"; }; return $rc; }
# get <python expression on d>: from the last answer of page
get() { python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); v=eval(sys.argv[2]); print("yes" if v is True else "no" if v is False else "null" if v is None else v)' "$W/page.json" "$1" 2>/dev/null; }
show() { python3 -I -m json.tool --no-ensure-ascii "$W/page.json" | cut -c1-600 | head -"${1:-60}"; }
quiet_page() { is "$1: no script or policy faults on the page" "$(get 'len(d["page_faults"])')" 0; }
# act <name> <expected state> <do arguments...>
act() { local n="$1" want="$2"; shift 2; page do "$@"; is "$n: result on the page" "$(get 'd["state"]')" "$want"; [ "$(get 'd["state"]')" = "$want" ] || show 80
        [ "$want" != succeeded ] || is "$n: every step was checked" "$(get 'all(s=="ok" for _,s in d["steps"]) and len(d["steps"])>1')" yes; }
# wait_status <seconds> <name> <expression>: until the page shows it
wait_status() { local t; t=$(( $(date +%s) + $1 ))
    while :; do page status; [ "$(get "$3")" = yes ] && { ok "$2"; return 0; }; [ "$(date +%s)" -lt "$t" ] || break; sleep 8; done
    bad "$2" "$(get '[d.get("error"), d.get("overall"), d.get("immich"), d.get("backup"), [(i["code"], i["evidence"]) for i in d.get("issues",[])]]')"; return 1; }
has_issue() { echo "any(i['code']=='$1' for i in d['issues'])"; }
UNKNOWNS='[i["code"] for i in d["issues"] if i["code"].endswith("_UNKNOWN")]'

B=http://127.0.0.1:2283/api; J='Content-Type: application/json'
ping_wait() { local i; for i in $(seq 90); do curl -sf "$B/server/ping" 2>/dev/null | grep -q pong && return 0; sleep 2; done; return 1; }
pull_retry() { local i; for i in $(seq 8); do docker pull -q "$1" && return 0; sleep $((i*15)); done; return 1; }
# After a failed section by hand, or every later section would fail as well.
rescue() { [ "$FAIL" -eq "$FS" ] && return; systemctl start docker; mountpoint -q /mnt/immich-backup || mount "$LOOP" /mnt/immich-backup; (cd /opt/immich-app && docker compose up -d --pull never) >/dev/null 2>&1; }
pid_of() { systemctl show -p MainPID --value "$1"; }
listeners() { ss -Htlnp "sport = :$PORT" | awk '{print $4}' | sort -u | paste -sd' '; }

sec "images first: the registry limits shared runners"
NEW=$(q 'immich_latest_in_major 3'); [[ "$NEW" =~ ^v3\.[0-9]+\.[0-9]+$ ]] && ok "newest v3: $NEW" || bad "newest v3: $NEW"
touch "$W/.env"
for v in $OLD $NEW; do
    curl -fsSL --retry 5 "https://github.com/immich-app/immich/releases/download/$v/docker-compose.yml" -o "$W/compose-$v.yml" || bad "compose $v"
    for img in $(cd "$W" && IMMICH_VERSION=$v UPLOAD_LOCATION=/tmp/u DB_DATA_LOCATION=/tmp/d DB_PASSWORD=x DB_USERNAME=postgres DB_DATABASE_NAME=immich \
                 docker compose -f "compose-$v.yml" config --images 2>/dev/null); do pull_retry "$img" || bad "pull $img"; done
done
pull_retry "$(sed -n 's/^IMMICH_CLI_IMAGE="\(.*\)"/\1/p' "$SRC")" || bad "pull immich-cli"
gate "images"; end

sec "Immich $OLD with an account and photos"
drive "" '0|1\n0|\n' "immich_install_version(){ printf $OLD; }; setup_wizard" > "$W/setup.log" || tail -30 "$W/setup.log"
is "installed version" "$(ver)" "$OLD"; yes "Immich answers" ping_wait
gate "installation"
curl -sf "$B/auth/admin-sign-up" -H "$J" -d '{"email":"t@example.com","password":"Test-1234","name":"t"}' >/dev/null || bad "admin sign-up"
TOK=$(curl -sf "$B/auth/login" -H "$J" -d '{"email":"t@example.com","password":"Test-1234"}' | python3 -c 'import json,sys;print(json.load(sys.stdin)["accessToken"])')
KEY=$(curl -sf "$B/api-keys" -H "$J" -H "Authorization: Bearer $TOK" -d '{"name":"t","permissions":["all"]}' | python3 -c 'import json,sys;print(json.load(sys.stdin)["secret"])')
mkdir "$W/pics"; for i in $(seq 12); do convert -size 1600x1200 plasma:fractal -seed "$i" "$W/pics/$i.jpg"; done
drive "" "" "API_KEY='$KEY'; cli_upload_unlocked '$W/pics' 2283 '$W/up.txt'" >/dev/null; is "photos" "$(count)" 12
gate "account and photos"; end

sec "backup on a second disk"
truncate -s 60G "$W/bk.img"; mkfs.ext4 -q "$W/bk.img"; mkdir -p /mnt/immich-backup; LOOP=$(losetup -f --show "$W/bk.img"); udevadm settle; mount "$LOOP" /mnt/immich-backup   # not "-o loop": the disk must stay when it is unmounted
U=$(findmnt -no UUID /mnt/immich-backup)
drive "" "" "state_set BACKUP_UUID $U; write_backup_script /opt/immich-app $U && backup_install_units && systemctl daemon-reload && systemctl enable --now izz-immich-backup.timer; backup_run_now; echo RC=\$?" > "$W/bk.log"
grep -q 'RC=0' "$W/bk.log" && ok "first backup" || bad "first backup" "$(tail -20 "$W/bk.log")"
gate "backup"; end

sec "web install"
no "status before the installation is not a success" web status
if pgrep -f /tmp/provjobd >/dev/null; then
    (SRC="$W/release.sh"; web install); is "a program in /tmp: the released file refuses" "$?" 1
    grep -q provjobd "$W/web.out" && ok "and names it" || bad "refused for another reason"; no "and left nothing behind" test -e /opt/izz-immich
fi
web install; is "web install ends well" "$?" 0
CODE=$(code); [ -n "$CODE" ] && ok "a pairing code is printed" || bad "no pairing code"
yes "the PIN was stored" test -s /var/lib/izz-immich/pin; is "only root reads the PIN" "$(stat -c %U%a /var/lib/izz-immich/pin)" root600
grep -rqF "$PIN" /var/log/izz-immich.log && bad "the PIN is in the log" || ok "the PIN is not in the log"
grep -qF "$(tr -d ' ' <<< "$CODE")" /var/log/izz-immich.log && bad "the code is in the log" || ok "the code is not in the log"
web status; is "web status after the installation" "$?" 0
gate "web install"; end

sec "units and rights"
for u in izz-immich-web.socket izz-immich-web izz-immich-helper izz-immich-collector; do is "$u" "$(systemctl is-active "$u") $(systemctl is-enabled "$u")" "active enabled"; done
is "listens on loopback only" "$(listeners)" "127.0.0.1:$PORT"
WP=$(pid_of izz-immich-web); WU=$(id -u izz-web)
is "the page runs as izz-web, all four ids" "$(awk '/^Uid:/{print $2,$3,$4,$5}' "/proc/$WP/status")" "$WU $WU $WU $WU"
is "the page has no capabilities" "$(awk '/^CapEff|^CapBnd/{print $2}' "/proc/$WP/status" | sort -u)" 0000000000000000
is "izz-web owns nothing of Immich" "$(find /opt/immich-app -maxdepth 2 \( -uid "$WU" -o -gid "$(id -g izz-web)" \) | wc -l)" 0
is "groups of izz-web" "$(id -nG izz-web)" izz-web
IP=$(hostname -I | awk '{print $1}'); no "not reachable at $IP" curl -s --max-time 5 -o /dev/null "http://$IP:$PORT/"
no "izz-web cannot read the PIN" sudo -u izz-web cat /var/lib/izz-immich/pin
no "izz-web cannot use docker" sudo -u izz-web docker ps
H=$(sudo -u "$BU" python3 -c 'import socket;s=socket.socket(socket.AF_UNIX);s.connect("/run/izz-immich/helper.sock")' 2>&1); grep -q PermissionError <<< "$H" && ok "an ordinary user cannot reach the helper" || bad "helper.sock is open" "$H"
H=$(python3 -c 'import socket;s=socket.socket(socket.AF_UNIX);s.connect("/run/izz-immich/helper.sock");s.sendall(b"{\"op\":\"pin.status\"}\n");print(s.recv(999).decode())' 2>&1); grep -q FORBIDDEN <<< "$H" && ok "the helper answers only izz-web" || bad "the helper answered root" "$H"
is "without pairing there is no status" "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/api/status")" 401
is "another host name is refused" "$(curl -s -o /dev/null -w '%{http_code}' -H 'Host: evil.example' "http://127.0.0.1:$PORT/")" 421
V=$(systemd-analyze verify /etc/systemd/system/izz-immich-*.{service,socket,timer} 2>&1 | grep -i 'izz-immich'); [ -z "$V" ] && ok "systemd has nothing to say about the units" || bad "systemd-analyze verify" "$V"
end

sec "pairing with a real browser"
page pair AAAAABBBBBCCCCCDDDDDEEEEEE "x"; is "a wrong code does not pair" "$(get 'd["session"]["paired"]')" no; [ -n "$(get 'd["error"]')" ] && ok "and the page says so" || bad "no message for a wrong code"
page pair "$CODE" "Máy thử"; is "paired" "$(get 'd["session"]["paired"]')" yes; is "the page knows the PIN" "$(get 'd["session"]["pin_set"]')" yes
is "the key cannot be exported" "$(get 'd["exportable"]')" no; is "scripts do not see the cookie" "$(get 'd["cookie_seen_by_scripts"]')" no
quiet_page "pairing"; [ "$(get 'd["session"]["paired"]')" = yes ] || show
page session; is "a new browser window is still paired" "$(get 'd["session"]["paired"]')" yes
OTHER=$(sudo -u "$BU" mktemp -d); (PROFILE=$OTHER; page pair "$CODE" "y"); is "the code works only once" "$(get 'd["session"]["paired"]')" no
gate "pairing"; end

sec "the page says what is true"
page do immich.start --seconds 200 >/dev/null; is "start on a healthy Immich only checks" "$(get 'd["state"]')" succeeded
is "smartmontools came with the page" "$(command -v smartctl > /dev/null && echo yes)" yes
wait_status 150 "every disk inside has a state, the health may be unknown here" "len(d['drives']) >= 1 and all(x['state'] in ('ok','warn','bad') and x['health'] in ('ok','warn','bad',None) for x in d['drives'])"; echo "disks: $(get 'd["drives"]')"
wait_status 420 "newest version was looked up" "[u for u in d['updates'] if u['id']=='immich'][0]['checked']"
wait_status 420 "nothing is unknown except the untested backup" "set($UNKNOWNS) <= {'BACKUP_CORRUPT_UNKNOWN'}"; show 400 > "$W/status.txt"
page status
is "version" "$(get 'd["immich"]["version"]')" "$OLD"; is "photos" "$(get 'd["immich"]["assets"]')" "$(count)"; is "port" "$(get 'd["immich"]["port"]')" 2283
is "services" "$(get '"%s/%s" % (d["immich"]["running"], d["immich"]["required"])')" "$(cd /opt/immich-app && docker compose ps --status running -q | wc -l)/$(cd /opt/immich-app && docker compose config --services | wc -l)"
is "administrator exists" "$(get 'd["immich"]["admin_exists"]')" yes; is "tool version" "$(get 'd["tool_version"]')" "$(bash "$SRC" --version)"
is "offered update" "$(get '[(u["available"],u["action"]) for u in d["updates"] if u["id"]=="immich"][0]')" "('$NEW', 'immich.update')"
is "missing security fix is reported" "$(get "$(has_issue UPDATE_SECURITY)")" yes
F=$(df -BG --output=avail / | tail -1 | tr -dc 0-9); G=$(get 'd["metrics"]["disk_free_gb"]'); [ -n "$G" ] && [ $((F-G)) -le 1 ] && [ $((G-F)) -le 1 ] && ok "free space ($G GB)" || bad "free space: page $G, df $F"
is "memory" "$(get 'abs(d["metrics"]["ram_total_gb"] - int(open("/proc/meminfo").readline().split()[1])/1048576) < 0.2')" yes
is "backup on, one good set" "$(get '(d["backup"]["enabled"], [s["state"] for s in d["backup"]["sets"]])')" "(True, ['ok'])"
is "last backup" "$(get 'd["backup"]["last_ok_at"]')" "$(sed -n 's/^time=//p' /mnt/immich-backup/.izz-last-status)"
is "next backup" "$(get 'd["backup"]["next_at"]')" "$(date -d "$(systemctl show -p NextElapseUSecRealtime --value izz-immich-backup.timer)" +%s)"
is "cores" "$(get 'd["host"]["cpus"]')" "$(nproc)"; is "overall is a judgement, not unknown" "$(get 'd["overall"] in ("ok","warn")')" yes
quiet_page "status"; echo "issues: $(get '[i["code"] for i in d["issues"]]')"
page api GET "/api/history?days=30"; is "history is readable" "$(get 'd["body"]["readable"] and len(d["body"]["cpu"])>0')" yes; is "history knows tonight's backup" "$(get '[n["state"] for n in d["body"]["nights"]][-1]')" ok
end

sec "backup, verification and restore test from the page"
act "backup now" succeeded backup.run --view backup; is "a second set on the disk" "$(ls /mnt/immich-backup/sets | wc -l)" 2
act "verify the backup" succeeded backup.verify --view backup
act "restore test" succeeded backup.restoretest --view backup; grep -qx result=ok /mnt/immich-backup/.izz-restoretest && ok "the backup job confirms the test" || bad "no result on the disk"
is "no throw-away database is left" "$(docker ps -a --format '{{.Names}}' | grep -c restoretest)" 0
wait_status 420 "now nothing is unknown" "$UNKNOWNS == []"
is "times of both tests are shown" "$(get 'd["backup"]["last_verify_at"] > 0 and d["backup"]["last_restoretest_at"] > 0')" yes
page api GET /api/activity; is "the log names the device" "$(get 'd["body"]["items"][0]["device"], d["body"]["items"][0]["state"]')" "('Máy thử', 'succeeded')"
end

sec "Immich stopped, then the button"
(cd /opt/immich-app && docker compose stop) >/dev/null 2>&1; no "Immich is really stopped" curl -sf "$B/server/ping"
wait_status 150 "the page says that Immich is stopped" "$(has_issue IMMICH_DOWN) and d['overall']=='bad' and d['immich']['running']==0"
act "start Immich" succeeded immich.start --issue IMMICH_DOWN; rescue; yes "Immich answers" ping_wait; is "same version" "$(ver)" "$OLD"; is "same photos" "$(count)" 12
wait_status 150 "the problem is gone from the page" "not $(has_issue IMMICH_DOWN) and d['overall'] in ('ok','warn')"; end

sec "Docker stopped, then the button"
systemctl stop docker.socket docker; no "Docker is really stopped" docker info
wait_status 150 "the page names Docker as the cause" "$(has_issue DOCKER_DOWN) and all('DOCKER_DOWN' in i['blocked_by'] for i in d['issues'] if i['code']=='IMMICH_DOWN')"
act "start Docker" succeeded docker.start --issue DOCKER_DOWN; rescue; yes "Docker answers" docker info; yes "Immich is back" ping_wait; is "same photos after Docker" "$(count)" 12
wait_status 200 "nothing is broken or unknown afterwards" "not $(has_issue DOCKER_DOWN) and not $(has_issue IMMICH_DOWN) and $UNKNOWNS == []"; end

sec "backup disk disappears"
umount /mnt/immich-backup; wait_status 150 "the page misses the backup disk" "$(has_issue BACKUP_DISK_OFFLINE)"
page do backup.run; grep -q 'Ổ sao lưu' <<< "$(get 'd["refused"]')" && ok "a backup without its disk is refused, with the reason" || bad "a backup without its disk" "$(show)"
is "nothing was written to the empty folder" "$(ls -A /mnt/immich-backup | wc -l)" 0
act "mount the backup disk" succeeded backup.mount --issue BACKUP_DISK_OFFLINE; rescue; is "the right disk is back" "$(findmnt -no UUID /mnt/immich-backup)" "$U"
end

sec "services restart in the middle of a job"
page do backup.restoretest --no-wait; ID=$(get 'd["id"]'); [[ "$ID" =~ ^[0-9a-f]{16}$ ]] && ok "job started" || bad "no job" "$(show)"
systemctl restart izz-immich-helper izz-immich-collector izz-immich-web; is "the services restarted" "$?" 0
is "in the middle of the job" "$(systemctl is-active "izz-immich-job@$ID")" active
page watch --seconds 300; is "the page finds the job again" "$(get 'd["id"]')" "$ID"; is "and its verified end" "$(get 'd["state"]')" succeeded

page do backup.restoretest --no-wait; ID=$(get 'd["id"]')
page do immich.start; R=$(get 'd["refused"]'); [ -n "$R" ] && ok "a second job is refused" || { bad "two jobs at once?" "$(show)"; }
no "web install waits for the job" web install
P=$(pid_of "izz-immich-job@$ID"); [[ "$P" =~ ^[0-9]+$ ]] && [ "$P" -gt 1 ] && kill -9 "$P" || bad "the job had already ended"; sleep 4
is "a killed job is not running and not a success" "$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["state"])' "$JOBS/$ID/job.json")" interrupted
is "nothing of it is left" "$(systemctl is-active "izz-immich-job@$ID")" inactive
page watch --seconds 60; is "the page shows the interruption" "$(get 'd["state"]')" interrupted
act "the next restore test cleans up and works" succeeded backup.restoretest --view backup; is "no throw-away database is left" "$(docker ps -a --format '{{.Names}}' | grep -c restoretest)" 0
act "the next backup works" succeeded backup.run --view backup; end

sec "the port stays ours while the page is killed"
cat > "$W/thief.py" <<'X'
import socket, sys, time
end, got = time.time() + float(sys.argv[1]), 0
while time.time() < end:
    s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    try: s.bind(("127.0.0.1", 8686)); s.listen(); got += 1
    except OSError: pass
    s.close(); time.sleep(0.002)
print(got)
X
chmod 644 "$W/thief.py"; sudo -u "$BU" python3 "$W/thief.py" 25 > "$W/thief" & T=$!
for i in 1 2 3 4; do P=$(pid_of izz-immich-web); [ "$P" -gt 1 ] && kill -9 "$P"; curl -s --max-time 20 -o /dev/null -w '%{http_code}\n' "http://127.0.0.1:$PORT/" >> "$W/asked"; sleep 1; done
wait "$T"; is "no other program got the port" "$(cat "$W/thief")" 0; is "visitors only waited" "$(sort -u "$W/asked")" 200
is "still loopback" "$(listeners)" "127.0.0.1:$PORT"; page session; is "still paired after four crashes" "$(get 'd["session"]["paired"]')" yes; end

sec "update $OLD -> $NEW from the page"
page do immich.update --view update --pin 111222 --args "{\"version\":\"$NEW\"}"; grep -q 'PIN' <<< "$(get 'd["refused"]')" && ok "a wrong PIN is refused" || bad "wrong PIN" "$(show)"
is "nothing changed" "$(ver)" "$OLD"
act "update" succeeded immich.update --view update --pin "$PIN"; echo "$(get 'd["plan"]')"
is "running version" "$(ver)" "$NEW"; is "photos after the update" "$(count)" 12; yes "Immich answers" ping_wait
is "a backup of the old version exists" "$(grep -l "immich_version=$OLD" /mnt/immich-backup/sets/*/manifest | wc -l | awk '{print ($1>0)?"yes":"no"}')" yes
wait_status 420 "the page shows the new version and no missing fix" "d['immich']['version']=='$NEW' and not $(has_issue UPDATE_SECURITY) and $UNKNOWNS == []"
page api POST /api/plan '{"action":"immich.update","args":{"version":"'$OLD'"}}'; is "no way back through the page" "$(get 'd["status"] >= 400')" yes
end

sec "system disk nearly full"
KEEP=4; A=$(df -BG --output=avail / | tail -1 | tr -dc 0-9)
fallocate -l $((A-KEEP))G /fill.img; wait_status 150 "the page reports the full disk" "$(has_issue DISK_FULL) and d['metrics']['disk_free_gb'] < 5"
page do immich.repair; echo "repair while full: $(get 'd.get("refused") or d.get("state")')"
page do disk.clean --issue DISK_FULL; is "cleaning tells the truth: still nearly full" "$(get 'd["state"]')" verify_failed; show 60
docker image inspect "ghcr.io/immich-app/immich-server:$OLD" >/dev/null 2>&1 && bad "the old image is still there" || ok "the unused old image is gone"
yes "the image in use is still there" docker image inspect "ghcr.io/immich-app/immich-server:$NEW"
rm /fill.img; act "clean with enough room" succeeded disk.clean --args '{"items":"images,journal,apt"}'; is "photos are untouched" "$(count)" 12
wait_status 150 "the full disk is gone from the page" "not $(has_issue DISK_FULL)"; end

sec "no room for the records of a job"
truncate -s 24M "$W/small.img"; mkfs.ext4 -q "$W/small.img"
systemctl stop izz-immich-helper; cp -a "$JOBS" "$W/jobs"; mount -o loop "$W/small.img" "$JOBS"; chown root:izz-web "$JOBS"; chmod 750 "$JOBS"; dd if=/dev/zero of="$JOBS/fill" bs=1M 2>/dev/null; sync
dd if=/dev/zero of="$JOBS/fill2" bs=1k 2>/dev/null; systemctl start izz-immich-helper; sleep 2
page status; is "the page still works" "$(get 'd["immich"]["version"]')" "$NEW"
page do backup.run --seconds 120; show 30; R=$(get 'd.get("refused") or d.get("state")'); grep -q 'ổ đã đầy' <<< "$R" && ok "a job without room is refused, with the reason" || bad "a job without room: $R"
systemctl stop izz-immich-helper; umount "$JOBS"; systemctl start izz-immich-helper; sleep 1; act "with room again" succeeded backup.run --view backup; end

sec "web off, on, pin-reset, second device"
web off; is "web off" "$?" 0; is "the port stays ours" "$(listeners)" "127.0.0.1:$PORT"; no "web status says it is off" web status
is "off: the interface is closed" "$(for p in session status devices; do curl -s -o /dev/null -w '%{http_code} ' "http://127.0.0.1:$PORT/api/$p"; done)" "503 503 503 "
O=$(curl -s "http://127.0.0.1:$PORT/"); grep -q 'web on' <<< "$O" && ! grep -q 'window.App' <<< "$O" && ok "off: only a notice" || bad "off: the page" "$(head -c 600 <<< "$O")"
is "off: the helper is stopped" "$(systemctl is-active izz-immich-helper)" inactive
is "measurements go on" "$(systemctl is-active izz-immich-collector)" active; yes "Immich is untouched" ping_wait
web on; is "web on" "$?" 0; is "loopback again" "$(listeners)" "127.0.0.1:$PORT"; page session; is "still paired" "$(get 'd["session"]["paired"]')" yes
NEWPIN=905163; ANSWERS="${ANSWERS//$PIN/$NEWPIN}"; web pin-reset; is "web pin-reset" "$?" 0
web pair; CODE=$(code); (PROFILE=$OTHER; page pair "$CODE" "Điện thoại"); is "a second device" "$(get 'd["session"]["paired"]')" yes
page api GET /api/devices; ID=$(get '[x["id"] for x in d["body"]["devices"] if not x["current"]][0]')
page api POST /api/devices/revoke "{\"id\":\"$ID\",\"pin\":\"$PIN\"}"; is "the old PIN no longer works" "$(get 'd["status"]')" 403
page api POST /api/devices/revoke "{\"id\":\"$ID\",\"pin\":\"$NEWPIN\"}"; is "the new PIN does" "$(get 'd["status"]')" 200
(PROFILE=$OTHER; page session); is "the removed device is out" "$(get 'd["session"]["paired"]')" no
web install; is "installing again over a running page" "$?" 0; grep -q 'Gõ .cai.' "$W/web.out" && bad "a known machine is asked about again" "$(cat "$W/web.out")" || ok "a known machine is not asked about again"
page session; is "still paired after the second installation" "$(get 'd["session"]["paired"]')" yes
# Another program takes the port while nothing of ours holds it.
systemctl stop izz-immich-web.socket izz-immich-web; cat > "$W/squat.py" <<'X'
import http.server
http.server.HTTPServer(("127.0.0.1", 8686), http.server.SimpleHTTPRequestHandler).serve_forever()
X
chmod 644 "$W/squat.py"; (cd /var/empty 2>/dev/null || cd /usr/share/doc; exec sudo -u "$BU" python3 "$W/squat.py") >/dev/null 2>&1 & sleep 2
is "a strange program has the port" "$(ss -Htlnp "sport = :$PORT" | grep -c python3)" 1
no "web on refuses" web on; grep -q 'python3' "$W/web.out" && ok "and names the program" || bad "the program is not named" "$(cat "$W/web.out")"
no "web status is not fine" web status
no "systemd cannot take the port either" systemctl start izz-immich-web.socket
pkill -f "$W/squat.py"; sleep 1; web on; is "web on once the port is free" "$?" 0; is "ours again" "$(listeners)" "127.0.0.1:$PORT"
page session; is "whoever was paired must pair again" "$(get 'd["session"]["paired"]')" no
web pair; page pair "$(code)" "Máy thử"; is "paired again" "$(get 'd["session"]["paired"]')" yes
echo "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJ0000000000000000000000000000000000000000000 stranger" >> /root/.ssh/authorized_keys
wait_status 420 "a new SSH key is reported" "$(has_issue SIGNS_OF_INTRUSION)"
web review; is "web review" "$?" 0; wait_status 420 "accepted by the owner: no longer reported" "not $(has_issue SIGNS_OF_INTRUSION) and $UNKNOWNS == []"
end

sec "Telegram bot with a token that Telegram does not know"
FAKE="123456789:$(printf 'A%.0s' $(seq 35))"; SAVED_ANSWERS=$ANSWERS
ANSWERS="${ANSWERS/#[/[[\"Dán token.*: \$\", \"$FAKE\"], }"
tele() { python3 "$HERE/ptyexpect.py" 300 "$ANSWERS" bash "$TOOL" telegram "$@" 2>&1 | tr -d '\r' | tee "$W/tele.out"; return "${PIPESTATUS[0]}"; }
no "status without a bot" tele status
no "setup refuses the token" tele setup; is "after asking the real Telegram, three times" "$(grep -c 'Telegram không nhận token này' "$W/tele.out")" 3
no "no token was saved" test -e /var/lib/izz-immich/telegram-token
is "the user of the bot has one group" "$(id -nG izz-tele)" izz-tele
# The same token as if BotFather had revoked it later. What the sandbox of the unit allows is asked from inside it.
(umask 077; echo "$FAKE" > /var/lib/izz-immich/telegram-token)
cat > /usr/local/lib/izz-probe.py <<'X'
import os, socket
def say(k, f):
    try: print("probe", k, f() or "yes", flush=True)
    except OSError as e: print("probe", k, "no", type(e).__name__, flush=True)
def unix(p):
    s = socket.socket(socket.AF_UNIX); s.connect(p)
def tcp(p, host="127.0.0.1"):
    s = socket.create_connection((host, p), 5)
say("uid", lambda: str(os.getuid())); say("helper", lambda: unix("/run/izz-immich/helper.sock")); say("docker", lambda: unix("/run/docker.sock"))
say("immich", lambda: tcp(2283)); say("page", lambda: tcp(8686)); say("own-lan-address", lambda: tcp(2283, os.environ["LAN"])); say("token", lambda: open("/var/lib/izz-immich/telegram-token").read() and None)
say("pin", lambda: open("/var/lib/izz-immich/pin").read() and None); say("dns", lambda: socket.getaddrinfo("api.telegram.org", 443) and None)
say("telegram", lambda: socket.create_connection(("api.telegram.org", 443), 10) and None); say("status", lambda: open("/run/izz-immich/status.json").read() and None)
X
D=/etc/systemd/system/izz-immich-telegram.service.d; mkdir "$D"; printf '[Service]\nExecStartPre=/usr/bin/python3 -I /usr/local/lib/izz-probe.py\nEnvironment=LAN=%s\n' "$IP" > "$D/probe.conf"; yes "Immich does answer at $IP for others" curl -sf -o /dev/null "http://$IP:2283/api/server/ping"; systemctl daemon-reload
no "telegram on does not call this a success" tele on; grep -q 'Telegram không nhận token' "$W/tele.out" && ok "and gives the reason" || bad "another reason"
journalctl -u izz-immich-telegram --no-pager -o cat | grep '^probe' | sort -u | tee "$W/probe"
is "bot: runs as izz-tele" "$(awk '$2=="uid"{print $3}' "$W/probe" | sort -u)" "$(id -u izz-tele)"
for k in helper docker immich page own-lan-address token pin; do is "bot: cannot reach $k" "$(awk -v k=$k '$2==k{print $3}' "$W/probe" | sort -u)" no; done
for k in dns telegram status; do is "bot: can reach $k" "$(awk -v k=$k '$2==k{print $3}' "$W/probe" | sort -u)" yes; done
rm -r "$D" /usr/local/lib/izz-probe.py; systemctl daemon-reload; systemctl restart izz-immich-telegram; sleep 5
P=$(pid_of izz-immich-telegram); TU=$(id -u izz-tele); is "the bot itself: user and capabilities" "$(awk '/^Uid:/{print $2,$3,$4,$5} /^CapEff/{print $2}' "/proc/$P/status" | paste -sd' ')" "$TU $TU $TU $TU 0000000000000000"
journalctl -u izz-immich-telegram --no-pager -o cat | grep -qF "${FAKE#*:}" && bad "the token is in the journal" || ok "the token is not in the journal"
grep -qF "${FAKE#*:}" /var/log/izz-immich.log && bad "the token is in the log" || ok "the token is not in the log"
no "telegram status: not fine" tele status; grep -q 'không nhận token' "$W/tele.out" && ok "and says why" || bad "telegram status"
wait_status 200 "the page reports it" "$(has_issue TELEGRAM_FAILED) and d['telegram']['state']=='revoked'"
is "the page shows no token" "$(grep -c "${FAKE#*:}" "$W/page.json")" 0
yes "telegram off" tele off; is "off means off" "$(systemctl is-active izz-immich-telegram) $(systemctl is-enabled izz-immich-telegram)" "inactive disabled"
wait_status 200 "switched off is no problem" "not $(has_issue TELEGRAM_FAILED) and d['telegram']=={'enabled': False, 'state': 'off', 'recipients': None, 'last_sent_at': None}"
yes "telegram remove" tele remove; no "the token is gone" test -e /var/lib/izz-immich/telegram-token; no "the folder of the bot is gone" test -e /var/lib/izz-immich-telegram
no "status after the removal" tele status
# Again, so that "web remove" meets a bot that is switched on.
tele setup >/dev/null; (umask 077; echo "$FAKE" > /var/lib/izz-immich/telegram-token); tele on >/dev/null; is "a bot is running before web remove" "$(systemctl is-active izz-immich-telegram)" active
ANSWERS=$SAVED_ANSWERS
wait_status 420 "the bot is no sign of intrusion" "not $(has_issue SIGNS_OF_INTRUSION) and $UNKNOWNS == []"
end

sec "web remove"
web remove; is "web remove" "$?" 0; is "no unit is left" "$(ls /etc/systemd/system | grep -E 'izz-immich-(web|helper|collector|job|plan|telegram)' | wc -l)" 0
yes "nothing listens" [ -z "$(listeners)" ]; is "no process of izz-web" "$(pgrep -u izz-web | wc -l)" 0;
 is "no process of the bot" "$(pgrep -u izz-tele | wc -l)" 0; no "nobody stays paired" test -e /var/lib/izz-immich-web/web.db; no "no token is left" test -e /var/lib/izz-immich/telegram-token
no "no page folder in use" test -e /opt/izz-immich/current
yes "Immich still answers" ping_wait; is "photos after everything" "$(count)" 12; is "the backup schedule stays" "$(systemctl is-enabled izz-immich-backup.timer)" enabled
yes "the history is kept" test -s /var/lib/izz-immich-history/history.db; no "status: not installed" web status
end

sec "the services complained about nothing"
L=$(journalctl -u 'izz-immich-*' --no-pager -o cat | grep -E 'Traceback|Error:|request failed|cycle error|invalid field|status: probe' | sort | uniq -c | sort -rn | head -20)
grep -qE 'Traceback|request failed|cycle error|invalid field' <<< "$L" && bad "errors in the journal" "$L" || ok "no crash in the journal"
grep -E 'probe .* did not finish|UNEXPECTED|unexpected prompt' /var/log/izz-immich.log | cut -d' ' -f3- | sort | uniq -c | sort -rn | head; end
summary; [ "$FAIL" -eq 0 ]
