# shellcheck shell=bash
# Status JSON and issue detectors (lib/10-issues.sh). Every code is checked in
# three states: broken, healthy, not measurable. Sourced by tests/unit.sh.
echo "== status json"

# Own command stubs: every answer can be switched to "broken" or "no answer".
iss_box() {
    fresh; mkdir -p "$TT/stubs" "$TT/run" "$TT/uuid" "$TT/app/library/upload/u1"
    touch "$TT/uuid/u-1" "$TT/uuid/d-1" "$TT/app/library/upload/u1/a.jpg"
    printf 'DB_USERNAME=postgres\nDB_DATABASE_NAME=immich\n' >> "$TT/app/.env"
    cat > "$TT/stubs/docker" <<'X'
#!/usr/bin/env bash
a="$*"; svc="immich-server immich-machine-learning redis database"
echo "docker $a" >> "$FAKE_LOG"
case "${S_DOCKER:-up}" in
  hang) sleep 20 ;;
  down) case "$a" in "compose config --services") ;; *) echo "Cannot connect to the Docker daemon" >&2; exit 1 ;; esac ;;
esac
run="${S_RUN-$svc}"
case "$a" in
  info*) echo ok ;;
  "compose config --services") [ "${S_COMPOSE:-ok}" = ok ] || exit 15; printf '%s\n' $svc ;;
  "compose config"*) exit 1 ;;
  "compose port"*) echo "127.0.0.1:2283" ;;
  "compose ps --status running --services") [ "${S_PS:-ok}" = ok ] || exit 1; [ -z "$run" ] || printf '%s\n' $run ;;
  "compose ps --format"*) for s in $run; do h=healthy; [ "$s" = "${S_SICK:-}" ] && h=unhealthy; echo "$s $h"; done ;;
  "compose ps --all -q immich-server") echo id-immich-server ;;
  "compose ps -aq") for s in $svc; do echo "id-$s"; done ;;
  "compose ps -q "*|"compose ps -aq "*) echo "id-${a##* }" ;;
  inspect*image.version*) echo "${S_VERSION:-v3.4.3}" ;;
  inspect*RestartCount*) [ "${S_INSPECT:-ok}" = ok ] || exit 1
      for s in $svc; do st=running; grep -qw "$s" <<< "$run" || st=exited; n=0; at=2026-01-01T00:00:00.5Z
        [ "$s" = database ] && { n="${S_RESTARTS:-0}"; [ -n "${S_YOUNG:-}" ] && at=$(date -u -d '-5 sec' +%FT%T.5Z); [ -n "${S_RESTARTING:-}" ] && st=restarting; }
        echo "$s|id-$s|$n|$st|1|$at"; done ;;
  exec*FROM\ asset) [ "${S_DB:-ok}" = ok ] || exit 1; echo "${S_ASSETS:-48212}" ;;
  exec*user*) [ "${S_DB:-ok}" = ok ] || exit 1; echo "${S_USERS:-2}" ;;
  exec*) exit 1 ;;
  logs*) echo "FATAL: could not write file: No space left on device user a.b@mail.example.com" ;;
  "network ls -q") echo n1 ;;
  "network inspect"*) echo 172.18.0.0/16 ;;
  "ps --format"*) printf '%s' "${S_APPS:-}" ;;
  *) exit 0 ;;
esac
X
    cat > "$TT/stubs/curl" <<'X'
#!/usr/bin/env bash
case "$*" in
  *github.com*) echo "$*" >> "$TT/github"; [ "${S_GITHUB:-ok}" = ok ] || exit 7 ;;
esac
case "$*" in
  *matching-refs/tags/v3.*) printf '{"ref": "refs/tags/v3.4.3"},\n{"ref": "refs/tags/v3.4.4"},\n' ;;
  *releases/tag/*) printf 200 ;;
  *releases/latest*) printf 'https://github.com/dhd-voz/izz-immich/releases/tag/v9.9.9' ;;
  *ping*) case "${S_PING:-yes}" in yes) echo '{"res":"pong"}' ;; hang) sleep 20 ;; *) exit 7 ;; esac ;;
  *server/config*) [ "${S_PING:-yes}" = yes ] && printf '{"isInitialized":%s,"x":1}' "${S_INIT:-true}" || exit 7 ;;
  *) exit 7 ;;
esac
X
    cat > "$TT/stubs/df" <<'X'
#!/usr/bin/env bash
[ "${S_DF:-ok}" = ok ] || exit 1
p="${!#}"
case "$*" in
  *avail,target*) printf 'Avail Mounted on\n %sG %s\n' "${S_FREE:-200}" "${S_WHERE:-/}" ;;
  *output=size*) printf 'Size\n 480G\n' ;;
  *output=avail*) case "$p" in */bk) [ "${S_BKDF:-ok}" = ok ] || exit 1; printf 'Avail\n %sG\n' "${S_BKFREE:-900}" ;; *) printf 'Avail\n %sG\n' "${S_FREE:-200}" ;; esac ;;
  *) exit 1 ;;
esac
X
    # The swap of the machine that runs the tests must not count as a system disk here.
    printf '#!/bin/sh\nexit 0\n' > "$TT/stubs/swapon"; chmod 755 "$TT/stubs/swapon"
    cat > "$TT/stubs/findmnt" <<'X'
#!/usr/bin/env bash
# S_FSTAB: a data mountpoint listed in fstab (UUID d-1); S_MOUNTED: its UUID now
[ "${S_FINDMNT:-ok}" = ok ] || exit 127
case "$*" in
  *--fstab*TARGET*) echo /; [ -z "${S_FSTAB:-}" ] || echo "$S_FSTAB" ;;
  *--fstab*SOURCE*) echo UUID=d-1 ;;
  *UUID*/bk) [ "${S_BKUUID-u-1}" = "" ] && exit 1; echo "${S_BKUUID-u-1}" ;;
  *UUID*) case "$*" in *"${S_FSTAB:-@none@}"*) [ -n "${S_MOUNTED-d-1}" ] || exit 1; echo "${S_MOUNTED-d-1}" ;; *) echo r-1 ;; esac ;;
  *-M*) [ -n "${S_MOUNTED-d-1}" ] ;;
  *TARGET*) echo / ;;
  *SOURCE*) echo /dev/sda2 ;;
esac
X
    cat > "$TT/stubs/lsblk" <<'X'
