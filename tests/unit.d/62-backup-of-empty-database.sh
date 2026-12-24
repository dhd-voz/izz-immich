echo "== an empty or missing database never pushes good backups out"
# The generated job itself runs here; docker, findmnt and rsync are stand-ins.
bk_env() { # <photos in the database>
    mkdir -p "$TT/bin2" "$TT/bk/sets" "$TT/app/library"
    run 'install(){ return 0; }; mv(){ case "$*" in */usr/local/bin/*) return 0;; esac; command mv "$@"; }; write_backup_script "$TT/app" u-1; cp "$WORK_DIR/izz-immich-backup.sh.new" "$TT/bk.sh"' >/dev/null
    printf '#!/bin/sh\ncase "$*" in *"-no UUID"*) echo u-1;; esac\nexit 0\n' > "$TT/bin2/findmnt"; printf '#!/bin/sh\nexit 0\n' > "$TT/bin2/rsync"
    cat > "$TT/bin2/docker" <<D
#!/bin/sh
case "\$*" in *"compose ps"*) echo cid1;; *pg_dumpall*) echo "-- PostgreSQL database cluster dump";; *"count(*) FROM asset"*) [ "$1" = err ] && exit 1; echo "$1";; *inspect*) echo v3.4.3;; esac
exit 0
D
    chmod +x "$TT/bin2"/*
}
old_sets() { local i d; for i in 40 30 20 19 18 17; do d="$TT/bk/sets/$(date -d "$i days ago" +%Y%m%d)-031700"; mkdir -p "$d"; printf 'db=ok\nlibrary=ok\nconfig=ok\n' > "$d/manifest"; touch -d "$i days ago" "$d"; done; }
nights() { local i; for i in 1 2 3 4; do o=$(PATH="$TT/bin2:$PATH" bash "$TT/bk.sh" 2>&1); rc=$?; sleep 1.1; done; left=$(find "$TT/bk/sets" -mindepth 1 -maxdepth 1 -mtime +14 | wc -l); }
is_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', expected '$3')"; printf '%s\n' "$o" | tail -5; fi; }
fresh; bk_env 0; old_sets; nights;   is_eq "empty database: job still runs" "$rc" 0; is_eq "empty database: every old set is kept" "$left" 6
fresh; bk_env err; old_sets; nights; is_eq "photo count unknown: every old set is kept" "$left" 6
fresh; bk_env 500; old_sets; nights; is_eq "healthy library: job runs" "$rc" 0; is_eq "healthy library: old sets expire as before" "$left" 0; has "manifest records the photo count" "assets=500" "$(cat "$TT"/bk/sets/*/manifest)"
fresh; bk_env 500; old_sets; sed -i 's/echo "500"/echo "0"/' "$TT/bin2/docker"; rm -rf "$TT/app/postgres"; nights; is_eq "no database in its place: not a success" "$([ "$rc" = 0 ] && echo ok || echo no)" no; is_eq "no database in its place: every old set is kept" "$left" 6; has "the failure is recorded" "result=failed" "$(cat "$TT/bk/.izz-last-status")"
fresh; bk_env 3; old_sets; echo "BACKUP_KEEP_BEFORE=$(date +%Y%m%d-%H%M%S)" >> "$TT/state/state"; sleep 1; nights; is_eq "new installation with a few photos: sets from before it are kept" "$left" 6
fresh; bk_env 500; old_sets; rm -rf "$TT/app/postgres"; nights; is_eq "unusual Compose file, photos present: still backed up" "$rc" 0; is_eq "unusual Compose file: every old set is kept" "$left" 6
fresh; bk_env 5; old_sets; for d in "$TT"/bk/sets/*/; do echo assets=4000 >> "$d/manifest"; touch -d "20 days ago" "$d"; done; nights; is_eq "a few photos after thousands: every old set is kept" "$left" 6
fresh; mkdir -p "$TT/bk/sets/20300101-031700"; o=$(run 'backup_keep_older_sets; grep KEEP_BEFORE "$TT/state/state"'); has "clock behind the newest set" "BACKUP_KEEP_BEFORE=20300101-031700" "$o"
