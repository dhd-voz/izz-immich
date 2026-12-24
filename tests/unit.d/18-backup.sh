# Backup 2.0: the generated job runs for real (real rsync, real files); docker is a shim.
echo "== backup 2.0"
B18=/usr/lib/postgresql/16/bin
bk18() {   # sandbox with photos, a generated job and a docker shim
    fresh; J="$TT/job.sh"; mkdir -p "$TT/bin" "$TT/app/library/upload/u1" "$TT/app/library/thumbs/u1" "$TT/droot"
    for i in $(seq "${1:-130}"); do echo "original photo $i" > "$TT/app/library/upload/u1/p$i.jpg"; done
    touch -d '2024-01-01' "$TT"/app/library/upload/u1/*; echo t > "$TT/app/library/thumbs/u1/t.webp"
    dump18 "${1:-130}" 2
    cat > "$TT/bin/docker" <<'D'
#!/usr/bin/env bash
echo "$*" >> "$TT/docker.log"
case "$*" in
  "compose ps -q database") echo pgcid ;;
  "compose ps -q immich-server") echo srvcid ;;
  *pg_dumpall*) cat "$TT/dump.sql"; if [ -e "$TT/dumponce" ]; then rm "$TT/dumponce"; exit 1; fi; [ ! -e "$TT/dumpfail" ] ;;
  "inspect srvcid"*) echo v3.4.3 ;;
  "exec -i pgcid psql"*) p="${*: -1}"; awk -v p="${p#p=}" '$1 == p {print $2}' "$TT/sha1" 2>/dev/null ;;
  *) exit 1 ;;
esac
D
    chmod +x "$TT/bin/docker"
    o=$(lib18 'write_backup_script "$TT/app" u-1; echo rc=$?'); grep -q rc=0 <<< "$o" || bad "job is generated" "$o"
    sed -i 's/^        sleep 5$/        sleep 0/' "$J"
}
dump18() { { echo "-- PostgreSQL database cluster dump"; echo 'COPY public.asset (id) FROM stdin;'; seq "$1"; echo '\.'; echo 'COPY public."user" (id) FROM stdin;'; [ "$2" = 0 ] || seq "$2"; echo '\.'; } > "$TT/dump.sql"; }
lib18() { run "source '$HERE/../lib/00-api.sh'; source '$HERE/../lib/40-backup.sh'; BK_SCRIPT=\"\$TT/job.sh\"; $1"; }
job18() { sleep 1.1; PATH="$TT/bin:$HERE/stubs:$PATH" timeout 120 bash "$J" "$@" 2>&1; echo "rc=$?"; }
int18() { grep -m1 "^$1=" "$TT/bk/.izz-integrity" | cut -d= -f2; }
eq18() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: got '$2', expected '$3'"; fi; }
json18() { python3 -c 'import json,sys
d=json.load(sys.stdin); print(" ".join(i["code"]+":"+i["severity"] for i in d) or "none")'; }

bk18; o=$(job18); has "first backup is complete" "rc=0" "$o"
eq18 "manifest counts photos and users" "$(grep -hE '^(assets|users|originals|suspect)=' "$TT"/bk/sets/*/manifest | tr '\n' ' ')" "assets=130 users=2 originals=130 suspect= "
for i in $(seq 100); do echo "ENCRYPTED BY RANSOM $i" > "$TT/app/library/upload/u1/p$i.jpg"; done
o=$(job18); has "100 overwritten photos are suspicious" "changed:100" "$o"; has "suspicious is not a complete success" "rc=76" "$o"
n=0; for i in $(seq 100); do grep -qsx "original photo $i" "$TT"/bk/versions/*/upload/u1/p$i.jpg && n=$((n+1)); done; eq18 "all 100 originals can be taken back" "$n" 100
old="$TT/bk/sets/20200101-000000"; for k in 1 2 3 4; do cp -a "$(ls -d "$TT"/bk/sets/2026* "$TT"/bk/sets/20[3-9]* 2>/dev/null | head -1)" "$TT/bk/sets/2020010$k-000000"; done; mkdir -p "$old"; touch -d '2020-01-01' "$TT"/bk/sets/2020*
o=$(job18); has "the warning stays until a person answers" "still waiting" "$o"; [ -d "$old" ] && ok "nothing old is deleted meanwhile" || bad "old set deleted while suspicious"
has "issue names the problem" "BACKUP_SUSPECT:critical" "$(lib18 bk_issues_json | json18 2>&1)"
o=$(job18 accept); has "accept works" "rc=0" "$o"; o=$(job18); has "normal again after accept" "rc=0" "$o"; [ -d "$old" ] && bad "retention did not resume" || ok "retention resumes"
eq18 "old versions of photos are kept" "$(ls "$TT"/bk/versions/*/upload/u1/*.jpg | wc -l)" 100

bk18; job18 >/dev/null; dump18 0 0; o=$(job18); has "empty database is suspicious" "assets:130>0" "$o"
bk18; job18 >/dev/null; dump18 60 2; o=$(job18); has "a big drop is suspicious" "assets:130>60" "$o"
bk18; job18 >/dev/null; dump18 125 2; rm "$TT"/app/library/upload/u1/p{1,2,3,4,5}.jpg; o=$(job18); has "a few deleted photos are normal" "rc=0" "$o"; [ -f "$TT/bk/library/upload/u1/p1.jpg" ] && ok "a deleted photo stays in the backup" || bad "photo lost"
bk18; job18 >/dev/null; for f in "$TT"/app/library/upload/u1/*; do echo x > "$f.locked"; rm "$f"; done; o=$(job18); has "renamed and encrypted photos are noticed" "vanished:130" "$o"
bk18; job18 >/dev/null; mkdir "$TT/app/library/library"; mv "$TT"/app/library/upload/u1/* "$TT/app/library/library/"; o=$(job18); has "photos moved by the storage template are normal" "rc=0" "$o"
bk18; job18 >/dev/null; touch "$TT"/app/library/upload/u1/*; o=$(job18); has "new dates alone are normal" "rc=0" "$o"; eq18 "and store nothing twice" "$(find "$TT/bk/versions" -type f | wc -l)" 0
bk18; job18 >/dev/null; echo RESTORE_IN_PROGRESS=1 >> "$TT/state/state"; o=$(job18); has "no backup during an interrupted restore" "rc=75" "$o"
export IZZ_DUMP_WAIT=0
bk18; touch "$TT/dumponce"; o=$(job18); has "a dump that fails once is made again" "rc=0" "$o"; [ ! -e "$TT/dumponce" ] && ok "the first dump did fail" || bad "the first dump did not fail"
bk18; touch "$TT/dumpfail"; o=$(job18); has "failed dump is a failure" "rc=1" "$o"
bk18; printf '#!/usr/bin/env bash\nn=$(cat "$TT/n" 2>/dev/null || echo 0); case "$*" in *--backup*) echo $((n+1)) > "$TT/n"; /usr/bin/rsync "$@"; [ $n -ge ${VAN:-1} ] || exit 24;; *) exec /usr/bin/rsync "$@";; esac\n' > "$TT/bin/rsync"; chmod +x "$TT/bin/rsync"
o=$(job18); has "rsync 24 is tried again" "rc=0" "$o"; rm "$TT/n"; o=$(VAN=9 job18); has "twice 24 is reported" "rc=76" "$o"; eq18 "only one more try" "$(cat "$TT/n")" 2

P18=upload/u1/p7.jpg
bk18 30; job18 >/dev/null; o=$(job18 verify); eq18 "clean backup verifies" "$(int18 result)/$(int18 damaged)" ok/0
has "success is recorded" "BACKUP_LAST_VERIFY=" "$(cat "$TT/state/state")"; o=$(cd "$TT/bk" && sha256sum -c catalog/SHA256SUMS 2>&1); hasnt "SHA256SUMS works with standard tools" FAILED "$o"
f="$TT/bk/library/$P18"; m=$(stat -c %y "$f"); flip18() { printf X | dd of="$1" bs=1 seek=3 conv=notrunc 2>/dev/null; touch -d "$2" "$1"; }
flip18 "$f" "$m"; rm "$TT/app/library/$P18"; sed -i /BACKUP_LAST_VERIFY/d "$TT/state/state"; o=$(job18 verify); eq18 "one flipped byte is found" "$(int18 result)/$(int18 damaged)" damaged/1
hasnt "a damaged backup is not recorded as verified" BACKUP_LAST_VERIFY "$(cat "$TT/state/state")"; has "damaged issue" "BACKUP_CORRUPT:critical" "$(lib18 bk_issues_json | json18 2>&1)"
echo "original photo 7" > "$TT/app/library/$P18"; touch -d '2024-01-01' "$TT/app/library/$P18"; o=$(job18 verify); eq18 "proven original repairs it" "$(int18 result)/$(cat "$f")" "ok/original photo 7"; has "the damaged copy is kept" "oriX" "$(cat "$TT"/bk/versions/damaged-*/$P18)"
flip18 "$f" "$m"; echo "original phot0 7" > "$TT/app/library/$P18"; touch -d "$m" "$TT/app/library/$P18"; o=$(job18 verify); eq18 "a damaged source never repairs the backup" "$(int18 damaged)/$(cut -c1-4 "$f")" "1/oriX"
# damage that was there before the first check: only the source or Immich can tell
bk18 30; job18 >/dev/null; f="$TT/bk/library/$P18"; flip18 "$f" "$(stat -c %y "$f")"; job18 verify >/dev/null; eq18 "old damage without a witness: unclear" "$(int18 differs)" 1
echo "/$P18 $(sha1sum < "$TT/app/library/$P18" | cut -c1-40)" > "$TT/sha1"; job18 verify >/dev/null; eq18 "Immich's checksum proves the backup bad: repaired" "$(int18 result)/$(cat "$f")" "ok/original photo 7"
s="$TT/app/library/$P18"; flip18 "$s" "$(stat -c %y "$f")"; rm "$TT/bk/catalog/catalog.db"; job18 verify >/dev/null; eq18 "damaged original is told apart, backup untouched" "$(int18 source_damaged)/$(cat "$f")" "1/original photo 7"
bk18 30; f="$TT/app/library/upload/u1/ảnh
tab	'q'.jpg"; echo x > "$f"; job18 >/dev/null; job18 verify >/dev/null; eq18 "odd file names" "$(int18 result)" ok; (cd "$TT/bk" && sha256sum -c --quiet catalog/SHA256SUMS >/dev/null 2>&1) && ok "odd names in SHA256SUMS" || bad "odd names in SHA256SUMS"
bk18 5; o=$(TRIGGER_UNIT=izz-immich-backup.timer job18); has "the timer also runs the integrity check" "integrity time=" "$o"; has "nightly keeps the backup result" "rc=0" "$o"; has "restore test that cannot run is not ok" "restore test: skipped (docker)" "$o"; hasnt "and not recorded" BACKUP_LAST_RESTORETEST "$(cat "$TT/state/state")"
bk18 5; job18 >/dev/null; o=$(API18=1 lib18 'API_OUT=1; api_run_backup_verify; echo rc=$?'); has "api verify succeeds" '"state":"succeeded"' "$o"; o=$(grep '^{' <<< "$o" | python3 -c 'import json,sys; [json.loads(l) for l in sys.stdin]; print("valid")' 2>&1); eq18 "events are JSON" "$o" valid
o=$(lib18 'API_OUT=1; findmnt(){ echo other; }; api_run_backup_verify; echo rc=$?'); has "wrong disk stops" "rc=1" "$o"
has "disk away: unknown, not silent" "BACKUP_CORRUPT_UNKNOWN:info" "$(lib18 'findmnt(){ echo other; }; bk_issues_json' | json18 2>&1)"
o=$(lib18 'is_protected_disk(){ return 1; }; lsblk(){ printf "%s\n" "PATH=\"/dev/sdb1\" SIZE=\"1T\" FSTYPE=\"crypto_LUKS\" UUID=\"aa\" TYPE=\"part\"" "PATH=\"/dev/mapper/x\" SIZE=\"1T\" FSTYPE=\"ext4\" UUID=\"bb\" TYPE=\"crypt\""; }; backup_candidates; echo "${#BK_ITEMS[@]} ${BK_ITEMS[0]}"'); has "only the unlocked side of a LUKS disk is offered" "2 bb" "$o"