#!/usr/bin/env bash
[ "${S_LSBLK:-ok}" = ok ] || exit 1
case "$*" in
  *-J*) cat <<'J'
{"blockdevices":[
 {"name":"sda","path":"/dev/sda","size":515396075520,"fstype":null,"uuid":null,"label":null,"type":"disk","mountpoints":[null],"fsavail":null,"model":"NVMe X","tran":"nvme","children":[
  {"name":"sda1","path":"/dev/sda1","size":1073741824,"fstype":"vfat","uuid":"ESP","label":null,"type":"part","mountpoints":["/boot/efi"],"fsavail":"1","model":null,"tran":null},
  {"name":"sda2","path":"/dev/sda2","size":514322333696,"fstype":"ext4","uuid":"r-1","label":null,"type":"part","mountpoints":["/"],"fsavail":"229780750336","model":null,"tran":null},
  {"name":"sda3","path":"/dev/sda3","size":90000000000,"fstype":"ext4","uuid":"h-1","label":"home","type":"part","mountpoints":["/home"],"fsavail":"80000000000","model":null,"tran":null}]},
 {"name":"sdb","path":"/dev/sdb","size":4000787030016,"fstype":null,"uuid":null,"label":null,"type":"disk","mountpoints":[null],"fsavail":null,"model":"Elements","tran":"usb","children":[
  {"name":"sdb1","path":"/dev/sdb1","size":4000785104896,"fstype":"ext4","uuid":"u-1","label":"Ổ \"ảnh\" 'nhà'\nhai dòng","type":"part","mountpoints":["/mnt/immich-backup"],"fsavail":"966367641600","model":null,"tran":null}]},
 {"name":"sdc","path":"/dev/sdc","size":2000398934016,"fstype":"xfs","uuid":"f-1","label":"moi","type":"disk","mountpoints":[null],"fsavail":null,"model":"SSD","tran":"sata"},
 {"name":"sdd","path":"/dev/sdd","size":64000000000,"fstype":"ntfs","uuid":"n-1","label":"USB","type":"disk","mountpoints":[null],"fsavail":null,"model":"Stick","tran":"usb"},
 {"name":"mmcblk0boot0","path":"/dev/mmcblk0boot0","size":4194304,"fstype":null,"uuid":null,"label":null,"type":"disk","mountpoints":[null],"fsavail":null,"model":null,"tran":"mmc"},
 {"name":"mmcblk1","path":"/dev/mmcblk1","size":64000000000,"fstype":null,"uuid":null,"label":null,"type":"disk","mountpoints":[null],"fsavail":null,"model":null,"tran":"mmc"}]}
J
  ;;
  *-P*PATH*) printf 'PATH="/dev/sda2" SIZE="480G" FSTYPE="ext4" UUID="r-1" TYPE="part"\nPATH="/dev/sdb1" SIZE="4T" FSTYPE="ext4" UUID="u-1" TYPE="part"\nPATH="/dev/sdc" SIZE="2T" FSTYPE="xfs" UUID="f-1" TYPE="disk"\n' ;;
  *-nrso*) case "${!#}" in *sda*) echo "sda disk" ;; *sdb*) echo "sdb disk" ;; *) echo "sdc disk" ;; esac ;;
esac
X
    cat > "$TT/stubs/systemctl" <<'X'
#!/usr/bin/env bash
[ "${S_SYSTEMCTL:-ok}" = ok ] || { sleep 20; exit 1; }
case "$*" in
  *is-enabled*backup*) [ "${S_TIMER:-on}" != off ] ;;
  *is-active*backup*) [ "${S_TIMER:-on}" = on ] ;;
  *"show -p Result"*) echo success ;;
  *NextElapse*) date -d '+3 hours' '+%a %F %T %Z' ;;
esac
X
    cat > "$TT/stubs/tailscale" <<'X'
#!/usr/bin/env bash
case "${S_TS:-up}" in hang) sleep 20 ;; dead) echo "failed to connect to local tailscaled" >&2; exit 1 ;; esac
st=Running; key=true; [ "${S_TS:-up}" = stopped ] && st=Stopped; [ "${S_TS:-up}" = new ] && { st=NeedsLogin; key=false; }
case "$*" in
  "ip -4") [ $st = Running ] && echo 100.64.0.1 ;;
  "status --json") printf '{"BackendState": "%s", "HaveNodeKey": %s, "Self": {"DNSName": "box.tail1.ts.net.", "Online": %s, "KeyExpiry": "%s"}, "Peer": {"a": {"OS": "iOS"}, "b": {"OS": "windows"}}}' "$st" "$key" "${S_ONLINE:-true}" "$(date -u -d "+${S_KEYDAYS:-90} days" +%FT%TZ)" ;;
  "serve status") [ "${S_SERVE:-2283}" = fail ] && exit 1; [ "${S_SERVE:-2283}" = none ] && { echo "No serve config"; exit 0; }
      printf 'https://box.tail1.ts.net (tailnet only)\n|-- / proxy http://127.0.0.1:%s\n' "${S_SERVE:-2283}" ;;
esac
X
    cat > "$TT/stubs/ss" <<'X'
