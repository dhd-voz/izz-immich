# shellcheck shell=bash
# The page must not say "unknown" for ever, nor warn about the tool's own work.
echo "== security baseline: our own changes, and nobody else's"
sec_unit() { echo "${2:-[Unit]}" > "$TT/root/etc/systemd/system/$1"; }
sec_fresh; sec_base
o=$(sec_run 'sec_own_begin; echo new > "$SEC_ROOT/etc/systemd/system/izz-immich-backup.service"; mkdir "$SEC_ROOT/etc/systemd/system/timers.target.wants"; ln -s /x "$SEC_ROOT/etc/systemd/system/timers.target.wants/izz-immich-backup.timer"; sec_own_end; echo "rc=$?"; sec_signs_json')
has "own units: recorded" "rc=0" "$o"; hasnt "own units: no warning" "SIGNS_OF_INTRUSION" "$o"
o=$(sec_run 'sec_own_begin; echo new > "$SEC_ROOT/etc/systemd/system/evil.service"; echo x > "$SEC_ROOT/etc/systemd/system/izz-immich-evil.service"; sec_own_end; sec_signs_json')
has "a foreign unit made meanwhile still warns" "evil.service" "$o"; has "a name that only looks like ours still warns" "izz-immich-evil.service" "$o"
# smartmontools is installed for its program; its own service is switched off, so it leaves nothing to warn about.
o=$(sec_run '. "'"$HERE"'/../lib/50-web.sh"; hash -r; command() { [ "$*" = "-v smartctl" ] && { [ -e "$TT/smart" ]; return; }; builtin command "$@"; }; apt_get() { :; }; apt_install() { echo "apt $*"; touch "$TT/smart"; }; systemctl() { echo "systemctl $*" > "$TT/smart"; }; web_want_smart; echo "rc=$?"; web_want_smart; apt_install() { return 1; }; rm "$TT/smart"; web_want_smart; echo "last=$?"')
has "smartmontools: installed" "apt --no-install-recommends smartmontools" "$o"; has "smartmontools: installed once" "rc=0" "$o"; has "no package: the installation goes on, with advice" "web install" "$o"
sec_unit izz-immich-backup.service "ExecStart=/tmp/evil"
o=$(sec_run 'sec_own_begin; sec_own_end; sec_signs_json'); has "our unit changed by somebody else keeps its warning" "izz-immich-backup.service" "$o"
[ "$(stat -c %a "$TT/state/security-baseline")" = 600 ] && ok "the baseline stays private" || bad "baseline rights"
sec_fresh; sec_base; o=$(sec_run 'unset APP_DIR; sec_own_begin; echo x > "$SEC_ROOT/etc/systemd/system/izz-immich-telegram.service"; sec_own_end; echo "rc=$?"; sec_signs_json'); has "own units without a known app folder (izz-immich web)" "rc=0" "$o"; hasnt "and no complaint" "unbound" "$o"; hasnt "the unit of the Telegram bot is ours" "SIGNS_OF_INTRUSION" "$o"
sec_fresh; o=$(sec_run 'sec_own_begin; sec_own_end; echo "rc=$?"'); has "no baseline: nothing to do" "rc=0" "$o"; [ -e "$TT/state/security-baseline" ] && bad "a baseline appeared by itself" || ok "a baseline is never made without the owner"
sec_fresh; sec_base; sec_unit snap-firefox-9999.mount
echo 'udp UNCONN 0 0 0.0.0.0:5353 0.0.0.0:* users:(("firefox",pid=9,fd=1))' >> "$TT/ss.txt"; echo 'udp UNCONN 0 0 0.0.0.0:41641 0.0.0.0:* users:(("tailscaled",pid=9,fd=1))' >> "$TT/ss.txt"
o=$(sec_run 'sec_signs_json'); [ "$o" = "[]" ] && ok "a snap refresh and a browser are no signs" || bad "false alarm" "$o"
echo 'udp UNCONN 0 0 0.0.0.0:53 0.0.0.0:* users:(("nc",pid=9,fd=1))' >> "$TT/ss.txt"; o=$(sec_run 'sec_signs_json'); has "a new fixed UDP port is a sign" "udp" "$o"

sec_old() { sec_fresh; sec_base; mkdir -p "$TT/root/proc/12" "$TT/root/usr/bin"; ln -s "/usr/bin/dbus-daemon (deleted)" "$TT/root/proc/12/exe"; echo new > "$TT/root/usr/bin/dbus-daemon"; chmod 755 "$TT/root/usr/bin/dbus-daemon"; }
sec_old; o=$(sec_run 'sec_signs_json'); [ "$o" = "[]" ] && ok "the old program of an updated package is no sign" || bad "false alarm after an update" "$o"
sec_old; sec_fake dpkg-query 'case "$*" in *-S*) exit 1;; esac; echo "install ok installed"'; o=$(sec_run 'sec_signs_json'); has "a deleted program of no package is a sign" "(deleted)" "$o"
sec_old; chmod 777 "$TT/root/usr/bin/dbus-daemon"; o=$(sec_run 'sec_signs_json'); has "a file anybody can change proves nothing" "(deleted)" "$o"
sec_old; rm "$TT/root/usr/bin/dbus-daemon"; o=$(sec_run 'sec_signs_json'); has "a program that is really gone is a sign" "(deleted)" "$o"

SEC_WEB='. "'"$HERE"'/../lib/50-web.sh"; web_has_tty() { true; }; plain_yes() { echo "ASK $1"; [ "$2" = "$ANSWER" ]; }; '
sec_fresh; o=$(ANSWER=nho sec_run "$SEC_WEB"'web_review; echo "rc=$?"; sec_signs_json'); has "web review: accepted and recorded" "rc=0" "$o"; hasnt "web review: nothing is unknown afterwards" "_UNKNOWN" "$o"
sec_fresh; o=$(ANSWER= sec_run "$SEC_WEB"'web_review; echo "rc=$?"'); has "web review: Enter records nothing" "rc=1" "$o"; [ -e "$TT/state/security-baseline" ] && bad "recorded anyway" || ok "no baseline without a yes"
sec_fresh; sec_base; o=$(ANSWER= sec_run "$SEC_WEB"'web_review; echo "rc=$?"'); has "web review: a quiet machine asks nothing" "rc=0" "$o"; hasnt "and no question" "ASK" "$o"
