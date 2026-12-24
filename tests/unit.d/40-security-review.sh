# shellcheck shell=bash
# Findings of the v4.0 security review that live in the shell part.
echo "== security review: hostile text and files"

# ---- one bad byte in a log or a file name must not make the whole JSON unreadable
j40() { run '. "'"$HERE"'/../lib/00-api.sh"; '"$1"; }
ok40() { if python3 -c 'import json,sys; v=json.loads(sys.stdin.buffer.read().decode("utf-8")); assert v==sys.argv[1], ascii(v)' "$2" < "$TT/j" 2>"$TT/e"; then ok "$1"; else bad "$1" "$(od -c "$TT/j" | head -3; tail -1 "$TT/e")"; fi; }
fresh
j40 "j_str \$'a\\xffb \\xc3 Việt \\xed\\xa0\\x80z \\xe1\\xbb'" > "$TT/j"; ok40 "bytes that are not UTF-8 are dropped" 'ab  Việt z '
j40 "j_str \$'\"q\" \\\\ x\\ty\\nz\\r\\x01\\x1b[0m Đạt'" > "$TT/j"; ok40 "ordinary text is unchanged" "$(printf '"q" \\ x\ty\nz[0m Đạt')"
j40 "LC_ALL=C.UTF-8; j_str ''; " > "$TT/j"; ok40 "empty text" ""
o=$(j40 'x=Việt; j_str a >/dev/null; echo "${#x}"'); [ "$o" = "$(run 'x=Việt; echo "${#x}"')" ] && ok "the locale of the caller is untouched" || bad "locale changed" "$o"

# ---- files that never end, or are huge, must not hang the check
S40="$SEC_LOAD"
t40() { local s; s=$(date +%s); o=$(sec_run "$1"); took=$(( $(date +%s) - s )); }
quick40() { [ "$took" -lt "$2" ] && ok "$1: ends in time" || bad "$1: took ${took}s" "$o"; }
sec_fresh; sec_base; K="$TT/root/home/an/.ssh/authorized_keys"
mkfifo "$K"; t40 'sec_signs_json'; quick40 "fifo as key file" 20
has "fifo as key file: needs a look" "/home/an/.ssh/authorized_keys" "$o"; has "fifo: severity warning" '"severity":"warning"' "$o"; sec_json_ok "fifo: valid JSON" "$o"
t40 'sec_baseline_save force >/dev/null; sec_signs_json'; quick40 "fifo and a new baseline" 30; has "a baseline does not make a fifo normal" "/home/an/.ssh/authorized_keys" "$o"
rm "$K"; truncate -s 200G "$K"; t40 'sec_signs_json'; quick40 "sparse key file" 20; has "sparse key file: needs a look" "/home/an/.ssh/authorized_keys" "$o"
rm "$K"; mkdir "$K"; t40 'sec_signs_json'; has "a folder instead of a key file: needs a look" "/home/an/.ssh/authorized_keys" "$o"; rmdir "$K"
truncate -s 200G "$TT/root/etc/cron.d/big"; t40 'sec_signs_json'; quick40 "sparse cron file" 20; has "sparse cron file: needs a look" "cron.d/big" "$o"; rm "$TT/root/etc/cron.d/big"
mkfifo "$TT/root/etc/ld.so.preload"; t40 'sec_signs_json'; quick40 "fifo as ld.so.preload" 20; has "fifo as ld.so.preload is not silent" "ld.so.preload" "$o"; rm "$TT/root/etc/ld.so.preload"
f=$'evil\nport\ttcp 1 x\t-'; echo x > "$TT/root/etc/cron.d/$f"; t40 'sec_collect_auto'; [ "$(grep -c '^port' <<< "$o")" = 0 ] && ok "a file name cannot forge a line" || bad "forged line" "$o"
sec_fresh; sec_base; t40 'sec_collect_keys() { sleep 60; }; SEC_PART_SECS=2; sec_signs_json'; quick40 "a part that hangs" 20; has "a part that hangs is unknown" "SIGNS_OF_INTRUSION_UNKNOWN" "$o"
o=$(j40 'f() { echo part; sleep 30; }; s=$(date +%s); x=$(api_limit 1 f); echo "rc=$? took=$(( $(date +%s) - s )) $x"'); has "api_limit: 124 when out of time" "rc=124" "$o"; [[ "$o" =~ took=[1-4]\  ]] && ok "api_limit returns at once" || bad "api_limit waited" "$o"
o=$(j40 'f() { echo "$1"; return 3; }; x=$(api_limit 5 f hi); echo "rc=$? $x"'); has "api_limit keeps output and exit code" "rc=3 hi" "$o"

# ---- the installer refuses when the check of the machine does not end
sec_fresh; t40 '. "'"$HERE"'/../lib/50-web.sh"; WEB_GATE_SECS=2; sec_signs_json() { sleep 60; }; web_sec_gate; echo "rc=$?"'
quick40 "machine check that hangs" 15; has "machine check that hangs: refused" "rc=1" "$o"; has "and the reason is said" "hết giờ" "$o"

# ---- a disk made by somebody else must not bring programs with root rights
n=$(grep -nE '(defaults,nofail|mount .*-o ro)' "$HERE/../lib/30-flows.sh" "$HERE/../izz-immich.sh" | grep -vc 'nosuid,nodev'); [ "$n" = 0 ] && ok "every mount of a data, backup or source disk has nosuid,nodev" || bad "$n mounts without nosuid,nodev"
o=$(grep -E '^api_register backup.setup' "$HERE/../lib/30-flows.sh"); has "choosing the backup disk needs the PIN" high "$o"