#!/usr/bin/env bash
[ "${S_SS:-ok}" = ok ] || exit 1
case "$*" in *2283*) echo "LISTEN 0 4096 ${S_BIND:-127.0.0.1}:2283 0.0.0.0:*" ;; esac
X
    printf '#!/bin/sh\n[ "${S_LSPCI:-ok}" = ok ] || exit 1\necho "${S_GPU:-00:02.0 VGA compatible controller: Matrox}"\n' > "$TT/stubs/lspci"
    printf '#!/bin/sh\necho "Status: ${S_UFW:-active}"\n' > "$TT/stubs/ufw"
    printf '#!/bin/sh\ncase "$*" in *"link show tailscale0"*) exit 0 ;; *route*) echo "1.1.1.1 via 192.168.1.1 dev eth0 src 192.168.1.20 uid 0" ;; esac\n' > "$TT/stubs/ip"
    printf '#!/bin/sh\nexit 1\n' > "$TT/stubs/nvidia-smi"
    chmod 755 "$TT"/stubs/*
    mkdir -p "$TT/bk/sets/20261222-031700"
    printf 'set=20261222-031700\nimmich_version=v3.4.3\ndb=ok\nlibrary=ok\nconfig=ok\nassets=48170\n' > "$TT/bk/sets/20261222-031700/manifest"
}
ISS_LOAD='PATH="$TT/stubs:$PATH"; . "'"$HERE"'/../lib/00-api.sh"; . "'"$HERE"'/../lib/10-issues.sh"; ISS_RUN_DIR="$TT/run"; ISS_BY_UUID="$TT/uuid"; '
ISS_ACTIONS='for a in docker.start:low immich.start:low immich.repair:medium disk.clean:medium data.mount:medium backup.run:low backup.mount:low backup.timer:low backup.setup:medium immich.update:high tailscale.up:low tailscale.serve:medium tool.update:high system.update:high; do api_register ${a%:*} ${a#*:}; done; '
# st [extra bash] : one status call; JSON in $J, milliseconds in $MS. The time
# budget is wide, so that a busy test machine does not turn facts into "unknown";
# BUDGET=3600 gives the real one, for the speed cases.
st() {
    local t0; t0=$(date +%s%N)
    J=$(run "$ISS_LOAD$ISS_ACTIONS ISS_BUDGET_MS=${BUDGET:-20000}; ${1:-} status_json")
    MS=$(( ($(date +%s%N) - t0) / 1000000 ))
}
q()   { python3 -I -c 'import json,sys
s=json.loads(sys.argv[1]); I={i["code"]:i for i in s["issues"]}; C=[i["code"] for i in s["issues"]]
print(eval(sys.argv[2], {"s":s,"I":I,"C":C}))' "$J" "$1" 2>&1; }
is()  { local r; r=$(q "$2"); if [ "$r" = "$3" ]; then ok "$1"; else bad "$1 (got: $r, want: $3)" "$(q '(s["overall"], C)')"; fi; }
hit() { is "$2 -> $1" "'$1' in C" True; }
no()  { is "$2 -> no $1" "'$1' in C" False; }
fast() { if [ "$MS" -lt 5000 ]; then ok "$1: answered in $MS ms"; else bad "$1: too slow, $MS ms"; fi; }

# db_start_state comes with the database start guard; without it: not known.
if grep -q '^db_start_state()' "$T/lib.sh"; then GUARD=yes; else GUARD=no; fi
iss_box; echo BACKUP_LAST_VERIFY=1798000000 >> "$TT/state/state"; st
if [ $GUARD = no ]; then is "without the start guard: not known" 'C' "['DATA_MOUNT_MISSING_UNKNOWN', 'RESTORE_INTERRUPTED_UNKNOWN']"
elif o=$(python3 -I - "$J" 2>&1 <<'P'
import json, sys
s = json.loads(sys.argv[1])
def T(x): assert isinstance(x, dict) and set(x) == {"vi", "en"} and all(isinstance(v, str) and v for v in x.values()), x
for k in "schema measured_at tool_version installed overall host parts metrics immich backup updates issues links disks pending".split(): assert k in s, k
assert s["schema"] == 1 and s["installed"] is True and s["overall"] == "ok", (s["overall"], [i["code"] for i in s["issues"]])
assert set(s["parts"]) == {"phone", "net", "immich", "disk", "backup"}
for p in s["parts"].values(): T(p["fact"]); assert p["state"] == "ok", s["parts"]
assert s["immich"] == {"version": "v3.4.3", "assets": 48212, "running": 4, "required": 4, "port": 2283, "admin_exists": True}, s["immich"]
assert s["metrics"]["disk_free_gb"] == 200 and s["metrics"]["disk_total_gb"] == 480 and s["metrics"]["backup_free_gb"] == 900
b = s["backup"]; assert b["enabled"] is True and b["last_ok_at"] > 1e9 and b["next_at"] > s["measured_at"]
assert b["sets"] == [{"id": "20261222-031700", "at": b["sets"][0]["at"], "version": "v3.4.3", "assets": 48170, "state": "ok"}], b["sets"]
assert b["disk_label"] == "Ổ \"ảnh\" 'nhà'\nhai dòng", b["disk_label"]
D = {d["uuid"]: d for d in s["disks"]}
assert (D["r-1"]["use"], D["r-1"]["ok_for"]) == ("system", ["data"]), D
assert (D["u-1"]["use"], D["u-1"]["ok_for"]) == ("backup", ["backup"]), D
assert (D["f-1"]["use"], D["f-1"]["ok_for"], D["f-1"]["free_gb"]) == ("free", ["data", "backup"], None), D
assert (D["h-1"]["use"], D["h-1"]["ok_for"]) == ("system", []), D
assert D["n-1"]["ok_for"] == [] and "ESP" not in D
assert [(d["name"], d["label"], d["health"], d["state"]) for d in s["drives"]] == [("sda", "NVMe X", None, "ok"), ("sdc", "SSD", None, "ok")], s["drives"]        # sda and sdc; not the backup disk, not the USB stick, not the memory card, not the eMMC boot area
assert b["disk_present"] is True, b
assert {"id": "immich", "url": "https://box.tail1.ts.net"} in s["links"] and not [l for l in s["links"] if l["id"] in ("beszel", "dockhand")]
assert [u["id"] for u in s["updates"]] == ["immich", "ubuntu", "docker", "tailscale", "tool"] and all(type(u["checked"]) is bool for u in s["updates"]), s["updates"]
assert (b["last_verify_at"], b["last_restoretest_at"]) == (1798000000, None)
assert s["issues"] == [], s["issues"]
P
); then ok "healthy machine: valid Status, nothing invented"; else bad "healthy machine" "$o"; fi

# The health of the disks. sda is the main disk, sdc another one, sdb the backup disk.
# A line of the cache: name, time, which disk, JSON. AGE: seconds. WHO: another identity.
said() { printf '%s\t%s\t%s\t%s\n' "$1" "$(( $(date +%s) - ${AGE:-0} ))" "${WHO:-$(cat /proc/sys/kernel/random/boot_id):7}" "$2"; }
ata()  { said "$1" '{"serial_number":"S'"$1"'","smart_status":{"passed":'"$2"'},"ata_smart_attributes":{"table":[{"id":197,"name":"Current_Pending_Sector","raw":{"value":'"$3"'}},{"id":198,"name":"Offline_Uncorrectable","raw":{"value":'"${4:-0}"'}},{"id":5,"name":"Reallocated_Sector_Ct","when_failed":"'"${5:-}"'","flags":{"prefailure":true},"raw":{"value":0}}]}}'; }
nvme() { said "$1" '{"serial_number":"S'"$1"'","smart_status":{"passed":'"$2"'},"nvme_smart_health_information_log":{"critical_warning":'"$3"',"media_errors":'"$4"',"percentage_used":'"$5"'}}'; }
smart_box() { iss_box; mkdir -p "$TT"/sys/{sda,sdb,sdc,loop0}/device; echo 7 | tee "$TT"/sys/sd{a,b,c}/diskseq > /dev/null; echo running | tee "$TT"/sys/sd{a,b,c}/device/state > /dev/null; }
no_ctl='ISS_SYS_BLOCK="$TT/sys"; iss_missing(){ [ "$1" = smartctl ] || ! type -P "$1" >/dev/null; };'
smart_is() { smart_box; cat > "$TT/state/smart.cache"; st "$no_ctl"; }
bays='([(d["health"], d["state"]) for d in s["drives"]], s["parts"]["disk"]["state"], s["parts"]["backup"]["state"], C)'
smart_is < <(nvme sda true 0 0 3; ata sdc true 0; ata sdb true 0);    is "healthy disks" "$bays" "([('ok', 'ok'), ('ok', 'ok')], 'ok', 'ok', [])"
smart_is < <(nvme sda true 0 0 3; ata sdc false 0);    is "the part names the disk" 's["parts"]["disk"]["fact"]["en"]' "disk 2 is failing"; is "a failing second disk: its own bay, not the main one" "$bays" "([('ok', 'ok'), ('bad', 'bad')], 'bad', 'ok', ['DISK_FAILING'])"
smart_is < <(nvme sda false 4 0 3; ata sdc true 7);    is "failing main disk, weak sectors on the other" "$bays" "([('bad', 'bad'), ('warn', 'warn')], 'bad', 'ok', ['DISK_FAILING', 'DISK_WARNING'])"
smart_is < <(nvme sda false 2 0 3);    is "too hot is a warning, not a failure" "$bays" "([('warn', 'warn'), (None, 'ok')], 'warn', 'ok', ['DISK_WARNING'])"; is "and does not ask for a new disk" 'I["DISK_WARNING"]["title"]["en"]' "Disk NVMe X is too hot"
smart_is < <(nvme sda true 0 0 100; ata sdc true 0 0 now);    is "worn out; below the limit of the maker" "$bays" "([('warn', 'warn'), ('warn', 'warn')], 'warn', 'ok', ['DISK_WARNING'])"
smart_is < <(said sdc '{"smart_status":{"passed":false,"scsi":{"asc":11,"ascq":1}}}');    is "a SAS disk that is too hot is not failing" "$bays" "([(None, 'ok'), ('warn', 'warn')], 'warn', 'ok', ['DISK_WARNING'])"
smart_is < <(ata sdb false 0);    is "a failing backup disk colours only the backup" "$bays" "([(None, 'ok'), (None, 'ok')], 'ok', 'bad', ['BACKUP_DISK_FAILING'])"
smart_is < <(said sda '{broken'; said sdc '[]');    is "unreadable answers are not known" "$bays" "([(None, 'ok'), (None, 'ok')], 'ok', 'ok', [])"
smart_is < <(WHO=before ata sdc true 0);    is "an answer from before the restart is not used" "$bays" "([(None, 'ok'), (None, 'ok')], 'ok', 'ok', [])"
smart_is < <(WHO=before ata sdc false 0);    is "trouble from before the restart: not known, not repaired" "$bays" "([(None, 'ok'), (None, 'unknown')], 'ok', 'ok', ['DISK_FAILING_UNKNOWN'])"
smart_is < <(AGE=25000 ata sda true 0; AGE=25000 ata sdc false 0);    is "an old good answer is worth nothing, an old bad one stays" "$bays" "([(None, 'ok'), ('bad', 'bad')], 'bad', 'ok', ['DISK_FAILING'])"
smart_box; echo offline > "$TT/sys/sdc/device/state"; st "$no_ctl";    is "a disk that no longer answers" "$bays" "([(None, 'ok'), ('bad', 'bad')], 'bad', 'ok', ['DISK_FAILING'])"
export S_FREE=1; smart_is < <(ata sdc true 0); is "a full main disk leaves the other bay alone" '[d["state"] for d in s["drives"]]' "['bad', 'ok']"; unset S_FREE
# Counters that never go down are news for 30 days, and again when they grow.
smart_is < <(nvme sda true 0 5 3); hit DISK_WARNING "5 media errors, first seen"
sed -i -E 's/\[5, [0-9]+\]/[5, 1700000000]/' "$TT/state/smart.counts"; st "$no_ctl"; no DISK_WARNING "the same 5 a month later"
nvme sda true 0 6 3 > "$TT/state/smart.cache"; st "$no_ctl"; hit DISK_WARNING "one more"
# Asked in the background. sda answers, sdb sleeps, sdc hangs: the last two keep what they said.
smart_box; { ata sda true 0; ata sdb true 9; ata sdc false 0; } > "$TT/state/smart.cache"
cat > "$TT/stubs/smartctl" <<'X'
#!/usr/bin/env bash
case "$*" in *"-n standby,3"*/dev/sda) echo '{"smart_status":{"passed":false}}'; exit 8 ;; *"-n standby,3"*/dev/sdb) echo '{"smartctl":{"exit_status":3}}'; exit 3 ;; *) [ -z "${S_PARTLY:-}" ] || { echo '{"device":{"protocol":"ATA"},"smart_status":{"passed":true}}'; exit 4; }; exit 124 ;; esac
X
chmod 755 "$TT/stubs/smartctl"
st 'ISS_SYS_BLOCK="$TT/sys";'; for _ in $(seq 50); do [ -s "$TT/run/smart.disks" ] && break; sleep 0.1; done; st 'ISS_SYS_BLOCK="$TT/sys";'
is "smartctl is asked in the background; silence changes nothing" "$bays" "([('bad', 'bad'), ('bad', 'bad')], 'bad', 'warn', ['DISK_FAILING', 'BACKUP_DISK_WARNING'])"
rm "$TT/run/smart.disks"; ata sdc true 4 > "$TT/state/smart.cache"; export S_PARTLY=1; st 'ISS_SYS_BLOCK="$TT/sys";'; for _ in $(seq 50); do [ -s "$TT/run/smart.disks" ] && break; sleep 0.1; done; st 'ISS_SYS_BLOCK="$TT/sys";'; unset S_PARTLY
is "half an answer does not clear a warning" 's["drives"][1]["health"]' warn
smart_is < <(nvme sda false 2 0 3; WHO=before ata sdc false 0);    is "a warning elsewhere does not hide the silent disk" C "['DISK_WARNING', 'DISK_FAILING_UNKNOWN']"

