# shellcheck shell=bash
# Flows without questions: immich.update, immich.setup, backup.setup.
# A stateful fake machine: docker, disks, mounts and systemd live in $TT/d.
echo "== flows without questions"
F16=$(mktemp -d "$T/f16.XXXX")
cat > "$F16/docker" <<'X'
#!/usr/bin/env bash
D="$TT/d"; a="$*"; E="$TT/app/.env"
echo "docker $a [IMMICH_VERSION=${IMMICH_VERSION:-}]" >> "$FAKE_LOG"
val() { grep -m1 "^$1=" "$E" 2>/dev/null | cut -d= -f2-; }
[ -e "$D/nodocker" ] && exit 1
want="${IMMICH_VERSION:-$(val IMMICH_VERSION)}"
case "$a" in
  "info --format {{.DockerRootDir}}") echo "$TT" ;;
  info*|"compose version"*) echo ok ;;
  "compose config --services") printf 'immich-server\ndatabase\n' ;;
  "compose config --images") echo "ghcr.io/immich-app/immich-server:$want" ;;
  "compose config"*) [ ! -e "$D/badcompose" ] && [ -f docker-compose.yml ] ;;
  "compose pull"*) [ ! -e "$D/nopull" ] || exit 1; echo "$want" >> "$D/images" ;;
  "image inspect"*--format*) if [ -e "$D/label" ]; then cat "$D/label"; else i="${3##*:}"; grep -qx "$i" "$D/images" && echo "$i"; fi ;;
  "image inspect"*) i="${3##*:}"; grep -qxF "$i" "$D/images" 2>/dev/null ;;
  "compose up"*) [ ! -e "$D/noup" ] || exit 1; val IMMICH_VERSION > "$D/ver"; val IMMICH_VERSION >> "$D/ups"
      [ -e "$D/assets_after" ] && cp "$D/assets_after" "$D/assets"
      p=$(val DB_DATA_LOCATION); mkdir -p "$p"; [ -f "$p/PG_VERSION" ] || echo 14 > "$p/PG_VERSION" ;;
  "compose port"*) echo 127.0.0.1:2283 ;;
  "compose ps --status running --services") [ -e "$D/ver" ] && printf 'immich-server\ndatabase\n' ;;
  "compose ps"*immich-server*) [ -e "$D/ver" ] && echo srv ;;
  "compose ps"*database*) [ -e "$D/ver" ] && echo db ;;
  "compose logs"*) if [ -e "$D/loop" ] || [ -e "$D/worklog" ]; then date +%s%N; else echo quiet; fi ;;
  inspect*Labels*) cat "$D/ver" ;;
  inspect*RestartCount*) n=$(cat "$D/rc" 2>/dev/null || echo 0); [ -e "$D/loop" ] && echo $((n+1)) > "$D/rc"; echo "$n" ;;
  inspect*Status*) echo running ;;
  inspect*Mounts*) val UPLOAD_LOCATION; val DB_DATA_LOCATION ;;
  *pg_stat_activity*) cat "$D/busy" 2>/dev/null || echo 0 ;;
  *"FROM asset"*) cat "$D/assets" ;;
  *) exit 0 ;;
esac
X
cat > "$F16/curl" <<'X'
#!/usr/bin/env bash
a="$*"; D="$TT/d"; o=""; while [ $# -gt 0 ]; do [ "$1" = -o ] && { o="$2"; shift; }; shift; done
case "$a" in
  *releases/download/*docker-compose.yml) [ ! -e "$D/nonet" ] || exit 7; printf "services:\n  immich-server:\n    ports:\n      - '2283:2283'\n" > "$o" ;;
  *releases/download/*example.env) printf 'UPLOAD_LOCATION=./library\nDB_DATA_LOCATION=./postgres\nIMMICH_VERSION=v3\nDB_PASSWORD=postgres\nDB_USERNAME=postgres\nDB_DATABASE_NAME=immich\n' > "$o" ;;
  *ping*) [ -e "$D/ver" ] || exit 7
      n=$(cat "$D/notready" 2>/dev/null || echo 0); [ -s "$D/ups" ] || n=0
      [ "$n" -gt 0 ] && { echo $((n-1)) > "$D/notready"; exit 7; }; echo pong ;;
  *"https://github.com") printf 200 ;;
  *) exec "$HERE16/curl" $a ;;
esac
X
cat > "$F16/lsblk" <<'X'
#!/usr/bin/env bash
case "$*" in
  *-P*UUID*) cat "$TT/d/disks" ;;
  *-nrso*) d="${!#}"; d="${d##*/}"; echo "$d part"; echo "${d%[0-9]} disk" ;;