# third copy: fake block devices, real copying. sdb = photos, sdc = backup, sdd = offline disk
bk18 30; job18 >/dev/null; job18 verify >/dev/null; mkdir "$TT/off" "$TT/uuid"; touch "$TT/uuid/off-1"; sed -i "s#/dev/disk/by-uuid#$TT/uuid#" "$J"
cat > "$TT/bin/lsblk" <<'D'
#!/usr/bin/env bash
case "$*" in *FSTYPE*) echo "${OFS:-ext4}" ;; *NAME,TYPE*off-1) echo "x crypt"; echo "${ODISK:-sdd} disk" ;; *NAME,TYPE*) l="$*"; [ -n "${OBLIND:-}" ] || echo "${l##*/} disk" ;; esac
D
cat > "$TT/bin/findmnt" <<'D'
#!/usr/bin/env bash
case "$*" in "-no UUID $TT/off") echo off-1 ;; "-no UUID"*) echo u-1 ;; *"-no TARGET"*) echo "$TT/off" ;; *"-T $TT/bk") echo /dev/sdc ;; *"-T /"|*"-T /boot") echo /dev/sda ;; *) echo /dev/sdb ;; esac
D
chmod +x "$TT/bin/lsblk" "$TT/bin/findmnt"
o=$(ODISK=sdb job18 offline off-1); has "offline copy refuses the photo disk" "this disk also holds" "$o"; [ -z "$(ls "$TT/off")" ] && ok "and writes nothing" || bad "wrote to it"
o=$(OBLIND=1 job18 offline off-1); has "unknown physical disk is refused" "cannot tell" "$o"
o=$(OFS=crypto_LUKS job18 offline off-1); has "a locked disk is explained" "unlock it first" "$o"
o=$(job18 offline off-1); has "offline copy works" "offline copy OK" "$o"; diff -r "$TT/bk/library" "$TT/off/izz-immich-offline/library" >/dev/null && ok "it equals the backup" || bad "offline copy differs"
hasnt "fresh copy: no reminder" BACKUP_OFFLINE_OLD "$(lib18 bk_offline_issue_json)"
printf 'reasons=changed:99\n' > "$TT/bk/.izz-suspect"; o=$(job18 offline off-1); has "a suspicious backup never reaches the offline copy" "not copied" "$o"