# Each block: broken state, then the state that cannot be measured.
export S_DOCKER=down S_PING=no; iss_box; st; hit DOCKER_DOWN "Docker stopped"; hit IMMICH_DOWN "Docker stopped"
is "Immich is blocked by Docker" 'I["IMMICH_DOWN"]["blocked_by"]' "['DOCKER_DOWN']"; is "root cause is first" 'C[0]' DOCKER_DOWN; is "overall is bad" 's["overall"]' bad
is "nothing measured through Docker is a number" '(s["immich"]["assets"], s["immich"]["version"])' "(None, None)"
S_DOCKER=hang; iss_box; st; hit DOCKER_DOWN_UNKNOWN "Docker hangs"; no DOCKER_DOWN "Docker hangs"; no IMMICH_DOWN "Docker hangs"; hit IMMICH_DOWN_UNKNOWN "Docker hangs"
is "hanging Docker: overall unknown" 's["overall"]' unknown; is "counts are null, not 0" '(s["immich"]["running"], s["immich"]["assets"])' "(None, None)"; BUDGET=3600; st; fast "hanging Docker"; unset BUDGET
unset S_DOCKER S_PING
export S_RUN="" S_PING=no; iss_box; st; hit IMMICH_DOWN "no service runs"; is "offered fix" '(I["IMMICH_DOWN"]["action"]["id"], I["IMMICH_DOWN"]["guide"])' "('immich.start', None)"
is "phone does not claim to work" 's["parts"]["phone"]["state"]' warn; has "log lines are included" "No space left" "$J"; hasnt "log lines are redacted" "mail.example" "$J"
S_RUN="redis database"; iss_box; st; hit IMMICH_PARTIAL "two services missing"; no IMMICH_DOWN "two services missing"; unset S_RUN S_PING
export S_SICK=database; iss_box; st; hit IMMICH_PARTIAL "unhealthy database"; unset S_SICK
export S_PS=fail; iss_box; st; hit IMMICH_DOWN_UNKNOWN "service list fails"; no IMMICH_DOWN "service list fails"; is "overall unknown" 's["overall"]' unknown; unset S_PS
export S_COMPOSE=broken; iss_box; st; hit IMMICH_DOWN_UNKNOWN "unreadable compose file"; no IMMICH_DOWN "unreadable compose file"; unset S_COMPOSE
export S_PING=no; iss_box; st; hit IMMICH_NO_ANSWER "services run, no answer"
S_PING=hang; iss_box; st; hit IMMICH_NO_ANSWER "Immich accepts but never answers"; BUDGET=3600; st; fast "hanging Immich"; unset BUDGET; unset S_PING
iss_box; st 'iss_missing(){ [ "$1" = curl ]; };'; hit IMMICH_NO_ANSWER_UNKNOWN "curl is missing"; no IMMICH_NO_ANSWER "curl is missing"

