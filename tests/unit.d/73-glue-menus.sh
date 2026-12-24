# shellcheck shell=bash
# The terminal menus of 4.0: control page, tool update, unusual signs, alerts,
# checks of the backup. Answers come from the fake whiptail; what a person types
# in the terminal is replaced by plain_yes.
echo "== menus of 4.0"
L73='for m in 00-api 40-backup 50-web 60-selfupdate 70-security-check 85-telegram; do source "'"$HERE"'/../lib/$m.sh"; done; BK_SCRIPT="$TT/job.sh"; WEB_ROOT="$TT/opt"; banner(){ echo "[$1]"; }; plain_yes(){ echo "ASK $1"; [ "$2" = "${TYPED:-}" ]; }; '
m73() { printf '%b' "$1" > "$TT/ans"; : > "$TT/wt.log"; o=$(run "$L73$2"); W=$(cat "$TT/wt.log"); }

# Every entry leads to its function, in both modes.
adv73='build_dashboard(){ DASH=x; DASH_SMALL=x; }; for f in module_import module_shortcuts module_diagnostics module_backup module_cleanup module_remote module_security module_update module_web module_alerts module_signs module_tool_update setup_wizard module_repair module_migrate module_backup_care; do eval "$f(){ echo CALL-$f; }"; done; run_locked(){ "$@"; }; '
fresh; m73 "" "$adv73 menu_advanced"
[ "$(grep -oE 'Trang điều khiển|Cảnh báo ra điện thoại|dấu hiệu bất thường|Cập nhật công cụ' <<< "$W" | sort -u | wc -l)" = 4 ] && ok "advanced menu lists the four new entries" || bad "advanced menu" "$W"
for p in "7:module_security" "8:module_update" "9:module_web" "10:module_alerts" "11:module_signs" "12:module_tool_update" "13:setup_wizard" "14:module_repair" "15:module_migrate"; do
    m73 "0|${p%%:*}\n" "$adv73 menu_advanced"; has "advanced ${p%%:*}" "CALL-${p#*:}" "$o"; done
m73 '0|16\n' "$adv73 menu_advanced; "; has "advanced 16 changes the language" "LANG_UI=en" "$(cat "$TT/state/state")"
fresh; m73 '0|17\n' "$adv73 menu_advanced; echo mode=\$UI_MODE"; has "advanced 17 goes back" "mode=simple" "$o"
m73 '0|8\n' "$adv73 IMMICH_INSTALLED=true; menu_simple"; has "simple: checks of the backup" "CALL-module_backup_care" "$o"
for p in "1:module_web" "2:module_alerts" "3:module_signs" "4:module_tool_update"; do m73 "0|W\n0|${p%%:*}\n" "$adv73 IMMICH_INSTALLED=true; menu_simple"; has "simple W ${p%%:*}" "CALL-${p#*:}" "$o"; done
fresh; m73 '0|5\n' "module_backup_care(){ echo CARE; }; module_backup"; has "backup menu leads to the checks" "CARE" "$o"

# Without the modules (the source file alone) it says so instead of failing.
for f in module_web module_alerts module_signs module_backup_care; do fresh; o=$(run "$f; echo rc=\$?"); has "$f without lib/: refuses" "rc=1" "$o"; hasnt "$f without lib/: no shell error" "command not found" "$o"; has "$f without lib/: explains" "tree/main/release" "$(cat "$TT/wt.log")"; done

