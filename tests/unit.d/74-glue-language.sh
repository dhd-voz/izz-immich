# shellcheck shell=bash
# Uses the helpers of 73-glue-menus.sh.
# People who read English never see Vietnamese, and the first screen guesses right.
echo "== language"
o=$(python3 "$HERE/lang_scan.py" "$HERE"/../izz-immich.sh "$HERE"/../lib/*.sh "$HERE"/../client/*.sh "$HERE"/../client/*.ps1 2>&1); if [ -z "$o" ]; then ok "every Vietnamese text has its English twin"; else bad "Vietnamese without English" "$o"; fi
fresh; printf '%s\n' 'msg "$(t "Xin chào" "Hello")"' 'echo "Có / yes"' 'say "Chỉ tiếng Việt"' 'ev_result failed "Lỗi" "Error"' 'x "$(t "A" "Vẫn Việt")"' > "$TT/s.sh"; o=$(python3 "$HERE/lang_scan.py" "$TT/s.sh"); n=$(grep -c . <<< "$o"); [ "$n" = 3 ] && ok "the scan finds what it must" || bad "scan: $n of 3" "$o"

# default: LC_ALL, then LC_MESSAGES, then LANG
l74() { fresh; o=$(env -u LC_ALL -u LC_MESSAGES -u LANG -u SUDO_UID -u SUDO_USER "$@" bash -c 'source "'"$T"'/lib.sh"; LOCALE_FILE="$TT/locale"; PROC_DIR="$TT/proc"; lang_default'); }
is74() { if [ "$2" = "$o" ]; then ok "$1"; else bad "$1: got '$o'"; fi; }
l74 LANG=vi_VN.UTF-8; is74 "vi_VN" vi; l74 LANG=en_US.UTF-8; is74 "en_US" en; l74 LANG=C.UTF-8; is74 "C.UTF-8" en; l74; is74 "nothing known" en; l74 LANG=ja_JP.UTF-8; is74 "Japanese" en
l74 LANG=en_US.UTF-8 LC_ALL=vi_VN; is74 "LC_ALL counts first" vi; l74 LANG=vi_VN LC_ALL=en_US; is74 "LC_ALL counts first, the other way" en
fresh; echo 'LANG="vi_VN.UTF-8"' > "$TT/locale"; o=$(env -u LC_ALL -u LC_MESSAGES -u LANG -u SUDO_UID bash -c 'source "'"$T"'/lib.sh"; LOCALE_FILE="$TT/locale"; lang_default'); is74 "a service without a locale uses the one of the system" vi
# sudo: the person behind it, not root
sudo74() {   # sudo74 <env of the person> ; our shell -> sudo (root) -> the person's shell (uid 1234)
    fresh; mkdir -p "$TT/proc/501" "$TT/proc/502"; printf 'PPid:\t501\nUid:\t0\t0\t0\t0\n' > "$TT/me"; printf 'PPid:\t502\nUid:\t0\t0\t0\t0\n' > "$TT/proc/501/status"; printf 'PPid:\t1\nUid:\t1234\t1234\t1234\t1234\n' > "$TT/proc/502/status"; printf '%b' "$1" > "$TT/proc/502/environ"
    o=$(env -u LC_ALL -u LC_MESSAGES LANG=en_US.UTF-8 SUDO_UID=1234 SUDO_USER=x bash -c 'source "'"$T"'/lib.sh"; PROC_DIR="$TT/proc"; mkdir "$TT/proc/$$"; cp "$TT/me" "$TT/proc/$$/status"; lang_default'); }
sudo74 'HOME=/x\0LANG=vi_VN.UTF-8\0'; is74 "sudo: the locale of the person" vi; sudo74 'LANG=vi_VN\0LC_ALL=en_GB\0'; is74 "sudo: LC_ALL of the person" en; sudo74 'HOME=/x\0'; is74 "sudo: nothing there, our own" en

# The question always comes; Enter takes the guess.
c74() { fresh; printf '%b' "$2" > "$TT/in"; o=$(env -u LC_ALL -u SUDO_UID LANG="$1" TERM=dumb python3 "$HERE/ptyrun.py" "$2" bash -c 'source "'"$T"'/lib.sh"; choose_language; echo "GOT=$LANG_UI"' 2>&1); }
c74 en_US.UTF-8 '\n'; has "English computer: asked" "Choose language" "$o"; has "Enter: English" "GOT=en" "$o"; has "and remembered" "LANG_UI=en" "$(cat "$TT/state/state")"
c74 vi_VN.UTF-8 '\n'; has "Vietnamese computer, Enter: Vietnamese" "GOT=vi" "$o"; c74 en_US.UTF-8 '1\n'; has "English computer, 1: Vietnamese" "GOT=vi" "$o"; c74 vi_VN.UTF-8 '2\n'; has "Vietnamese computer, 2: English" "GOT=en" "$o"
fresh; printf '0|L\n' > "$TT/ans"; run 'build_dashboard(){ DASH=x; DASH_SMALL=x; }; menu_simple' >/dev/null; has "the simple menu can change the language too" "LANG_UI=en" "$(cat "$TT/state/state")"

# Without a saved choice the API and "web" follow the same rule.
fresh; o=$(env -u LC_ALL -u SUDO_UID LANG=en_US.UTF-8 PATH="$HERE/stubs:$PATH" bash -c 'source "'"$T"'/lib.sh"; source "'"$HERE"'/../lib/00-api.sh"; scan_hardware(){ :; }; status_json(){ api_emit "L=$LANG_UI"; }; api_main status'); has "api: English" "L=en" "$o"
o=$(env -u LC_ALL -u SUDO_UID LANG=vi_VN.UTF-8 bash -c 'source "'"$T"'/lib.sh"; source "'"$HERE"'/../lib/00-api.sh"; scan_hardware(){ :; }; status_json(){ api_emit "L=$LANG_UI"; }; api_main status'); has "api: Vietnamese" "L=vi" "$o"
w74() { env -u LC_ALL -u SUDO_UID LANG="$1" bash -c 'source "'"$T"'/lib.sh"; source "'"$HERE"'/../lib/00-api.sh"; source "'"$HERE"'/../lib/50-web.sh"; '"$2" 2>&1; }
fresh; o=$(w74 en_US.UTF-8 'web_main help'); has "web help: English" "control panel" "$o"; hasnt "web help: no Vietnamese" "trang" "$o"; o=$(w74 vi_VN.UTF-8 'web_main help'); has "web help: Vietnamese" "trang điều khiển" "$o"
o=$(w74 en_US.UTF-8 'WEB_ROOT="$TT/none"; web_main status'); has "web status: English" "not installed" "$o"
echo LANG_UI=vi >> "$TT/state/state"; o=$(w74 en_US.UTF-8 'WEB_ROOT="$TT/none"; web_main status'); has "a saved choice wins" "chưa cài" "$o"

# What the new screens really print in English.
VI74='[àáảãạăằắẳẵặâầấẩẫậèéẻẽẹêềếểễệìíỉĩịòóỏõọôồốổỗộơờớởỡợùúủũụưừứửữựỳýỷỹỵđĐ]'
en74() { local x; x=$(LC_ALL=C.UTF-8 grep -P "$VI74" <<< "$2"); if [ -z "$x" ]; then ok "English: $1"; else bad "English: $1 shows Vietnamese" "$x"; fi; }
en74 "dashboard" "$(fresh; printf 'result=damaged\n' > "$TT/bk/.izz-integrity"; run "LANG_UI=en; $dash")"
en74 "health check" "$(fresh; printf '0|1\n' > "$TT/ans"; run 'LANG_UI=en; module_diagnostics')"
for c in "module_web" "module_more" "module_backup_care" "module_backup" "module_security" "module_cleanup" "menu_simple" "menu_advanced" "module_shortcuts"; do
    fresh; printf '#!/bin/sh\n' > "$TT/job.sh"; chmod +x "$TT/job.sh"; o=$(run "$L73 LANG_UI=en; ts_require(){ :; }; $c"); en74 "$c" "$(sed -e 's/🌏 Đổi ngôn ngữ//' "$TT/wt.log") $o"; done
al73; m73 '' "LANG_UI=en; $a73 module_alerts"; en74 "phone alerts" "$W $o"; m73 '0|1\n0|https://ntfy.sh\n1|\n' "LANG_UI=en; $a73 module_alerts"; en74 "ntfy setup" "$W $o"
fresh; echo "${crit73//Lạ/x}" > "$TT/signs"; m73 "" "LANG_UI=en; $s73 module_signs"; en74 "unusual signs" "$o"
job73 ''; eval "$sus73"; m73 '0|3\n' 'LANG_UI=en; module_backup_care'; en74 "accept changes" "$W $o"
job73 ''; m73 '0|4\n0|u-2\n0|\n' "LANG_UI=en; $off73 module_backup_care"; en74 "offline copy" "$W $o"
job73 'exit 1'; m73 '0|2\n0|\n' 'LANG_UI=en; module_backup_care'; en74 "restore test" "$W $o"
fresh; en74 "homepage" "$(run 'LANG_UI=en; HOMEPAGE_FILE="$TT/h.html"; TS_OK=true; TS_HOST=h.ts.net; generate_homepage; cat "$TT/h.html"')"
c74b() { env -u LC_ALL -u IZZ_LANG "$@" bash "$HERE/../client/connect.sh" 2>/dev/null </dev/null; env -u LC_ALL -u IZZ_LANG IZZ_SSH_DIR="$TT/none" "$@" bash "$HERE/../client/copy-photos.sh" 2>&1 </dev/null; }
fresh; o=$(c74b LANG=en_US.UTF-8); has "connect blocks: English" "Run the connect block first" "$o"; en74 "connect blocks" "$o"
o=$(c74b LANG=vi_VN.UTF-8 2>/dev/null); has "connect blocks: Vietnamese" "Chạy khối kết nối trước" "$o"; hasnt "and nothing of the other language" "Run the" "$o"
o=$(c74b LANG=vi_VN.UTF-8 IZZ_LANG=en 2>/dev/null); has "connect blocks: IZZ_LANG decides" "Run the connect block first" "$o"