export S_YOUNG=1 S_RESTARTS=3; iss_box; st; hit RESTART_LOOP_UNKNOWN "first look at a restarted service"; no RESTART_LOOP "first look"
S_RESTARTS=5; st; hit RESTART_LOOP "count rose between two looks"; st; hit RESTART_LOOP "no rise in this look, still young"
unset S_YOUNG; st; no RESTART_LOOP "stable for 5 minutes"; no RESTART_LOOP_UNKNOWN "stable"; unset S_RESTARTS
export S_RESTARTING=1; iss_box; st; hit RESTART_LOOP "state is restarting"; unset S_RESTARTING
export S_INSPECT=fail; iss_box; st; hit RESTART_LOOP_UNKNOWN "inspect fails"; unset S_INSPECT

export S_FREE=1 S_RESTARTING=1 S_RUN="" S_PING=no; iss_box; st
is "full disk, then Postgres loop, then Immich" 'C[:3]' "['DISK_FULL', 'RESTART_LOOP', 'IMMICH_DOWN']"
is "causes are listed root first" '(I["IMMICH_DOWN"]["blocked_by"], I["RESTART_LOOP"]["blocked_by"], I["DISK_FULL"]["blocked_by"])' "(['DISK_FULL', 'RESTART_LOOP'], ['DISK_FULL'], [])"
is "disk fix" '(I["DISK_FULL"]["action"]["id"], I["DISK_FULL"]["action"]["args"]["items"])' "('disk.clean', 'images,journal,apt')"; unset S_RESTARTING S_RUN S_PING
S_FREE=12; iss_box; st; hit DISK_LOW "12 GB free"; no DISK_FULL "12 GB free"; is "overall warns" '(s["overall"], s["parts"]["disk"]["state"])' "('warn', 'warn')"
export S_WHERE=/photos; iss_box; st; is "cleaning the system disk cannot help the photo disk" '(I["DISK_LOW"]["action"], bool(I["DISK_LOW"]["guide"]))' "(None, True)"; unset S_FREE S_WHERE
export S_DF=fail; iss_box; st; hit DISK_FULL_UNKNOWN "df fails"; no DISK_FULL "df failing is not 0 GB"; is "free space is null" '(s["metrics"]["disk_free_gb"], s["parts"]["disk"]["state"], s["overall"])' "(None, 'unknown', 'unknown')"; unset S_DF

export S_INIT=false S_USERS=0 S_ASSETS=0; iss_box; st; hit DB_LOOKS_EMPTY "photos on disk, no account"; has "it says not to create an account" "Đừng tạo tài khoản" "$J"
is "no button for it" 'I["DB_LOOKS_EMPTY"]["action"]' None
iss_box; rm "$TT/app/library/upload/u1/a.jpg"; printf 'db=ok\nassets=0\n' > "$TT/bk/sets/20261222-031700/manifest"; st; no DB_LOOKS_EMPTY "a brand-new installation"; is "and it has no administrator" 's["immich"]["admin_exists"]' False
echo db=ok > "$TT/bk/sets/20261222-031700/manifest"; st; hit DB_LOOKS_EMPTY "a backup that may hold photos"
export S_BKUUID=""; st; hit DB_LOOKS_EMPTY "backups cannot be read"; unset S_BKUUID
newbox() { iss_box; rm "$TT/app/library/upload/u1/a.jpg"; printf 'db=ok\nassets=0\n' > "$TT/bk/sets/20261222-031700/manifest"; }
newbox; rm "$TT/bk/sets/20261222-031700/manifest"; touch "$TT/bk/sets/20261222-031700/immich-db.sql.gz"; st; hit DB_LOOKS_EMPTY "a dump without a readable note"
newbox; mkdir -p "$TT/bk/library/upload"; touch "$TT/bk/library/upload/.immich"; st; no DB_LOOKS_EMPTY "only marker files in the copy"; touch "$TT/bk/library/upload/a.jpg"; st; hit DB_LOOKS_EMPTY "photos in the backup copy"
newbox; cp -r "$TT/app/postgres" "$TT/app/postgres.old"; st; hit DB_LOOKS_EMPTY "an older database next to it"
unset S_INIT S_USERS S_ASSETS; iss_box; rm "$TT/app/library/upload/u1/a.jpg" "$TT/bk/sets/20261222-031700/manifest"; st; sleep 0.5
export S_INIT=false S_USERS=0; st; hit DB_LOOKS_EMPTY "it had accounts earlier"
sed -i 's/^DB_PASSWORD=.*/DB_PASSWORD=other/' "$TT/app/.env"; st; no DB_LOOKS_EMPTY "reinstalled from scratch"; unset S_USERS
export S_DB=fail S_INIT=null; iss_box; st; hit DB_LOOKS_EMPTY_UNKNOWN "database cannot be asked"; is "photo count and administrator are null" '(s["immich"]["assets"], s["immich"]["admin_exists"])' "(None, None)"; unset S_INIT
if [ $GUARD = yes ]; then
export S_RUN="" S_PING=no; iss_box; rm "$TT/app/postgres/PG_VERSION"; st; hit DB_MISSING "no database files"; is "starting is not offered" '(I["IMMICH_DOWN"]["action"], I["IMMICH_DOWN"]["blocked_by"])' "(None, ['DB_MISSING'])"
iss_box; mkdir -p "$TT/app/postgres/19/docker"; mv "$TT/app/postgres/PG_VERSION" "$TT/app/postgres/19/docker/"; st; no DB_MISSING "PostgreSQL 18+ layout"
iss_box; sed -i '/^DB_DATA_LOCATION/d' "$TT/app/.env"; st; hit DB_MISSING_UNKNOWN "database folder unknown"; unset S_RUN S_PING S_DB

export S_MOUNTED="" S_FSTAB; iss_box; S_FSTAB="$TT/app/library"; st; hit DATA_MOUNT_MISSING "data disk not mounted"; is "fix" 'I["DATA_MOUNT_MISSING"]["action"]["id"]' data.mount
rm "$TT/uuid/d-1"; st; is "disk not plugged in: guide, no button" '(I["DATA_MOUNT_MISSING"]["action"], bool(I["DATA_MOUNT_MISSING"]["guide"]))' "(None, True)"
S_MOUNTED=x-9; st; hit DATA_MOUNT_MISSING "another disk is mounted there"
S_MOUNTED=d-1; st; no DATA_MOUNT_MISSING "right disk mounted"
S_MOUNTED=""; iss_box; S_FSTAB="$TT/app"; rm "$TT/app/.env"; st; is "app folder on a missing disk is not 'not installed'" '(s["installed"], "DATA_MOUNT_MISSING" in C)' "(True, True)"; unset S_FSTAB S_MOUNTED
iss_box; sed -i "s#^UPLOAD_LOCATION=.*#UPLOAD_LOCATION=$TT/gone#" "$TT/app/.env"; st; hit DATA_MOUNT_MISSING "photo folder is gone"
export S_FINDMNT=fail; iss_box; st; hit DATA_MOUNT_MISSING_UNKNOWN "findmnt fails"; hit BACKUP_DISK_OFFLINE_UNKNOWN "findmnt fails"; no BACKUP_DISK_OFFLINE "findmnt fails"; unset S_FINDMNT