echo "== menu: control page"
w73='web_main(){ echo "WEB $*"; [ "${WEBRC:-0}" = 0 ]; }; web_enabled(){ [ "${ON:-yes}" = yes ]; }; web_print_access(){ echo "ACCESS $1"; }; '
inst73() { fresh; mkdir -p "$TT/opt/r/web"; : > "$TT/opt/r/web/server.py"; ln -s r "$TT/opt/current"; ln -s current/web "$TT/opt/web"; }
fresh; m73 '0|1\n' "$w73 module_web"; has "install" "WEB install" "$o"; has "not installed is shown" "chưa cài" "$W"; hasnt "nothing to remove yet" "Gỡ trang" "$W"
inst73; m73 '0|2\n' "$w73 module_web"; has "pair" "WEB pair" "$o"; has "pair: how to get in" "ACCESS 8686" "$o"
m73 '0|2\n' "WEBRC=1; $w73 module_web"; hasnt "no code, no instructions" "ACCESS" "$o"
m73 '0|3\n' "$w73 module_web"; has "status" "WEB status" "$o"
m73 '0|4\n' "$w73 module_web"; has "switch off" "WEB off" "$o"; m73 '0|4\n' "ON=no; $w73 module_web"; has "switch on" "WEB on" "$o"; has "off is shown" "đang tắt" "$W"
m73 '0|5\n' "$w73 module_web"; has "PIN" "WEB pin-reset" "$o"; m73 '0|6\n' "$w73 module_web"; has "remove" "WEB remove" "$o"
m73 '0|3\n' 'web_main(){ WORK_DIR=/nonexistent; trap "echo INNER" EXIT; exit 130; }; module_web; echo "still here $WORK_DIR"'; has "a command that ends itself does not end the menu" "still here $TT/w." "$o"

echo "== menu: phone alerts"
a73='systemctl(){ [ "${COLL:-up}" = up ]; }; pause_return(){ echo PAUSE; }; '
al73() { inst73; cp "$HERE/../web/collector.py" "$TT/opt/r/web/"; }
fresh; m73 '0|1\n' "$a73 module_alerts; echo rc=\$?"; has "page not installed: refuses" "rc=1" "$o"; has "page not installed: says so" "Chưa cài trang điều khiển" "$W"
al73; m73 '0|1\n0|https://ntfy.sh\n' "$a73 module_alerts"; j=$(cat "$TT/state/alerts.json" 2>&1); has "ntfy is stored" '"enabled": true' "$j"
topic=$(grep -oE 'izz-[A-Za-z0-9_-]{32}' <<< "$j" | head -1); has "the topic is shown" "$topic" "$o"; hasnt "the topic is not logged" "$topic" "$(cat "$TT/log")"; has "state of the file" "600" "$(stat -c %a "$TT/state/alerts.json")"
m73 '0|5\n' "$a73 module_alerts"; has "the topic can be read again" "$topic" "$o"; has "the menu says it is on" "ntfy: đang bật" "$W"
m73 '0|1\n1|\n' "$a73 module_alerts"; has "a new topic is asked for first" "chủ đề MỚI" "$W"; has "No keeps the old topic" "$topic" "$(cat "$TT/state/alerts.json")"
m73 '0|2\n' "$a73 telegram_menu(){ echo BOT; }; run_locked(){ echo LOCKED; }; module_alerts"; has "Telegram: its own menu" "BOT" "$o"; hasnt "Telegram: without the operation lock" "LOCKED" "$o"
has "Telegram: not connected is shown" "Telegram: chưa nối" "$W"; echo t > "$TT/state/telegram-token"; m73 '1|\n' "$a73 module_alerts"; has "Telegram: on is shown" "Telegram: đang bật" "$W"
m73 '0|4\n0|8\n' "$a73 module_alerts"; mu=$(grep -oE '"mute_until": [0-9]+' "$TT/state/alerts.json" | grep -oE '[0-9]+$'); [ $(( ${mu:-0} - $(date +%s) )) -gt 28000 ] && ok "muted for 8 hours" || bad "mute" "$(cat "$TT/state/alerts.json")"
m73 '1|\n' "$a73 module_alerts"; has "the menu shows the silence" "im tới" "$W"
m73 '0|4\n0|0\n' "$a73 module_alerts"; has "unmuted" '"mute_until": 0' "$(cat "$TT/state/alerts.json")"
m73 '0|3\n' "$a73 alerts_run(){ echo \"RUN \$*\" > \"\$TT/alog\"; return 1; }; module_alerts"; has "test" "RUN --test-alert" "$(cat "$TT/alog")"; has "test: a failure is said" "Chưa gửi được" "$o"
m73 '0|6\n' "$a73 module_alerts"; has "off" '"enabled": false' "$(cat "$TT/state/alerts.json")"
m73 '1|\n' "$a73 module_alerts"; has "the menu says it is off" "ntfy: đang tắt" "$W"
m73 '1|\n' "COLL=down; $a73 module_alerts"; has "a dead sender is reported" "KHÔNG chạy" "$W"
echo '{broken' > "$TT/state/alerts.json"; m73 '0|6\n' "$a73 module_alerts; echo rc=\$?"; has "a damaged file is reported" "hỏng" "$W"; has "and left as it is" "{broken" "$(cat "$TT/state/alerts.json")"