echo "== restore test against a real PostgreSQL"
if [ -x "$B18/initdb" ] && id postgres >/dev/null 2>&1; then
  pg18() { # pg18 <dir> start|stop: private server, unix socket only
    case "$2" in start) install -d -o postgres "$1"; (cd /; setpriv --reuid postgres --regid postgres --clear-groups "$B18/initdb" -D "$1/d" -A trust -U postgres >/dev/null 2>&1; setpriv --reuid postgres --regid postgres --clear-groups "$B18/pg_ctl" -w -D "$1/d" -l "$1/log" -o "-c listen_addresses='' -k $1" start >/dev/null 2>&1) ;;
      stop) (cd /; setpriv --reuid postgres --regid postgres --clear-groups "$B18/pg_ctl" -w -m immediate -D "$1/d" stop >/dev/null 2>&1) ;; esac; }
  export -f pg18; export B18
  bk18 12; L="$TT/live"; pg18 "$L" start; q18() { "$B18/psql" -X -q -h "$L" -U postgres "$@"; }
  q18 -c 'CREATE DATABASE immich' >/dev/null; { echo 'CREATE TABLE asset(id int, "originalPath" text, checksum bytea, "isExternal" bool, "isOffline" bool, status text); CREATE TABLE "user"(id int); INSERT INTO "user" VALUES (1);'
    for i in $(seq 12); do echo "INSERT INTO asset VALUES ($i, '/data/upload/u1/p$i.jpg', '\\x$(sha1sum < "$TT/app/library/upload/u1/p$i.jpg" | cut -c1-40)', false, false, 'active');"; done; echo "INSERT INTO asset VALUES (13,'/mnt/ext/a.jpg','\\x00',true,false,'active');"; } | q18 -d immich
  cat > "$TT/bin/docker" <<'D'