export S_DB=fail S_INIT=null; iss_box; mv "$TT/app/postgres" "$TT/app/postgres.rollback-1"; st; unset S_DB S_INIT; hit RESTORE_INTERRUPTED "restore cut half-way"; is "only a guide, no button" '(I["RESTORE_INTERRUPTED"]["action"], bool(I["RESTORE_INTERRUPTED"]["guide"]))' "(None, True)"
exec 8>"$TT/op.lock"; flock 8; st; hit RESTORE_INTERRUPTED_UNKNOWN "a restore still running"; no RESTORE_INTERRUPTED "a restore still running"; exec 8>&-
fi; unset S_DB
iss_box; printf 'UPDATE_IN_PROGRESS=1\nUPDATE_FROM_VERSION=v3.3.5\nUPDATE_TARGET_VERSION=v3.4.3\n' >> "$TT/state/state"; st; hit UPDATE_UNVERIFIED "marker left behind"
is "verify that version, do not restart" '(I["UPDATE_UNVERIFIED"]["action"]["id"], I["UPDATE_UNVERIFIED"]["action"]["args"], s["updates"][0]["available"])' "('immich.update', {'version': 'v3.4.3'}, 'v3.4.3')"
printf 'SETUP_STAGE=reboot\nSETUP_DISK=f-1\nSETUP_BACKUP=later\nSETUP_REMOTE=none\n' >> "$TT/state/state"; st; is "unfinished setup keeps its answers" 's["pending"]' "{'workflow': 'setup', 'needs_reboot': True, 'SETUP_DISK': 'f-1', 'SETUP_BACKUP': 'later', 'SETUP_REMOTE': 'none'}"
exec 8>"$TT/op.lock"; flock 8; st; hit UPDATE_UNVERIFIED_UNKNOWN "update still running"; exec 8>&-
upd() { iss_box; printf 'UPDATE_IN_PROGRESS=1\nUPDATE_FROM_VERSION=v3.3.5\nUPDATE_TARGET_VERSION=v3.4.3\nUPDATE_STAGE=%s\n' "$1" >> "$TT/state/state"; printf 'immich_3=v3.4.4\n' > "$TT/state/updates.cache"; }
export S_VERSION=v3.3.5; upd prepared; st; is "not started yet: every button names the open version" '({i["action"]["args"]["version"] for i in I.values() if i["action"] and i["action"]["id"]=="immich.update"}, s["updates"][0]["available"])' "({'v3.4.3'}, 'v3.4.3')"
is "not started yet: it is no mere check" 'I["UPDATE_UNVERIFIED"]["action"]["label"]["en"]' "Update to v3.4.3"
upd starting; st; is "the old version still runs after the start: Repair in the terminal, no button that is refused" '([i["code"] for i in I.values() if i["action"] and i["action"]["id"]=="immich.update"], bool(I["UPDATE_UNVERIFIED"]["guide"]), s["updates"][0]["action"])' "([], True, None)"; unset S_VERSION

export S_VERSION=v3.3.5; iss_box; st; hit UPDATE_SECURITY "old version"; is "security flag" 'I["UPDATE_SECURITY"]["security"]' True
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$TT/state/updates.cache" ] && break; sleep 0.5; done; st
is "the newest version of the same major is offered" '([(u["current"], u["available"], u["checked"], u["action"]) for u in s["updates"] if u["id"]=="immich"], I["UPDATE_SECURITY"]["action"]["args"])' "([('v3.3.5', 'v3.4.4', True, 'immich.update')], {'version': 'v3.4.4'})"
is "newer izz-immich is listed" '[u["available"] for u in s["updates"] if u["id"]=="tool"]' "['9.9.9']"
u11='[(u["available"], u["checked"], u["action"]) for u in s["updates"] if u["id"]=="immich"]'
printf 'immich_3=v3.4.3\nimmich_4=v4.0.1\n' > "$TT/state/updates.cache"; S_VERSION=v3.4.3; st; is "v4 is offered with a button" "$u11" "[('v4.0.1', True, 'immich.update')]"
printf 'immich_3=v3.4.4\nimmich_4=v4.0.1\n' > "$TT/state/updates.cache"; st; is "a newer v3 comes before v4" "$u11" "[('v3.4.4', True, 'immich.update')]"
printf 'immich_4=v4.0.1\nimmich_5=v5.0.0\n' > "$TT/state/updates.cache"; S_VERSION=v4.0.1; st; is "an unsupported major is shown without a button" "$u11" "[('v5.0.0', True, None)]"
printf 'immich_2=v2.7.5\nimmich_3=v3.4.3\nimmich_4=v4.0.1\n' > "$TT/state/updates.cache"; S_VERSION=v2.7.5; st; is "v2 goes to v3 first" "$u11" "[('v3.4.3', True, 'immich.update')]"
printf 'immich_2=v2.7.5\nimmich_4=v4.0.1\n' > "$TT/state/updates.cache"; st; is "v2 is never offered v4" "$u11" "[('v4.0.1', True, None)]"; S_VERSION=v3.4.3; printf 'immich_3=v3.4.3\nimmich_4=v4.0.1\n' > "$TT/state/updates.cache"
n=$(wc -l < "$TT/github"); st; st; sleep 0.5; if [ "$(wc -l < "$TT/github")" = "$n" ]; then ok "GitHub is not asked again"; else bad "GitHub asked again"; fi
S_VERSION='<no value>'; iss_box; st; hit UPDATE_SECURITY_UNKNOWN "version label missing"; unset S_VERSION
export S_GITHUB=down; iss_box; st; for _ in 1 2 3 4 5 6 7 8 9 10; do [ -e "$TT/state/updates.fail" ] && break; sleep 0.5; done; st
is "no version list: said, and nothing offered" '(I["UPDATE_SECURITY_UNKNOWN"]["part"], [(u["available"], u["checked"]) for u in s["updates"] if u["id"]=="immich"])' "('system', [(None, False)])"; unset S_GITHUB