echo "== menu: unusual signs"
s73='sec_signs_json(){ cat "$TT/signs"; }; sec_scan_now(){ SEC_CRIT=(); [ ! -e "$TT/bad" ] || SEC_CRIT=(x); }; sec_collect_keys(){ echo "key	a	1"; }; sec_collect_auto(){ :; }; sec_collect_ports(){ :; }; '
crit73='[{"code":"SIGNS_OF_INTRUSION","severity":"critical","evidence":[{"label":{"vi":"Lạ","en":"Odd"},"value":"evil"}]}]'
fresh; echo '[]' > "$TT/signs"; m73 "" "$s73 TYPED=luu; module_signs"; f="$TT/state/security-baseline"; [ -s "$f" ] && ok "normal: saved after 'luu'" || bad "not saved" "$o"
p1=$(grep -n 'Kết quả' <<< "$o" | head -1 | cut -d: -f1); p2=$(grep -n 'ASK' <<< "$o" | head -1 | cut -d: -f1); [ "${p1:-99}" -lt "${p2:-0}" ] && ok "the report comes before the question" || bad "order" "$o"
fresh; echo '[]' > "$TT/signs"; m73 "" "$s73 module_signs"; [ ! -e "$TT/state/security-baseline" ] && ok "Enter saves nothing" || bad "saved without a yes"
fresh; echo "$crit73" > "$TT/signs"; : > "$TT/bad"; m73 "" "$s73 TYPED=luu; module_signs"; has "suspicious: said" "ĐÁNG NGỜ" "$o"; has "suspicious: evidence" "evil" "$o"; [ ! -e "$TT/state/security-baseline" ] && ok "suspicious: the ordinary word is not enough" || bad "saved"
m73 "" "$s73 TYPED=toichiutrachnhiem; module_signs"; [ -s "$TT/state/security-baseline" ] && ok "suspicious: saved only with the special word" || bad "not saved" "$o"
fresh; echo '[]' > "$TT/signs"; : > "$TT/bad"; m73 "" "$s73 TYPED=luu; module_signs"; [ ! -e "$TT/state/security-baseline" ] && ok "turned suspicious after the report: not saved" || bad "saved"
fresh; : > "$TT/signs"; m73 "" "$s73 TYPED=luu; module_signs"; has "no answer: unknown" "KHÔNG RÕ" "$o"; hasnt "no answer: no question" "ASK" "$o"; [ ! -e "$TT/state/security-baseline" ] && ok "no answer: nothing saved" || bad "saved"