#!/usr/bin/env bash
echo "$*" >> "$TT/docker.log"; R="$TT/rt"
case "$*" in
  "compose ps -q database") echo pgcid ;; "compose ps -q immich-server") echo srvcid ;;
  "info -f"*) echo "$TT/droot" ;; info*) ;;
  "inspect srvcid"*) echo v3.4.3 ;; *Mounts*) printf '%s\t/data\n' "$TT/app/library" ;;
  *"{{.Image}} pgcid") echo sha256:abc ;; *Config.Cmd*) echo postgres ;; *NetworkMode*) echo none ;; *State.Running*) echo true ;;
  "volume create"*) touch "$TT/vol" ;; "volume rm"*) rm -f "$TT/vol" ;; "volume inspect"*) [ -e "$TT/vol" ] ;;
  "run -d"*) pg18 "$R" start ;; "rm -f"*) [ -d "$R" ] && { pg18 "$R" stop; rm -rf "$R"; } ;; inspect*) [ -d "$R" ] ;;
  "exec pgcid"*) shift 2; c=$1; shift; "$B18/$c" -h "$TT/live" "$@" ;;
  *"/proc/1/comm") echo postgres ;;
  "exec -i"*) shift 3; [ ! -e "$TT/hang" ] || { touch "$TT/hung"; sleep 60; }; "$B18/psql" -h "$R" "${@:2}" ;;
  exec*) shift 2; c=$1; shift; "$B18/$c" -h "$R" "$@" ;;