export S_TIMER=off; iss_box; sed -i '/BACKUP_UUID/d' "$TT/state/state"; st; hit BACKUP_OFF "never set up"
is "two free disks: the person chooses" '(I["BACKUP_OFF"]["action"], bool(I["BACKUP_OFF"]["guide"]))' "(None, True)"
sed -i 's/UUID="u-1"/UUID=""/; s/"uuid":"u-1"/"uuid":null/' "$TT/stubs/lsblk"; st; is "off, and the only free disk is offered" '(s["parts"]["backup"]["state"], s["backup"]["enabled"], I["BACKUP_OFF"]["action"]["args"])' "('off', False, {'disk': 'f-1'})"
iss_box; st; hit BACKUP_TIMER_OFF "timer disabled"; no BACKUP_OFF "timer disabled"; S_TIMER=stopped; iss_box; st; hit BACKUP_TIMER_OFF "timer stopped"; unset S_TIMER
export S_SYSTEMCTL=hang; iss_box; st; hit BACKUP_OFF_UNKNOWN "systemctl hangs"; no BACKUP_OFF "systemctl hangs"; is "enabled is null" '(s["backup"]["enabled"], s["parts"]["backup"]["state"])' "(None, 'unknown')"; unset S_SYSTEMCTL
export S_BKUUID=""; iss_box; st; hit BACKUP_DISK_OFFLINE "backup disk not mounted"; is "fix; time of last backup is unknown" '(I["BACKUP_DISK_OFFLINE"]["action"]["id"], s["backup"]["last_ok_at"], s["metrics"]["backup_free_gb"])' "('backup.mount', None, None)"
rm "$TT/uuid/u-1"; st; is "unplugged disk: guide, no button" '(I["BACKUP_DISK_OFFLINE"]["action"], bool(I["BACKUP_DISK_OFFLINE"]["guide"]))' "(None, True)"; unset S_BKUUID
iss_box; sed -i 's/result=ok/result=failed\ndb=failed\nlibrary=ok\nconfig=ok/' "$TT/bk/.izz-last-status"; st; hit BACKUP_FAILED "last run failed"
iss_box; sed -i 's/result=ok/result=partial\ndb=ok\nlibrary=failed\nconfig=ok/' "$TT/bk/.izz-last-status"; st; hit BACKUP_PARTIAL "library part failed"
iss_box; sed -i 's/result=ok/result=partial\ndb=ok\nlibrary=ok\nconfig=ok\nsuspect=changed:40/' "$TT/bk/.izz-last-status"; st; no BACKUP_PARTIAL "only unusual, not incomplete"
iss_box; sed -i "s/^time=.*/time=$(( $(date +%s) - 4*86400 ))/" "$TT/bk/.izz-last-status"; st; hit BACKUP_STALE "4 days old"
iss_box; rm "$TT/bk/.izz-last-status"; st; hit BACKUP_STALE "never ran"
iss_box; sed -i 's/uuid=u-1/uuid=zz/' "$TT/bk/.izz-last-status"; st; hit BACKUP_FAILED_UNKNOWN "status of another disk"
export S_BKFREE=3; iss_box; st; hit BACKUP_DISK_LOW "3 GB left"; unset S_BKFREE
export S_BKDF=fail; iss_box; st; hit BACKUP_DISK_LOW_UNKNOWN "df fails on the backup disk"; no BACKUP_DISK_LOW "df fails"; unset S_BKDF

export S_BIND=0.0.0.0; iss_box; st; hit LAN_EXPOSED "listens on every address"; unset S_BIND; export S_SS=fail; iss_box; st; hit LAN_EXPOSED_UNKNOWN "ss fails"; no LAN_EXPOSED "ss fails"; unset S_SS
fwbox() { iss_box; echo FW_MODE=tailscale-only >> "$TT/state/state"; echo 172.18.0.0/16 | sha256sum | cut -d' ' -f1 > "$TT/state/docker-subnets.sha256"; }
fwbox; st; no FIREWALL_DRIFT "rules match"; no FIREWALL_DRIFT_UNKNOWN "rules match"
fwbox; echo old > "$TT/state/docker-subnets.sha256"; st; hit FIREWALL_DRIFT "network changed"; export S_UFW=inactive; fwbox; st; hit FIREWALL_DRIFT "firewall switched off"; unset S_UFW
export S_DOCKER=down S_PING=no; fwbox; st; hit FIREWALL_DRIFT_UNKNOWN "networks cannot be listed"; unset S_DOCKER S_PING
export S_TS=dead; iss_box; st; hit TAILSCALE_DOWN "service dead"; is "fix" 'I["TAILSCALE_DOWN"]["action"]["id"]' tailscale.up; S_TS=stopped; iss_box; st; hit TAILSCALE_DOWN "stopped"
S_TS=new; iss_box; st; no TAILSCALE_DOWN "installed, never used"; is "never used is off" 's["parts"]["net"]["state"]' off
S_TS=hang; iss_box; st; hit TAILSCALE_DOWN_UNKNOWN "tailscale hangs"; no TAILSCALE_DOWN "tailscale hangs"; is "net is unknown" 's["parts"]["net"]["state"]' unknown; unset S_TS
iss_box; st 'iss_missing(){ [ "$1" = tailscale ]; };'; is "without Tailscale: off, no unknown" '(s["parts"]["net"]["state"], [c for c in C if "TAILSCALE" in c or "SERVE" in c])' "('off', [])"
export S_KEYDAYS=5; iss_box; st; hit TAILSCALE_KEY_EXPIRING "5 days left"; unset S_KEYDAYS
export S_SERVE=9999; iss_box; st; hit SERVE_MISMATCH "address leads elsewhere"; S_SERVE=none; iss_box; st; hit SERVE_MISMATCH "no address at all"; is "fix" 'I["SERVE_MISMATCH"]["action"]["id"]' tailscale.serve
S_SERVE=fail; iss_box; st; hit SERVE_MISMATCH_UNKNOWN "serve status fails"; no SERVE_MISMATCH "serve status fails"; unset S_SERVE
gpubox() { iss_box; printf '    extends:\n      file: hwaccel.yml\n' >> "$TT/app/docker-compose.yml"; }
export S_GPU="01:00.0 VGA compatible controller: NVIDIA"; gpubox; st; hit GPU_UNAVAILABLE "driver does not answer"; iss_box; st; no GPU_UNAVAILABLE "GPU not in use"; unset S_GPU
export S_LSPCI=fail; gpubox; st; hit GPU_UNAVAILABLE_UNKNOWN "lspci fails"; iss_box; st; no GPU_UNAVAILABLE_UNKNOWN "GPU not in use"; unset S_LSPCI