echo "== menu: checks of the backup"
job73() { fresh; printf '#!/usr/bin/env bash\nBK_ENGINE=2\necho "JOB $*" >> "$TT/job"\n%s\n' "$1" > "$TT/job.sh"; chmod +x "$TT/job.sh"; }
job73 'echo "@progress 1 2 MB"; echo "@progress 2 2 MB"; printf "time=%s\nmode=full\nresult=ok\nfiles=7\n" "$(date +%s)" > "$TT/bk/.izz-integrity"; echo "BACKUP_LAST_VERIFY=$(date +%s)" >> "$TT/state/state"'
m73 '0|1\n0|\n' 'module_backup_care'; has "verify: result in words" "còn nguyên vẹn" "$o"; has "verify: count" "7 tệp" "$o"; hasnt "verify: no JSON on the screen" '{"t"' "$o"
m73 '0|1\n1|\n' 'rm "$TT/job"; module_backup_care'; [ ! -e "$TT/job" ] && ok "verify: No starts nothing" || bad "started"
job73 'printf "time=%s\nmode=full\nresult=damaged\ndamaged=2\n" "$(date +%s)" > "$TT/bk/.izz-integrity"'; m73 '0|1\n0|\n' 'module_backup_care'; has "verify: damage is reported" "2 tệp hỏng" "$o"; hasnt "verify: and is no success" "nguyên vẹn" "$o"
job73 'echo "@step set run"; echo "@step set fail"; printf "time=%s\nresult=failed\nreason=load\n" "$(date +%s)" > "$TT/bk/.izz-restoretest"; exit 1'; m73 '0|2\n0|\n' 'module_backup_care'; has "restore test: failure" "Khôi phục thử không đạt" "$o"
job73 ''; m73 '0|3\n' 'module_backup_care'; has "accept: nothing waiting" "Không có thay đổi nào" "$W"; [ ! -e "$TT/job" ] && ok "accept: the job is not started" || bad "started"
sus73='printf "time=1\nset=20261201-031700\nreasons=changed:100\n" > "$TT/bk/.izz-suspect"'
job73 '[ "$1" = accept ] && mv "$TT/bk/.izz-suspect" "$TT/bk/.izz-suspect.accepted-1"'; eval "$sus73"; m73 '0|3\n' 'module_backup_care'; has "accept: what changed is shown" "Ảnh gốc bị thay đổi: 100" "$o"; [ -e "$TT/bk/.izz-suspect" ] && ok "accept: Enter accepts nothing" || bad "accepted without a yes"
m73 '0|3\n' 'TYPED=chinhtoi; module_backup_care'; [ ! -e "$TT/bk/.izz-suspect" ] && ok "accept: typed" || bad "not accepted" "$o"; has "accept: result" "Đã chấp nhận" "$o"
job73 'exit 0'; eval "$sus73"; m73 '0|3\n' 'TYPED=chinhtoi; module_backup_care'; hasnt "accept: exit 0 alone is no proof" "Đã chấp nhận" "$o"
off73='backup_candidates(){ BK_ITEMS=(u-1 "sdb1 1T ext4" u-2 "sdc1 2T ext4"); }; '
job73 'printf "time=%s\nset=x\nuuid=%s\n" "$(date +%s)" "$2" > "$TT/bk/.izz-offline-status"'; m73 '0|4\n0|u-2\n0|\n' "$off73 module_backup_care"; has "offline copy: the chosen disk" "JOB offline u-2" "$(cat "$TT/job" 2>&1)"; has "offline copy: result" "rút ổ" "$o"
grep -- '--menu' <<< "$W" | grep -q 'u-1 ' && bad "offline copy: the backup disk itself is offered" "$W" || ok "offline copy: the backup disk itself is not offered"
job73 'exit 0'; m73 '0|4\n0|u-2\n0|\n' "$off73 module_backup_care"; hasnt "offline copy: exit 0 alone is no proof" "Đã chép xong" "$o"
job73 ''; m73 '0|4\n' "backup_candidates(){ BK_ITEMS=(u-1 x); }; module_backup_care"; has "offline copy: no other disk" "Chưa thấy ổ" "$W"
job73 ''; eval "$sus73"; m73 '0|4\n0|u-2\n0|\n' "$off73 module_backup_care"; [ ! -e "$TT/job" ] && ok "offline copy: refused while something is unusual" || bad "started"
fresh; m73 '0|1\n' 'FAKE_UUID=other; export FAKE_UUID; module_backup_care; echo rc=$?'; has "backup disk away: refuses" "rc=1" "$o"
sed -i /BACKUP_UUID/d "$TT/state/state"; m73 '0|1\n' 'module_backup_care; echo rc=$?'; has "backup not set up: refuses" "Chưa thiết lập sao lưu" "$W"
# The bot menu fits a window of 80x24, whatever its status says.
inst73; echo t > "$TT/state/telegram-token"; m73 '1|\n' 'tele_status(){ for i in 1 2 3 4 5 6 7 8 9; do echo "❌ dòng $i của tình trạng, dài hơn bảy mươi ba ký tự nên phải xuống dòng cho vừa cửa sổ nhỏ"; done; }; telegram_menu'
[ "$(grep -c 'dòng' <<< "$W")" -le 8 ] && ! LC_ALL=C.UTF-8 grep -qE '^.*dòng.{76,}$' <<< "$(sed 1d <<< "$W")" && ok "Telegram: a long status is folded" || bad "long status" "$W"; has "Telegram: the box fits 80x24" " 23 78 8 " "$W"