esac
X
cat > "$F16/findmnt" <<'X'
#!/usr/bin/env bash
M="$TT/d/mounts"; a="$*"; p="${!#}"
case "$a" in
  *--fstab*) awk '!/^#/{print $2}' "$TT/fstab" ;;
  "-no SOURCE /") echo /dev/sda2 ;;
  "-no SOURCE /boot"*) exit 1 ;;
  "-no SOURCE -T"*) s=$(awk -v p="$p" 'index(p"/",$1"/")==1{print $3}' "$M"); echo "${s:-/dev/sda2}" ;;
  *UUID*) awk -v p="$p" '$1==p{print $2; f=1} END{exit !f}' "$M" ;;
  *) grep -q "^$p " "$M" ;;
esac
X
printf '#!/bin/bash\ngrep -q "^${!#} " "$TT/d/mounts"\n' > "$F16/mountpoint"
cat > "$F16/mount" <<'X'
#!/usr/bin/env bash
[ -e "$TT/d/nomount" ] && exit 32
awk -v p="${!#}" '!/^#/ && $2==p {sub(/UUID=/,"",$1); print $1}' "$TT/fstab" | while read -r u; do
  d=$(grep "UUID=\"$u\"" "$TT/d/disks" | sed 's/.*PATH="\([^"]*\)".*/\1/' | head -1); echo "${!#} $u $d" >> "$TT/d/mounts"; done
X
printf '#!/bin/bash\nsed -i "\\#^$1 #d" "$TT/d/mounts"\n' > "$F16/umount"
printf '#!/bin/bash\necho "chattr $*" >> "$TT/d/sys"\n' > "$F16/chattr"
printf '#!/bin/bash\necho "----i---- x"\n' > "$F16/lsattr"
printf '#!/bin/bash\n[ -e "$TT/d/ver" ] && echo "LISTEN 0 1 $(cat "$TT/d/listen" 2>/dev/null || echo 127.0.0.1):2283 0.0.0.0:*"; [ -e "$TT/d/busyport" ] && echo "LISTEN 0 1 0.0.0.0:2283 0.0.0.0:*"; exit 0\n' > "$F16/ss"
printf '#!/bin/bash\nexit 1\n' > "$F16/snap"
printf '#!/bin/bash\n[ -e "$TT/d/nvidia" ] && echo "01:00 VGA compatible controller: NVIDIA"; exit 0\n' > "$F16/lspci"
printf '#!/bin/bash\n[ -e "$TT/d/tsip" ] && [ "$1" = ip ] && echo 100.64.0.5\n' > "$F16/tailscale"
cat > "$F16/systemctl" <<'X'
#!/usr/bin/env bash
echo "systemctl $*" >> "$TT/d/sys"
case "$*" in
  *"--quiet docker") exit 0 ;;
  "is-enabled"*|"is-active"*) [ -e "$TT/d/timer" ] ;;
  "enable --now"*) [ -e "$TT/d/notimer" ] || touch "$TT/d/timer" ;;
  "disable --now"*) rm -f "$TT/d/timer" ;;
