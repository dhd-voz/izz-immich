# shellcheck shell=bash
# The terminal dashboard shows what the integrity check, the restore test and
# the watch for unusual changes found on the backup disk.
echo "== dashboard: state of the backup"
for a in $(sed -n 's/^ *api_register \([a-z.]*\) .*/\1/p' "$HERE"/../lib/*.sh); do
    grep -q "^  '$a': () =>" "$HERE/../web/ui/js/20-issues.js" || bad "the page does not explain $a"; done
d72() { fresh; printf '%b' "$2" > "$TT/bk/$1"; }
d72 .izz-integrity 'result=ok\ndamaged=0\n'; o=$(run "$dash"); has "intact backup is healthy" "$HEALTHY" "$o"
d72 .izz-integrity 'result=partial\n'; o=$(run "$dash"); has "a check that is not finished is no alarm" "$HEALTHY" "$o"
d72 .izz-integrity 'result=damaged\ndamaged=3\n'; o=$(run "$dash"); hasnt "damaged files are not healthy" "$HEALTHY" "$o"; has "damaged files are named" "CÓ TỆP HỎNG" "$o"; has "and are a task" "todo:1" "$o"; hasnt "and the light is not green" "●  Sao lưu" "$o"
d72 .izz-restoretest 'result=failed\nreason=load\n'; o=$(run "$dash"); has "a failed restore test is shown" "KHÔI PHỤC THỬ KHÔNG ĐẠT" "$o"; hasnt "and is not healthy" "$HEALTHY" "$o"
d72 .izz-restoretest 'result=skipped\nreason=space\n'; o=$(run "$dash"); has "a skipped test is no alarm" "$HEALTHY" "$o"
sus72='time=1\nset=20261201-031700\nreasons=changed:100\n'
d72 .izz-suspect "$sus72"; o=$(run "$dash"); has "unusual changes are shown" "BẤT THƯỜNG" "$o"; hasnt "and are not healthy" "$HEALTHY" "$o"
d72 .izz-suspect "$sus72"; printf 'time=%s\nresult=partial\ndb=ok\nlibrary=ok\nconfig=ok\nuuid=u-1\nsuspect=changed:100\n' "$(date +%s)" > "$TT/bk/.izz-last-status"; o=$(run "$dash"); hasnt "a complete but unusual backup is not called incomplete" "KHÔNG ĐẦY ĐỦ" "$o"; has "one cause, one task" "todo:1" "$o"
sed -i 's/library=ok/library=failed/' "$TT/bk/.izz-last-status"; o=$(run "$dash"); has "a part that failed is still reported" "KHÔNG ĐẦY ĐỦ" "$o"
d72 .izz-suspect "$sus72"; printf 'result=damaged\n' > "$TT/bk/.izz-integrity"; printf 'result=failed\n' > "$TT/bk/.izz-restoretest"; o=$(run "$dash"); has "every finding is listed" "todo:3" "$o"
o=$(run 'LANG_UI=en; '"$dash"); has "in English: unusual" "UNUSUAL" "$o"; has "in English: damaged" "Damaged files" "$o"; hasnt "in English: no Vietnamese" "Bản sao lưu" "$o"
o=$(FAKE_UUID=other run "$dash"); hasnt "files on another disk are no evidence" "CÓ TỆP HỎNG" "$o"
d72 .izz-integrity 'result=damaged\n'; o=$(FAKE_TIMER=off run "$dash"); has "shown with the schedule off too" "tệp hỏng" "$o"
d72 .izz-integrity 'result=damaged\n'; o=$(FAKE_IMMICH=down FAKE_PING=no run "$dash; echo \"FIRST=\${H_TODO[0]}\""); has "a stopped Immich comes first" "FIRST=Immich ĐÃ DỪNG" "$o"
d72 .izz-integrity 'result=damaged\n'; o=$(run "$dash; printf '%b' \"\$DASH_SMALL\""); has "the small form shows it" "tệp hỏng" "$(tail -3 <<< "$o")"