esac
D
  o=$(job18); has "backup of a real database" "photos: 13, users: 1" "$o"
  gone18() { [ ! -e "$TT/vol" ] && [ ! -d "$TT/rt" ] && ok "$1: nothing left behind" || bad "$1: test database left behind"; }
  o=$(job18 restoretest); has "restore test passes" "restore test: ok" "$o"; has "it is recorded" BACKUP_LAST_RESTORETEST= "$(cat "$TT/state/state")"; gone18 success
  has "isolated and local only" "--network none --pull never" "$(cat "$TT/docker.log")"
  o=$(lib18 'PATH="$TT/bin:$PATH"; API_OUT=1; api_run_backup_restoretest; echo rc=$?'); has "api restore test succeeds" '"state":"succeeded"' "$o"; has "api returns 0" "rc=0" "$o"
  mv "$TT/bk/library/upload/u1/p3.jpg" "$TT/p3"; sed -i /RESTORETEST/d "$TT/state/state"; o=$(job18 restoretest); has "photo missing in the backup is found" "failed (files)" "$o"; hasnt "failure is not recorded as success" BACKUP_LAST_RESTORETEST "$(cat "$TT/state/state")"; gone18 failure
  has "failed test is an issue" "BACKUP_CORRUPT:critical" "$(lib18 bk_issues_json | json18 2>&1)"
  echo "original phot0 3" > "$TT/bk/library/upload/u1/p3.jpg"; o=$(job18 restoretest); has "wrong content is found" "failed (content)" "$o"; mv "$TT/p3" "$TT/bk/library/upload/u1/p3.jpg"
  sed "s/^TEST_RESERVE_GB=.*/TEST_RESERVE_GB=999999/" "$J" > "$TT/j2"; o=$(J="$TT/j2" job18 restoretest); has "no space: not started" "skipped (space)" "$o"
  touch "$TT/hang"; PATH="$TT/bin:$HERE/stubs:$PATH" bash "$J" restoretest >/dev/null 2>&1 & p=$!; for i in $(seq 40); do [ -e "$TT/hung" ] && break; sleep 0.5; done; kill -TERM $p; wait $p 2>/dev/null; gone18 "stopped half-way"
  pg18 "$L" stop
else echo "  skip (needs PostgreSQL 16 binaries)"; fi
echo "== backup 2.0: an empty database never pushes good sets out"
old18() { local i d; for i in 40 30 20 19 18 17; do d="$TT/bk/sets/$(date -d "$i days ago" +%Y%m%d)-031700"; mkdir -p "$d"; printf 'db=ok\nlibrary=ok\nconfig=ok\n' > "$d/manifest"; : > "$d/immich-db.sql.gz"; touch -d "$i days ago" "$d"; done; }
left18() { find "$TT/bk/sets" -mindepth 1 -maxdepth 1 -mtime +14 | wc -l; }
bk18; old18; for i in 1 2 3 4; do o=$(job18); done; eq18 "healthy: old sets expire" "$(left18)" 0
bk18; old18; dump18 0 0; for i in 1 2 3 4; do o=$(job18); done; eq18 "empty database: every old set is kept" "$(left18)" 6
bk18; old18; rm -rf "$TT/app/postgres"; dump18 0 0; o=$(job18); hasnt "no database: not a success" "rc=0" "$o"; has "and says why" "no database in" "$o"; eq18 "no database: every old set is kept" "$(left18)" 6
bk18; old18; echo "BACKUP_KEEP_BEFORE=$(date +%Y%m%d-%H%M%S)" >> "$TT/state/state"; for i in 1 2 3 4; do o=$(job18); done; eq18 "new installation: older sets are kept" "$(left18)" 6