esac
X
chmod +x "$F16"/*
export HERE16="$HERE/stubs"
UD=aaaa-data UB=bbbb-back US=cccc-sys
f16() {   # a sandbox; "empty" = Immich not installed
    fresh; mkdir -p "$TT/d" "$TT/units" "$TT/bk"; echo v3.4.1 > "$TT/d/ver"; echo 12 > "$TT/d/assets"
    sed -i 's/^IMMICH_VERSION=.*/IMMICH_VERSION=v3.4.1/' "$TT/app/.env"
    printf 'UUID=root / ext4 defaults 0 1\n# keep\tme\nUUID=x /srv  xfs   noatime 0 2\n' > "$TT/fstab"; cp "$TT/fstab" "$TT/fstab0"
    { echo 'PATH="/dev/sda2" SIZE="100G" FSTYPE="ext4" UUID="cccc-sys" TYPE="part" LABEL=""'
      echo 'PATH="/dev/sdb1" SIZE="2T" FSTYPE="ext4" UUID="aaaa-data" TYPE="part" LABEL="Ảnh \x22nhà\x22"'
      echo 'PATH="/dev/sdc1" SIZE="4T" FSTYPE="ext4" UUID="bbbb-back" TYPE="part" LABEL="BK"'
      echo 'PATH="/dev/sdd1" SIZE="1T" FSTYPE="ntfs" UUID="dddd-ntfs" TYPE="part" LABEL=""'; } > "$TT/d/disks"
    echo "$TT/bk u-1 /dev/sde1" > "$TT/d/mounts"
    echo '#!/bin/bash' > "$TT/bkscript"; chmod +x "$TT/bkscript"; touch "$TT/d/timer"
    if [ "${1:-}" = empty ]; then rm -rf "$TT/app" "$TT/d/ver" "$TT/bkscript" "$TT/d/timer"; : > "$TT/d/mounts"; echo LANG_UI=vi > "$TT/state/state"; fi
}
# api <plan|run> <action> [k=v...] ; extra bash in $PRE
api() { run 'PATH="'"$F16"':$PATH"; . "'"$HERE"'/../lib/00-api.sh"; . "'"$HERE"'/../lib/30-flows.sh"
FLOW_FSTAB="$TT/fstab"; FLOW_DATA_MOUNT="$TT/data"; FLOW_BK_SCRIPT="$TT/bkscript"; FLOW_UNIT_DIR="$TT/units"; FLOW_LOGROTATE="$TT/logrotate"; FLOW_BOOT_ID_FILE="$TT/d/boot"
FLOW_POLL_SEC=0.02; FLOW_STALL_SEC=1; sleep(){ command sleep 0.02; }
# The real function, looking for the backup script in the sandbox.
eval "$(declare -f update_preupgrade_backup | sed "s#/usr/local/bin/izz-immich-backup.sh#$TT/bkscript#")"
apt_get(){ echo "APT $*" >> "$TT/d/sys"; return 1; }
write_backup_script(){ printf "#!/bin/bash\n# %s\n" "$2" > "$TT/bkscript"; chmod +x "$TT/bkscript"; }
backup_install_units(){ touch "$TT/units/izz-immich-backup.service" "$TT/units/izz-immich-backup.timer"; }
backup_run_now(){ [ -e "$TT/d/nobackup" ] && return 1; local s=20261223-010203; mkdir -p "$TT/bk/sets/$s/config"; cp "$TT/app/.env" "$TT/app/docker-compose.yml" "$TT/bk/sets/$s/config/"
  echo x | gzip > "$TT/bk/sets/$s/immich-db.sql.gz"; printf "db=ok\nlibrary=ok\nconfig=ok\nimmich_version=%s\n" "$(cat "$TT/d/ver")" > "$TT/bk/sets/$s/manifest"
  printf "time=%s\nset=$s\nresult=ok\nuuid=u-1\n" "$(date +%s)" > "$TT/bk/.izz-last-status"; }
'"${PRE:-}"'
api_main '"$*"; }
# events -> "steps:a,b step:a:ok ... result:state"; complains about bad JSON or order
evs() { python3 -I -c '
import json,sys
L=[json.loads(x) for x in sys.stdin.read().splitlines()]
assert L and L[0]["type"]=="steps","first event is not steps"
assert L[-1]["type"]=="result" and sum(e["type"]=="result" for e in L)==1,"result must be last and single"
out=[]
for e in L:
    k=e["type"]
    if k=="steps": out.append("steps:"+",".join(s["id"] for s in e["steps"]))
    elif k=="step": out.append("step:%s:%s"%(e["id"],e["state"]))
    elif k=="no_return": out.append("no_return")
    elif k=="result": out.append("result:"+e["state"]); out.append(e["detail"]["en"])
print(" ".join(out))' <<< "$1" 2>&1; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: got '$2', expected '$3'"; fi; }
st() { grep -m1 "^$1=" "$TT/state/state" | cut -d= -f2-; }
pin() { grep -m1 '^IMMICH_VERSION=' "$TT/app/.env" | cut -d= -f2; }
export FAKE_TAGS="v3.4.0 v3.4.3 v3.5.0 v4.0.1 v5.0.0"

UPD="run immich.update version=v3.4.3"
f16; o=$(api plan immich.update version=v3.4.3); has "update: plan" '"risk":"high"' "$o"; python3 -I -c 'import json,sys;json.loads(sys.argv[1])' "$o" && ok "update: plan is one JSON" || bad "plan JSON" "$o"; hasnt "update: plan pulls nothing" "pull" "$(cat "$TT/docker.log")"
f16; o=$(evs "$(api $UPD)"); has "update succeeds" "result:succeeded" "$o"; has "update: no_return right after start begins" "step:start:run no_return step:start:ok" "$o"
eq "update: version runs" "$(cat "$TT/d/ver")" v3.4.3; eq "update: marker cleared" "$(st UPDATE_IN_PROGRESS)" ""; eq "update: pinned" "$(pin)" v3.4.3
refuse() { # <name> <code> <args...>
    local n="$1" c="$2" p; shift 2; p=$(api plan "$@"); has "$n: plan refuses" "\"error\":\"$c\"" "$p"
    p=$(evs "$(api run "$@")"); has "$n: run fails" "result:failed" "$p"; has "$n: run names $c" "$c" "$p"; hasnt "$n: nothing started" " up -d" "$(cat "$TT/docker.log")"; }
f16; refuse "update to v5" MAJOR_NOT_SUPPORTED immich.update version=v5.0.0
f16; refuse "downgrade" DOWNGRADE_REFUSED immich.update version=v3.4.0
f16; refuse "unknown release" RELEASE_NOT_FOUND immich.update version=v3.4.9
f16; refuse "unknown argument" BAD_ARGUMENT immich.update version=v3.4.3 path=x
f16; echo "$TT/bk other /dev/sde1" > "$TT/d/mounts"; refuse "wrong backup disk" BACKUP_DISK_OFFLINE immich.update version=v3.4.3
f16; rm "$TT/bkscript"; refuse "no backup" BACKUP_REQUIRED immich.update version=v3.4.3
f16; touch "$TT/d/nodocker"; refuse "docker down" DOCKER_DOWN immich.update version=v3.4.3
f16; printf 'UPDATE_IN_PROGRESS=1\nUPDATE_STAGE=verify_failed\nUPDATE_TARGET_VERSION=v3.5.0\n' >> "$TT/state/state"; refuse "open update" UPDATE_UNVERIFIED immich.update version=v3.4.3
before() { eq "$1: pin untouched" "$(pin)" v3.4.1; eq "$1: no marker" "$(st UPDATE_IN_PROGRESS)" ""; hasnt "$1: nothing started" " up -d" "$(cat "$TT/docker.log")"; hasnt "$1: no point of no return" no_return "$o"; has "$1: failed" "result:failed" "$o"; }
f16; touch "$TT/d/nobackup"; o=$(evs "$(api $UPD)"); before "backup fails"
f16; touch "$TT/d/nopull"; o=$(evs "$(api $UPD)"); before "pull fails"
f16; echo v3.4.1 > "$TT/d/label"; o=$(evs "$(api $UPD)"); before "compose ignores the version"; has "compose ignores the version: named" IMAGE_MISMATCH "$o"
f16; o=$(PRE='state_set(){ [ "$1$2" = UPDATE_STAGEstarting ] && return 1; state_write_pairs "$1" "$2"; };' api $UPD); o=$(evs "$o"); before "state not writable"
f16; o=$(PRE='refuse_unsafe_db_start(){ return 1; };' api $UPD); o=$(evs "$o"); before "database guard"
f16; exec 6>"$TT/op.lock"; flock 6; o=$(evs "$(api $UPD)"); exec 6>&-; before "lock busy"
open() { eq "$1: target stays pinned" "$(pin)" v3.4.3; eq "$1: marker stays" "$(st UPDATE_IN_PROGRESS)$(st UPDATE_STAGE)" 1verify_failed; has "$1: verify_failed" "result:verify_failed" "$o"; has "$1: $2" "$2" "$o"; }
f16; touch "$TT/d/noup"; o=$(evs "$(api $UPD)"); open "start fails" START_FAILED
f16; echo 99999 > "$TT/d/notready"; o=$(evs "$(api $UPD)"); open "silent migration" NO_PROGRESS
f16; echo 99999 > "$TT/d/notready"; touch "$TT/d/loop"; o=$(evs "$(api $UPD)"); open "crash loop" CRASHING
f16; echo 3 > "$TT/d/assets_after"; o=$(evs "$(api $UPD)"); open "photos lost" ASSETS_LOST
f16; echo 60 > "$TT/d/notready"; echo 1 > "$TT/d/busy"; s=$(date +%s); o=$(PRE='FLOW_STALL_SEC=1; sleep(){ command sleep 0.03; };' api $UPD); o=$(evs "$o"); [ $(( $(date +%s) - s )) -ge 2 ] && ok "long migration outlasted the stall limit" || bad "migration case too short"; has "database at work counts as progress" "result:succeeded" "$o"
f16; echo 99999 > "$TT/d/notready"; o=$(api $UPD); rm "$TT/d/notready"; : > "$TT/docker.log"; o=$(evs "$(api $UPD)"); has "late migration: second run verifies" "steps:check,verify" "$o"; has "late migration: succeeds" "result:succeeded" "$o"; hasnt "late migration: nothing restarted" " up -d" "$(cat "$TT/docker.log")"
f16; sed -i 's/^IMMICH_VERSION=.*/IMMICH_VERSION=v3.4.3/' "$TT/app/.env"; printf 'UPDATE_IN_PROGRESS=1\nUPDATE_STAGE=prepared\nUPDATE_FROM_VERSION=v3.4.1\nUPDATE_TARGET_VERSION=v3.4.3\n' >> "$TT/state/state"; touch "$TT/d/nopull"; o=$(evs "$(api $UPD)"); before "killed before the start, then retried"

BKS="run backup.setup disk=$UB"
f16; o=$(evs "$(api $BKS)"); has "backup.setup succeeds" "result:succeeded" "$o"; has "backup.setup: fstab by UUID, nofail" "UUID=$UB $TT/bk ext4 defaults,nofail" "$(cat "$TT/fstab")"; eq "backup.setup: other fstab lines unchanged" "$(grep -v "$TT/bk" "$TT/fstab")" "$(cat "$TT/fstab0")"; eq "backup.setup: remembered" "$(st BACKUP_UUID)" $UB
cp "$TT/fstab" "$TT/f1"; o=$(evs "$(api $BKS)"); has "backup.setup twice" "result:succeeded" "$o"; cmp -s "$TT/fstab" "$TT/f1" && ok "second run leaves fstab alone" || bad "fstab changed"
f16; refuse "system disk" DISK_IS_SYSTEM backup.setup disk=$US
f16; refuse "ntfs disk" DISK_FORMAT backup.setup disk=dddd-ntfs
f16; refuse "missing disk" DISK_NOT_FOUND backup.setup disk=eeee-none
f16; echo "$TT/app/library $UB /dev/sdc1" >> "$TT/d/mounts"; refuse "photo disk" DISK_HAS_DATA backup.setup disk=$UB
f16; sed -n 3p "$TT/d/disks" | sed 's/sdc1/sdf1/' >> "$TT/d/disks"; refuse "cloned disk" DISK_AMBIGUOUS backup.setup disk=$UB
undone() { cmp -s "$TT/fstab" "$TT/fstab0" && ok "$1: fstab is back" || bad "$1: fstab" "$(cat "$TT/fstab")"; eq "$1: old disk remembered" "$(st BACKUP_UUID)" u-1; has "$1: failed" "result:failed" "$o"; [ -e "$TT/d/timer" ] && ok "$1: old schedule still on" || bad "$1: schedule lost"; }
f16; echo "UUID=u-1 $TT/bk ext4 defaults,nofail 0 2" >> "$TT/fstab"; cp "$TT/fstab" "$TT/fstab0"; o=$(PRE='flow_mount_ok(){ flow_err MOUNT_FAILED x x; };' api $BKS); o=$(evs "$o"); undone "mount check fails"; has "mount check fails: old disk mounted again" "$TT/bk u-1" "$(cat "$TT/d/mounts")"
f16; touch "$TT/d/nomount"; : > "$TT/d/mounts"; o=$(evs "$(api $BKS)"); undone "mount fails"
f16; o=$(PRE='write_backup_script(){ return 1; };' api $BKS); : ; echo "UUID=u-1 $TT/bk ext4 d 0 2" >/dev/null; has "job fails: reported" BACKUP_JOB "$(evs "$o")"
f16; mkdir -p "$TT/bk/sets/20250101-000000/config"; echo DB_PASSWORD=other > "$TT/bk/sets/20250101-000000/config/.env"; o=$(evs "$(api $BKS)"); has "sets of another installation are not mixed" BACKUP_DISK_HAS_SETS "$o"; [ -e "$TT/bk/sets/20250101-000000/config/.env" ] && ok "foreign set still there" || bad "foreign set gone"

SET="run immich.setup disk=$UD backup=$UB remote=none"
inst() { eq "$1: photos on the chosen disk" "$(grep -m1 ^UPLOAD_ "$TT/app/.env")" "UPLOAD_LOCATION=$TT/data/immich/library"; has "$1: loopback only" "'127.0.0.1:2283:2283'" "$(cat "$TT/app/docker-compose.yml")"; eq "$1: pinned" "$(pin)" "${2:-v3.5.0}"; eq "$1: no open setup" "$(st SETUP_STAGE)" ""; }
f16 empty; o=$(api plan immich.setup disk=$UD backup=$UB remote=none); has "setup: plan" '"risk":"high"' "$o"; [ ! -e "$TT/app" ] && cmp -s "$TT/fstab" "$TT/fstab0" && ok "setup: plan changes nothing" || bad "plan changed something"
f16 empty; o=$(evs "$(api $SET)"); has "setup succeeds" "result:succeeded" "$o"; has "setup: steps" "steps:check,docker,disk,config,pull,start,verify,backup" "$o"; inst setup
has "setup: disk before docker, nofail" "UUID=$UD $TT/data ext4 defaults,nofail,nosuid,nodev,x-systemd.device-timeout=30s,x-systemd.before=docker.service 0 2" "$(cat "$TT/fstab")"; has "setup: empty mountpoint is locked" "chattr +i $TT/data" "$(cat "$TT/d/sys")"; eq "setup: backup on" "$(st BACKUP_UUID)" $UB
hasnt "setup: no format, no apt" APT "$(cat "$TT/d/sys")"; cp "$TT/app/.env" "$TT/e1"; o=$(evs "$(api $SET)"); has "setup again is refused" ALREADY_INSTALLED "$o"; cmp -s "$TT/app/.env" "$TT/e1" && ok "setup again changes nothing" || bad ".env changed"
f16 empty; o=$(evs "$(api run immich.setup disk=system)"); has "setup on the system disk" "result:succeeded" "$o"; cmp -s "$TT/fstab" "$TT/fstab0" && ok "system disk: fstab untouched" || bad "fstab changed"
f16 empty; refuse "one disk for both" DISK_HAS_DATA immich.setup disk=$UD backup=$UD
f16 empty; touch "$TT/d/busyport"; refuse "port busy" PORT_BUSY immich.setup disk=system
f16 empty; mkdir -p "$TT/app"; echo x > "$TT/app/mine"; refuse "folder in use" FOLDER_NOT_EMPTY immich.setup disk=system
f16 empty; o=$(FAKE_BKFREE=4 api run immich.setup disk=system); has "system disk full" DISK_FULL "$(evs "$o")"
resume() { local p; p=$(grep -m1 ^DB_PASSWORD "$TT/app/.env" 2>/dev/null); rm -f "$TT/d/"{nonet,nopull,noup,notready}; o=$(evs "$(api $SET)"); has "$1: second run finishes" "result:succeeded" "$o"; [ -z "$p" ] || eq "$1: password kept" "$(grep -m1 ^DB_PASSWORD "$TT/app/.env")" "$p"; inst "$1"; }
f16 empty; touch "$TT/d/nonet"; o=$(evs "$(api $SET)"); has "download fails" DOWNLOAD_FAILED "$o"; resume "after a failed download"
f16 empty; touch "$TT/d/nopull"; o=$(evs "$(api $SET)"); has "pull fails" PULL_FAILED "$o"; o=$(evs "$(api run immich.setup disk=system)"); has "another disk half-way is refused" SETUP_OTHER_DISK "$o"; resume "after a failed pull"
f16 empty; touch "$TT/d/noup"; o=$(evs "$(api $SET)"); has "start fails" START_FAILED "$o"; resume "after a failed start"
f16 empty; echo 99999 > "$TT/d/notready"; o=$(evs "$(api $SET)"); has "no answer" "result:verify_failed" "$o"; resume "after no answer"
f16 empty; echo 99999 > "$TT/d/notready"; o=$(api $SET); rm -rf "$TT/app/postgres" "$TT/d/notready"; : > "$TT/docker.log"; o=$(evs "$(api $SET)"); has "database vanished between runs" DB_MISSING "$o"; hasnt "no empty database is created" " up -d" "$(cat "$TT/docker.log")"
f16 empty; echo 0.0.0.0 > "$TT/d/listen"; o=$(evs "$(api $SET)"); has "open to the LAN is not a success" LAN_EXPOSED "$o"
f16 empty; mkdir -p "$TT/data/immich/library/upload"; echo "$TT/data $UD /dev/sdb1" > "$TT/d/mounts"; o=$(evs "$(api $SET)"); has "old library is not adopted" LIBRARY_NOT_EMPTY "$o"
f16 empty; touch "$TT/d/notimer"; o=$(evs "$(api $SET)"); has "backup part fails: said so" "step:backup:fail result:verify_failed" "$o"; rm "$TT/d/notimer"; o=$(evs "$(api $SET)"); has "only the open part runs again" "steps:check,backup " "$o"; has "and finishes" "result:succeeded" "$o"
f16 empty; o=$(PRE='api_run_tailscale_up(){ ev_steps a b c d e; ev_link https://login.tailscale.com/a/x v e; touch "$TT/d/tsip"; ev_result succeeded a b; };' api run immich.setup disk=system remote=tailscale); has "tailscale: link passes through" login.tailscale.com "$o"; has "tailscale: one result" "step:tailscale:ok result:succeeded" "$(evs "$o")"
f16 empty; o=$(PRE='api_run_tailscale_up(){ return 1; };' api run immich.setup disk=system remote=tailscale); has "tailscale: not signed in" "step:tailscale:fail result:verify_failed" "$(evs "$o")"
NV='install_nvidia_stack(){ echo driver >> "$TT/d/sys"; };'
f16 empty; touch "$TT/d/nvidia"; echo b1 > "$TT/d/boot"; o=$(PRE="$NV" api $SET); has "nvidia: restart needed" "result:needs_reboot" "$(evs "$o")"; eq "nvidia: terminal resume keeps the configuration" "$(st PENDING_WORKFLOW)$(st PENDING_MODE)" setupadopt
o=$(PRE="$NV" api $SET); has "nvidia: same boot asks again" "result:needs_reboot" "$(evs "$o")"; eq "nvidia: driver installed once" "$(grep -cx driver "$TT/d/sys")" 1
echo b2 > "$TT/d/boot"; o=$(PRE="$NV" api $SET); has "nvidia: driver still dead after the restart: CPU, and said so" "GPU_DRIVER" "$(evs "$o")"; inst "nvidia"; eq "nvidia: nothing pending" "$(st PENDING_WORKFLOW)" ""

# The same mount code on a real filesystem (needs loop devices).
f16 empty; truncate -s 40M "$TT/a.img"; mkfs.ext4 -q "$TT/a.img" 2>/dev/null; L=$(losetup -f --show "$TT/a.img" 2>/dev/null) || L=""
if [ -n "$L" ]; then U=$(blkid -s UUID -o value "$L")
    o=$(PATH="$HERE/stubs:$PATH" bash -c 'source "'"$T"'/lib.sh"; . "'"$HERE"'/../lib/00-api.sh"; . "'"$HERE"'/../lib/30-flows.sh"; findmnt(){ /usr/bin/findmnt "$@"; }; systemctl(){ :; }; WORK_DIR="$TT"; FLOW_FSTAB="$TT/fstab"
        flow_mount_disk '"$U"' "$TT/real" ext4 defaults,nofail "" data; echo "rc=$?"; mountpoint -q "$TT/real" && echo MOUNTED
        flow_mount_undo; echo "undo=$?"; [ -e "$TT/real" ] || echo GONE' 2>&1)
    has "real disk: mounted and writable" "rc=0"$'\n'MOUNTED "$o"; has "real disk: undone" "undo=0"$'\n'GONE "$o"; cmp -s "$TT/fstab" "$TT/fstab0" && ok "real disk: fstab is back" || bad "real disk: fstab" "$(cat "$TT/fstab")"
    umount "$TT/real" 2>/dev/null; chattr -i "$TT/real" 2>/dev/null; losetup -d "$L"
else echo "  skip real disk (no loop devices)"; fi
unset FAKE_TAGS PRE HERE16