echo "== status json: updates of the system"
pk11() { iss_box; mkdir -p "$TT/run"; { printf 'docker=29.5.0\ntailscale=1.98.8\napt=yes\n'; printf '%s\n' "$@"; } > "$TT/run/packages"; echo "$pp11" > "$TT/run/sec_patch.json"; }
pp11='[{"code":"PATCHES_PENDING","severity":"warning","part":"system","title":{"vi":"a","en":"b"},"action":null,"guide":{"text":{"vi":"a","en":"b"},"command":"sudo apt update"}}]'
ps11='sec_patch_json(){ :; };'; a11='{u["id"]: u["action"] for u in s["updates"] if u["id"] in ("ubuntu","docker","tailscale")}'
U11='Inst jq [1.7] (1.7.1 Ubuntu:24.04/noble-security [amd64])'; D11='Inst docker-ce [5:29.5.0-1] (5:29.10.2-1 Docker CE:noble [amd64])'; T11='Inst tailscale [1.98.8] (1.104.4 Tailscale:noble [amd64])'
pk11 "$U11" "Inst libc6 [1] (2 Ubuntu:24.04/noble-updates [amd64])" "$D11" "$T11"; st "$ps11"; is "each part with an update has the button" "$a11" "{'ubuntu': 'system.update', 'docker': 'system.update', 'tailscale': 'system.update'}"
is "only Ubuntu's own packages are counted" '[(u["available"], u["security"]) for u in s["updates"] if u["id"]=="ubuntu"]' "[('2 bản vá', True)]"
is "the issue installs them" '(I["PATCHES_PENDING"]["action"]["id"], I["PATCHES_PENDING"]["action"]["args"], I["PATCHES_PENDING"]["action"]["label"], I["PATCHES_PENDING"]["action"]["risk"], I["PATCHES_PENDING"]["guide"])' "('system.update', {'what': 'ubuntu'}, {'vi': 'Cài 2 bản vá Ubuntu', 'en': 'Install 2 Ubuntu updates'}, 'high', None)"
pk11 "$D11"; st "$ps11"; is "only Docker waits: one button" "$a11" "{'ubuntu': None, 'docker': 'system.update', 'tailscale': None}"; is "and the issue keeps its guide" '(I["PATCHES_PENDING"]["action"], I["PATCHES_PENDING"]["guide"]["command"])' "(None, 'sudo apt update')"
pk11 "$U11"; st "$ps11 unset 'API_ACTIONS[system.update]';"; is "without the action: no button, but the guide" '('"$a11"'["ubuntu"], I["PATCHES_PENDING"]["action"], bool(I["PATCHES_PENDING"]["guide"]))' "(None, None, True)"

echo "== status json: other modules, odd names, speed"
iss_box; m='bk_issues_json(){ printf "[{\"code\":\"BACKUP_SUSPECT\",\"severity\":\"critical\",\"part\":\"backup\",\"title\":{\"vi\":\"a\",\"en\":\"b\"}}]"; }; sec_patch_json(){ api_emit "[]"; }; sec_signs_json(){ echo broken; };'
st "$m"; hit BACKUP_SUSPECT "issue from the backup module"; is "missing keys are filled in" 'sorted(I["BACKUP_SUSPECT"])==sorted(["code","severity","part","title","summary","why","evidence","blocked_by","action","guide","security","tech"])' True
for _ in 1 2 3 4 5 6; do [ -e "$TT/run/sec_signs.json" ] && break; sleep 0.5; done
st "$m"' bk_issues_json(){ return 1; };'; hit BACKUP_CORRUPT_UNKNOWN "backup module fails"; hit SIGNS_OF_INTRUSION_UNKNOWN "unreadable answer"; no PATCHES_PENDING_UNKNOWN "empty list is an answer"
tg='tele_state_json(){ command sleep 8; };'
st "$m$tg"; hit BACKUP_SUSPECT "a slow Telegram bot hides no backup problem"; hit TELEGRAM_FAILED_UNKNOWN "a slow bot is not known, not fine"
st "$m"' bk_issues_json(){ command sleep 8; };'; hit BACKUP_CORRUPT_UNKNOWN "a slow backup check is not known, not fine"
( exec 5>"$TT/run/modules.lock"; flock 5; command sleep 7 ) & st "$m"; hit BACKUP_CORRUPT_UNKNOWN "a check that never started is not known, not fine"; wait $! 2>/dev/null
iss_box; d="$TT/app/Ảnh \"nhà\" 'mình'"; mv "$TT/app/library" "$d"; sed -i "s#^UPLOAD_LOCATION=.*#UPLOAD_LOCATION=$d#" "$TT/app/.env"; export S_WHERE="$d" S_FREE=2; st
hit DISK_FULL "accents and quotes in a path"; has "the path is kept as written" 'Ảnh \"nhà\"' "$J"; unset S_WHERE S_FREE
export S_APPS=$'hub|henrygd/beszel:0.12|0.0.0.0:8888->8090/tcp, [::]:8888->8090/tcp\nagent|henrygd/beszel-agent|\ndh|fnsys/dockhand|127.0.0.1:3000->3000/tcp\n'; iss_box; st
is "links to tools that really run" '[l["url"] for l in s["links"] if l["id"] in ("beszel","dockhand")]' "['http://192.168.1.20:8888', 'http://127.0.0.1:3000']"; unset S_APPS
export S_TIMER=off; iss_box; rm -rf "$TT/app"; sed -i '/APP_DIR/d;/BACKUP_UUID/d' "$TT/state/state"; st; is "not installed" '(s["installed"], s["parts"]["immich"]["state"], s["parts"]["backup"]["state"], C)' "(False, 'off', 'off', [])"; unset S_TIMER
export S_DOCKER=hang S_PING=hang S_TS=hang S_SYSTEMCTL=hang S_DF=fail S_LSBLK=fail; iss_box; BUDGET=3600; st; fast "everything hangs"; unset BUDGET
is "everything hangs: nothing is called ok" '(s["overall"], [p for p in s["parts"] if s["parts"][p]["state"]=="ok"])' "('unknown', [])"; unset S_DOCKER S_PING S_TS S_SYSTEMCTL S_DF S_LSBLK
iss_box; J=$(S_FREE=1 run "$ISS_LOAD status_json"); is "an action that does not exist is never offered" '(I["DISK_FULL"]["action"], bool(I["DISK_FULL"]["guide"]))' "(None, True)"
iss_box; st 'su_latest_version(){ echo 9.9.9; }; su_available(){ return 1; };'; for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$TT/state/updates.cache" ] && break; sleep 0.5; done; st
is "a tool update that cannot be offered is not called up to date" '[(u["available"], u["checked"], u["action"]) for u in s["updates"] if u["id"]=="tool"]' "[(None, False, None)]"
iss_box; o=$(run "$ISS_LOAD"'status_json >/dev/null; [ -z "$(ls -d "$TT"/w.*/status* 2>/dev/null)" ] && echo clean'); has "temporary facts are removed" clean "$o"
o=$(python3 -I - "$HERE/.." 2>&1 <<'P'
import re, sys, pathlib
root = pathlib.Path(sys.argv[1]); sys.path.insert(0, str(root / "web"))
import collector
codes = set(re.findall(r"\b[A-Z]+(?:_[A-Z]+)+", re.search(r"^Codes: (.*)", (root / "docs/CONTRACT.md").read_text(), re.M)[1]))
src = "".join(p.read_text() for p in (root / "lib").glob("*.sh"))
used = set(re.findall(r'\b(?:issue|unknown)\("([A-Z_]+)"', src)) | set(re.findall(r'(?:bk_issue|sec_issue|headless_issue) ([A-Z_]+)', src))
used = {c.removesuffix("_UNKNOWN") for c in used}
print("contract lacks", sorted(used - codes), "alerts lack", sorted(codes - set(collector.SENTENCES)))
P
); has "every code is in the contract and has an alert sentence" "contract lacks [] alerts lack []" "$o"
