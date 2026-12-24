echo "== backups found on the disk are never deleted by retention"
fresh; o=$(run 'S="$BACKUP_MOUNT/sets"; mkdir -p "$S"
mk(){ mkdir -p "$S/$1"; printf "db=ok\nlibrary=ok\nconfig=ok\n" > "$S/$1/manifest"; touch -d "$2 days ago" "$S/$1"; }
rm -rf "$S"/*; mk 20260901-031700 100; mk 20260902-031700 99; backup_protect_found_sets
for i in 1 2 3 4 5; do mk "2026120$i-031700" $((30-i)); done
write_backup_script "$APP_DIR" u-1 "$TT/bk.sh" >/dev/null 2>&1; f=$(ls "$TT/bk.sh" /usr/local/bin/izz-immich-backup.sh 2>/dev/null | head -1); echo "script=$f"
declare -f write_backup_script > "$TT/w"; sed -n "/^KEEP_UPTO=/,/^done/p" "$TT/w" | sed "s/\\\\\\$/\$/g" > "$TT/ret"
grep -c "rm -rf" "$TT/ret"; ( MIN_OK=3 KEEP_DAYS=14 SET=none ASSETS=9 DOUBT=""; lg(){ :; }; state_get(){ :; }; . "$TT/ret" ); ls "$S" | tr "\n" " "')
has "old sets survive" "20260901-031700 20260902-031700" "$o"; hasnt "own old sets still expire" "20261201-031700" "$(printf '%s' "$o" | tail -1)"; has "newest three are kept" "20261203-031700 20261204-031700 20261205-031700" "$o"; has "the user is told" "khôi phục trước" "$o"
