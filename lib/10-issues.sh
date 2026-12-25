# shellcheck shell=bash
# =============================================================================
#  STATUS AND ISSUES — docs/CONTRACT.md section 2
#
#  status_json: probes run side by side and write facts to files; Python turns
#  the facts into issues. A fact that is absent, or whose command failed, is
#  "not measured": it becomes null and an *_UNKNOWN issue, never "fine".
#
#  Nothing here may hang. Every external command runs through iss_run, which
#  gives it a time limit and runs identical calls only once. A probe that is
#  still busy at the deadline is given up; its facts stay unknown.
# =============================================================================
ISS_RUN_DIR="/run/izz-immich-status"     # not /run/izz-immich: that one belongs to the web units
ISS_BY_UUID="/dev/disk/by-uuid"
ISS_BUDGET_MS=3600                       # leaves about a second to assemble the answer
ISS_UPDATES_TTL=21600                    # ask GitHub at most every 6 hours,
ISS_UPDATES_RETRY=1800                   # or 30 minutes after a failed attempt
ISS_LOCAL_TTL=300                        # patches, signs of intrusion: slow local scans
ISS_WRAPPED="docker tailscale systemctl df lsblk findmnt ss curl nvidia-smi lspci ufw"

iss_missing() { ! type -P "$1" >/dev/null; }     # a wrapper function is not the program
iss_left() { local n="${EPOCHREALTIME//[!0-9]/}"; ISS_LEFT=$(( ISS_DEADLINE - ${n:0:-3} )); }
iss_put()  { printf '%s' "$2" > "$ISS_DIR/f/$1"; }
# yes | no | unknown: "could not run" and "no time left" are not a "no".
iss_word() { case "$1" in 0) echo yes ;; 124|125|126|127|137) echo unknown ;; *) echo no ;; esac; }
iss_ask()  { local k="$1" rc; shift; "$@" >/dev/null; rc=$?; iss_put "$k" "$(iss_word "$rc")"; return "$rc"; }

# iss_run <command> [args] : the first caller runs it, the others get its answer.
iss_run() {
    local key f rc cap=2000
    key="$PWD|$*"; f="${key//[!A-Za-z0-9]/_}"
    [ "${#f}" -le 200 ] || f="${f:0:80}${f: -120}"
    f="$ISS_DIR/memo/${#key}$f"
    case "$1" in docker|curl) cap=2400 ;; systemctl|findmnt|df|ss) cap=1500 ;; esac
    (
        flock 6
        [ -f "$f.rc" ] && exit 0
        iss_left; [ "$ISS_LEFT" -gt "$cap" ] && ISS_LEFT=$cap
        rc=124
        if [ "$ISS_LEFT" -lt 150 ]; then rc=125
        elif ! [ -e "$ISS_DIR/hung.$1" ]; then
            timeout -k 0.2 "$(printf '%d.%03d' $((ISS_LEFT / 1000)) $((ISS_LEFT % 1000)))" "$@" >"$f.out" 2>"$f.err" 6>&-; rc=$?
            # One hanging answer is enough: do not wait for the same service again.
            case "$1 ${2:-} $rc" in df*|"docker exec "*) ;; *\ 124|*\ 137) : > "$ISS_DIR/hung.$1" ;; esac
        fi
        printf '%s\t%s\t%s\n' "$1" "$rc" "$*" >> "$ISS_DIR/calls"
        printf '%s' "$rc" > "$f.rc"
    ) 6>"$f.lock"
    [ -s "$f.err" ] && cat "$f.err" >&2
    [ -s "$f.out" ] && cat "$f.out"
    rc=125; [ -f "$f.rc" ] && rc=$(<"$f.rc")
    return "$rc"
}
iss_wrap() {
    docker()     { iss_run docker "$@"; };     tailscale() { iss_run tailscale "$@"; }
    systemctl()  { iss_run systemctl "$@"; };  df()        { iss_run df "$@"; }
    lsblk()      { iss_run lsblk "$@"; };      findmnt()   { iss_run findmnt "$@"; }
    ss()         { iss_run ss "$@"; };         curl()      { iss_run curl "$@"; }
    nvidia-smi() { iss_run nvidia-smi "$@"; }; lspci()     { iss_run lspci "$@"; }
    ufw()        { iss_run ufw "$@"; }
}

# The lock is inherited by everything the probe starts. If a dead network disk
# keeps a process stuck in the kernel, the next call sees the lock and reports
# "unknown" instead of adding one more stuck process every 30 seconds.
iss_spawn() {   # iss_spawn <name> : runs iss_probe_<name>
    (
        exec 5>"$ISS_RUN_DIR/$1.lock" || exit 1
        flock -w 1.5 5 || exit 1
        "iss_probe_$1"
        : > "$ISS_DIR/done/$1"
    ) </dev/null >/dev/null 2>"$ISS_DIR/err.$1" 3>&- &
    ISS_JOBS+=("$1"); ISS_PIDS+=("$!")
    # A probe given up later must not print "Terminated". It may be done already.
    disown "$!" 2>/dev/null || true
}

# ---- Probes: facts only, no judgement ----------------------------------------
iss_probe_docker() {
    if iss_missing docker; then iss_put docker missing; return; fi
    local err rc
    err=$(docker info 2>&1 >/dev/null); rc=$?
    case "$(iss_word "$rc")" in yes) iss_put docker up ;; no) iss_put docker down ;; *) iss_put docker unknown ;; esac
    iss_put docker_err "${err:0:400}"
    # Tools that this machine really runs, for the links.
    iss_put apps "$(docker ps --format '{{.Names}}|{{.Image}}|{{.Ports}}')"
}

iss_probe_services() {
    [ "$ISS_WAS_INSTALLED" = true ] || return 0
    immich_service_state "$APP_DIR"
    iss_put svc_required "$SVC_REQUIRED"; iss_put svc_running "$SVC_RUNNING"
    iss_put svc_missing "$SVC_MISSING"; iss_put svc_unhealthy "$SVC_UNHEALTHY"
    # immich_service_state turns a failed listing into "nothing runs".
    iss_ask svc_listed iss_in_app docker compose ps --status running --services
}
iss_in_app() { ( cd "$APP_DIR" 2>/dev/null && "$@" ); }

iss_probe_containers() {
    [ "$ISS_WAS_INSTALLED" = true ] || return 0
    local ids list id svc rest
    ids=$(iss_in_app docker compose ps -aq) || return 0
    [ -n "$ids" ] || { iss_put containers ""; return; }
    # shellcheck disable=SC2086  # one container id per argument
    list=$(docker inspect $ids --format '{{index .Config.Labels "com.docker.compose.service"}}|{{.Id}}|{{.RestartCount}}|{{.State.Status}}|{{.State.ExitCode}}|{{.State.StartedAt}}') || return 0
    iss_put containers "$list"
    while IFS='|' read -r svc id _ rest; do
        case "$rest" in running*) continue ;; esac
        iss_put "log_${svc//[!A-Za-z0-9-]/_}" "$(docker logs --tail 5 "$id" 2>&1 | redact_report | cut -c1-240)"
    done <<< "$list"
}

iss_probe_web() {
    [ "$ISS_WAS_INSTALLED" = true ] || return 0
    local port base body p
    port=$(get_current_port "$APP_DIR"); iss_put port "$port"
    if iss_missing curl; then iss_put ping unknown; return; fi
    base="http://127.0.0.1:${port}"
    if immich_http_ok "$base" 5; then
        iss_put ping yes
        for p in /api/server/config /api/server-info/config; do
            body=$(curl -s --max-time 5 "${base}${p}") || continue
            [[ "$body" =~ \"isInitialized\":[[:space:]]*(true|false) ]] && { iss_put initialized "${BASH_REMATCH[1]}"; break; }
        done
    elif grep -q $'^curl\t125\t' "$ISS_DIR/calls" 2>/dev/null; then iss_put ping unknown
    else iss_put ping no; fi
}

iss_probe_version() {
    [ "$ISS_WAS_INSTALLED" = true ] || return 0
    local v; v=$(get_running_version "$APP_DIR") && iss_put version "$v"
    return 0
}

iss_probe_db() {
    [ "$ISS_WAS_INSTALLED" = true ] || return 0
    local pg u d n t
    pg=$(svc_cid database immich_postgres); [ -n "$pg" ] || return 0
    u=$(env_get DB_USERNAME "$APP_DIR/.env"); d=$(env_get DB_DATABASE_NAME "$APP_DIR/.env")
    u="${u:-postgres}"; d="${d:-immich}"
    iss_put assets "$(asset_count "$pg" "$u" "$d")"
    for t in '"user"' users; do
        n=$(docker exec "$pg" psql -X -U "$u" -d "$d" -tAc "SELECT count(*) FROM $t") || continue
        iss_put users "$(tr -d '[:space:]' <<< "$n")"; break
    done
}

iss_abs() { local p="$1"; [ -z "$p" ] || [[ "$p" == /* ]] || p="${APP_DIR}/${p#./}"; printf '%s' "${p%/}"; }
iss_mount_fact() {   # iss_mount_fact <app|lib|db> <path>
    local mp mounted want have here
    iss_put "path_$1" "$2"; [ -n "$2" ] || return 0
    if [ -e "$2" ]; then iss_put "exists_$1" yes; else iss_put "exists_$1" no; fi
    mp=$(fstab_mount_ancestor "$2") || true
    if [ -z "$mp" ] || [ "$mp" = / ]; then return 0; fi
    findmnt -rn -M "$mp" >/dev/null; mounted=$(iss_word $?)
    want=$(findmnt --fstab -no SOURCE -M "$mp"); want="${want%%$'\n'*}"
    case "$want" in UUID=*) want="${want#UUID=}"; want="${want//\"/}" ;; *) want="" ;; esac
    have=$(findmnt -rno UUID -M "$mp"); have="${have##*$'\n'}"
    here=unknown; [ -n "$want" ] && { if [ -e "$ISS_BY_UUID/$want" ]; then here=yes; else here=no; fi; }
    iss_put "mount_$1" "$mp"$'\n'"$mounted"$'\n'"$want"$'\n'"$have"$'\n'"$here"
}
iss_probe_paths() {
    local db lib k rc
    if [ -e "$STATE_FILE" ] && ! [ -r "$STATE_FILE" ]; then iss_put state_readable no; else iss_put state_readable yes; fi
    for k in UPDATE_IN_PROGRESS UPDATE_TARGET_VERSION UPDATE_FROM_VERSION UPDATE_STAGE PENDING_WORKFLOW BACKUP_UUID FW_MODE IMMICH_SEEN_USERS BACKUP_LAST_VERIFY BACKUP_LAST_RESTORETEST \
             SETUP_STAGE SETUP_DISK SETUP_BACKUP SETUP_REMOTE; do
        iss_put "s_$k" "$(state_get "$k")"
    done
    [ "$ISS_WAS_INSTALLED" = true ] || return 0
    # A restore or update that is still working has the same marks as a broken one.
    if ( exec 8>"$OP_LOCK" && flock -n 8 ); then iss_put busy no; else iss_put busy yes; fi
    # Mount, restore marker and database files, as every start of Immich sees them.
    if declare -F db_start_state >/dev/null; then
        db_start_state "$APP_DIR"; iss_put db_state "$DB_STATE"; iss_put db_state_at "$DB_STATE_AT"
    fi
    findmnt --fstab --list --noheadings --output TARGET >/dev/null; rc=$?
    iss_put mounts_readable "$(iss_word "$rc")"
    lib=$(iss_abs "$(env_get UPLOAD_LOCATION "$APP_DIR/.env")"); db=$(iss_abs "$(env_get DB_DATA_LOCATION "$APP_DIR/.env")")
    iss_mount_fact app "$APP_DIR"; iss_mount_fact lib "$lib"
    iss_mount_fact db "$db"
    # Evidence of real use: at least one original on disk (Immich's own marker
    # files do not count).
    if [ -n "$lib" ] && [ -d "$lib" ]; then
        if k=$(timeout 1.5 find "$lib/upload" "$lib/library" -type f ! -name .immich -print -quit 2>/dev/null) || [ $? -lt 124 ]; then
            if [ -n "$k" ]; then iss_put originals yes; else iss_put originals no; fi
        fi
    fi
    # Older data of this machine that is not in use now. "Could not look" counts as a trace.
    for k in "$db"?*; do
        [ -n "$db" ] && declare -F db_dir_has_cluster >/dev/null && db_dir_has_cluster "$k" && iss_put traces "$k"
    done
    # Identity of this installation: a fresh one has another database password.
    iss_put install_id "$(printf '%s|%s' "$db" "$(env_get DB_PASSWORD "$APP_DIR/.env")" | sha256sum | cut -c1-24)"
    if base_compose_has_accel "$APP_DIR" || compose_files "$APP_DIR/.env" 2>/dev/null | grep -qxF "$HWACCEL_FILE"; then iss_put accel yes; else iss_put accel no; fi
}

iss_probe_health() {
    # The menu and the page must agree, so both take these from health_snapshot.
    health_snapshot
    iss_put gpu_type "$GPU_TYPE"; iss_put gpu_ready "$GPU_READY"; iss_put ts_ok "$TS_OK"
    iss_put disk_free "$H_DISK_FREE"; iss_put disk_where "$H_DISK_WHERE"
    iss_put disk_total "$(df -BG --output=size "$H_DISK_WHERE" | tail -1 | tr -dc '0-9')"
    iss_put h_backup "$H_BACKUP"; iss_put bk_age "$H_BACKUP_AGE"; iss_put bk_free "$H_BK_FREE"
    local p; local -a spots=()
    for p in / /var/lib/docker /var/log /var/cache/apt; do [ -e "$p" ] && spots+=("$(findmnt -no TARGET -T "$p" | tail -1)"); done
    iss_put clean_spots "$(printf '%s\n' "${spots[@]}")"
}

iss_probe_backup() {
    local uuid have s f next
    iss_ask bk_enabled systemctl is-enabled --quiet izz-immich-backup.timer
    uuid=$(state_get BACKUP_UUID); [ -n "$uuid" ] || return 0
    have=$(findmnt -no UUID "$BACKUP_MOUNT"); iss_put bk_mount_read "$(iss_word $?)"
    if [ -e "$ISS_BY_UUID/$uuid" ]; then iss_put bk_plugged yes; else iss_put bk_plugged no; fi
    next=$(systemctl show -p NextElapseUSecRealtime --value izz-immich-backup.timer) \
        && [ -n "$next" ] && iss_put bk_next "$(date -d "$next" +%s)"
    [ "$have" = "$uuid" ] || return 0          # files of another disk are no evidence
    iss_put bk_right_disk yes
    iss_put bk_status "$(cat "$BACKUP_MOUNT/.izz-last-status")"
    iss_put bk_log "$(tail -8 "$BACKUP_MOUNT/backup.log" | redact_report | cut -c1-240)"
    iss_put bk_sets "$(ls -1 "$BACKUP_MOUNT/sets" | grep -E '^[0-9]{8}-[0-9]{6}$' | sort -r | sed -n 1,30p | while read -r s; do
        echo "#$s"; for f in "$BACKUP_MOUNT/sets/$s"/immich-db.sql.gz*; do [ -e "$f" ] && echo dump=yes; done
        cat "$BACKUP_MOUNT/sets/$s/manifest" 2>/dev/null; echo; done)"
    if [ -d "$BACKUP_MOUNT/library" ]; then
        f=$(timeout 1.5 find "$BACKUP_MOUNT/library" -type f ! -name .immich -print -quit 2>/dev/null) || f="$BACKUP_MOUNT/library"
        [ -z "$f" ] || iss_put bk_photos yes
    fi
}

iss_probe_net() {
    local port="" out p h saved
    out=$(ip -4 -o route get 1.1.1.1 2>/dev/null); [[ "$out" =~ \ src\ ([0-9.]+) ]] && iss_put lan_ip "${BASH_REMATCH[1]}"
    if [ "$ISS_WAS_INSTALLED" = true ]; then
        port=$(get_current_port "$APP_DIR")
        ss -Htln "sport = :${port}" >/dev/null
        if [ $? -ne 0 ]; then iss_put lan_open unknown
        else
            if port_is_lan_open "$port"; then iss_put lan_open yes; else iss_put lan_open no; fi
            if port_is_loopback_only "$port"; then iss_put loop_only yes; else iss_put loop_only no; fi
        fi
        if [ "$(state_get FW_MODE)" = tailscale-only ]; then
            iss_ask fw_timer systemctl is-active --quiet izz-immich-firewall-sync.timer
            h=$(docker_subnet_hash); saved=$(cat "$FW_SUBNET_HASH_FILE" 2>/dev/null)
            if [ -z "$h" ]; then iss_put fw_rules unknown
            elif [ "$h" = "$saved" ]; then iss_put fw_rules yes; else iss_put fw_rules no; fi
            out=$(LC_ALL=C ufw status); p=$?
            if [ "$p" -ne 0 ]; then iss_put fw_on unknown
            elif grep -q '^Status: active' <<< "$out"; then iss_put fw_on yes; else iss_put fw_on no; fi
        fi
    fi
    if iss_missing tailscale; then iss_put ts missing; return; fi
    out=$(tailscale status --json); iss_put ts "$(iss_word $?)"; iss_put ts_json "$out"
    if out=$(tailscale serve status); then
        while read -r h _; do
            p="${h##*:}"; [[ "$p" =~ ^[0-9]+$ ]] || p=443
            printf '%s %s\n' "$h" "$(serve_https_target "$p")"
        done < <(grep '^https://' <<< "$out") > "$ISS_DIR/f/serve"
        iss_put serve_read yes
    else iss_put serve_read no; fi
}

iss_probe_disks() {
    local out p i
    out=$(lsblk -J -b -o NAME,PATH,SIZE,FSTYPE,UUID,LABEL,TYPE,MOUNTPOINTS,FSAVAIL,MODEL,TRAN) || return 0
    iss_put disks "$out"; iss_put smart_disks "$(iss_smart_disks)"; iss_put sys_block "$ISS_SYS_BLOCK"
    iss_put disks_system "$(system_disks)"; iss_put disks_data "$(data_disks)"
    iss_put disks_data_uuid "$(data_paths | while IFS= read -r p; do findmnt -no UUID -T "$p"; done)"
    backup_candidates
    iss_put disks_backup_ok "$(for ((i = 0; i < ${#BK_ITEMS[@]}; i += 2)); do echo "${BK_ITEMS[i]}"; done)"
}

# Issue lists of other modules, when they are loaded. API_OUT=1 because a module
# may print with api_emit or with printf.
iss_probe_modules() {
    local fn
    for fn in bk_issues_json bk_offline_issue_json headless_issues_json; do
        declare -F "$fn" >/dev/null || continue
        iss_put "mod_$fn" "!failed"
        ( API_OUT=1; "$fn" ) > "$ISS_DIR/mod.$fn" && mv "$ISS_DIR/mod.$fn" "$ISS_DIR/f/mod_$fn"
    done
}

# On its own: a bot that is slow or damaged must never cost another measurement.
iss_probe_telegram() {
    declare -F tele_state_json >/dev/null || return 0
    iss_put telegram "$(tele_state_json)"
}

# ---- Slow facts: refreshed in the background, never waited for ----------------
iss_older() {   # iss_older <file> <seconds>
    local m; m=$(stat -c %Y "$1" 2>/dev/null) || return 0
    [ $(( EPOCHSECONDS - m )) -ge "$2" ]
}
iss_background() {   # iss_background <function> : one at a time, own temp folder
    (
        unset -f $ISS_WRAPPED
        exec 5>"$ISS_RUN_DIR/$1.lock" && flock -n 5 || exit 0
        WORK_DIR=$(mktemp -d "$ISS_RUN_DIR/bg.XXXXXX") || exit 1
        "$1"
        rm -rf -- "$WORK_DIR"
    ) </dev/null >/dev/null 2>&1 3>&- &
}
iss_refresh_local() {
    local fn name out
    for fn in sec_patch_json sec_signs_json; do
        declare -F "$fn" >/dev/null || continue
        name="${fn%_json}.json"
        ( API_OUT=1; "$fn" ) > "$WORK_DIR/$name"
        mv -f "$WORK_DIR/$name" "$ISS_RUN_DIR/$name"
    done
    {
        printf 'docker=%s\n' "$(timeout 5 docker version --format '{{.Server.Version}}' 2>/dev/null)"
        out=$(timeout 5 tailscale version 2>/dev/null); printf 'tailscale=%s\n' "${out%%$'\n'*}"
        if declare -F sec_apt_sim >/dev/null && out=$(sec_apt_sim); then echo apt=yes; grep '^Inst ' <<< "$out"; fi
    } > "$WORK_DIR/packages"
    mv -f "$WORK_DIR/packages" "$ISS_RUN_DIR/packages"
}
# What the disks say about their own health. A sleeping disk is not woken. A disk
# that gives no answer keeps its last one: silence is no good news. One line for
# each disk: name, time, which disk that was (it changes with every start of the
# machine and every time a disk is plugged in), JSON.
ISS_SMART_TTL=3600
ISS_SYS_BLOCK=/sys/block
iss_smart_disks() {   # name and identity of every disk that can be asked
    local d n boot; boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)
    for d in "$ISS_SYS_BLOCK"/*; do
        n="${d##*/}"; [[ "$n" =~ ^(sd[a-z]+|nvme[0-9]+n[0-9]+)$ ]] || continue
        printf '%s\t%s:%s\n' "$n" "$boot" "$(cat "$d/diskseq" 2>/dev/null)"
    done
}
iss_refresh_smart() {
    local n id out rc line now old="$STATE_DIR/smart.cache"
    iss_smart_disks > "$WORK_DIR/smart.disks"
    {
        while IFS=$'\t' read -r n id; do
            out=$(timeout -k 2 20 smartctl --json=c -n standby,3 -i -H -A "/dev/$n" 2>/dev/null); rc=$?; now="$EPOCHSECONDS"
            line=$(grep -m1 "^$n"$'\t' "$old" 2>/dev/null) || line=""
            # "Passed", but the values could not be read this time: they may hold the bad news.
            if [[ "$out" == *'"passed":true'* && "$out" == *'"protocol":"ATA"'* && "$out" != *'"ata_smart_attributes":'* && "$line" == *'"ata_smart_attributes":'* ]]; then out=""; fi
            if [ "$rc" -ne 3 ] && { [[ "$out" == *'"smart_status":'* ]] || [[ "$out" == *'"nvme_smart_health_information_log":'* ]]; }; then
                printf '%s\t%s\t%s\t%s\n' "$n" "$now" "$id" "${out//[$'\t\r\n']/ }"; continue
            fi
            [ -n "$line" ] || continue
            # Asleep and still the same disk: its answer is as good as new.
            if [ "$rc" = 3 ] && [ "$(cut -f3 <<< "$line")" = "$id" ]; then printf '%s\t%s\t%s\n' "$n" "$now" "$(cut -f3- <<< "$line")"; else printf '%s\n' "$line"; fi
        done < "$WORK_DIR/smart.disks"
    } > "$WORK_DIR/smart"
    cp "$WORK_DIR/smart" "$old.new" && chmod 600 "$old.new" && mv -f "$old.new" "$old" && mv -f "$WORK_DIR/smart.disks" "$ISS_RUN_DIR/smart.disks"
}
iss_refresh_updates() {
    local m v latest found=false
    # One major further than supported: it is shown, but gets no button.
    for ((m = ISS_MAJOR; m <= IMMICH_MAX_MAJOR + 1; m++)); do
        v=$(immich_latest_in_major "$m") || continue
        printf 'immich_%s=%s\n' "$m" "$v"; [ "$m" = "$ISS_MAJOR" ] && found=true
    done > "$WORK_DIR/updates"
    # su_available says nothing both for "none" and for "could not look" or "no
    # signing key", so the newest published version is kept next to it.
    if declare -F su_available >/dev/null; then latest=$(su_latest_version) || latest=""; v=$(su_available) || v=""
    else
        latest=$(curl -sS -o /dev/null -w '%{redirect_url}' --connect-timeout 10 --max-time 20 "${REPO_URL}/releases/latest" 2>/dev/null) || latest=""
        latest="${latest##*/tag/v}"; v="$latest"
    fi
    [[ "$latest" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] && printf 'tool_latest=%s\n' "$latest" >> "$WORK_DIR/updates"
    [[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] && printf 'tool=%s\n' "$v" >> "$WORK_DIR/updates"
    if [ "$found" = true ]; then
        cp "$WORK_DIR/updates" "$STATE_DIR/updates.cache.new" && mv -f "$STATE_DIR/updates.cache.new" "$STATE_DIR/updates.cache" \
            && rm -f "$STATE_DIR/updates.fail"
    else touch "$STATE_DIR/updates.fail"; fi
}
iss_refresh() {
    local v cache="$STATE_DIR/updates.cache"
    iss_older "$ISS_RUN_DIR/packages" "$ISS_LOCAL_TTL" && iss_background iss_refresh_local
    if ! iss_missing smartctl; then
        if iss_older "$STATE_DIR/smart.cache" "$ISS_SMART_TTL" || [ "$(iss_smart_disks)" != "$(cat "$ISS_RUN_DIR/smart.disks" 2>/dev/null)" ]; then iss_background iss_refresh_smart; fi
    fi
    v=$(cat "$ISS_DIR/f/version" 2>/dev/null); ISS_MAJOR=$(immich_major "$v"); ISS_MAJOR="${ISS_MAJOR:-$IMMICH_MAX_MAJOR}"
    iss_older "$STATE_DIR/updates.fail" "$ISS_UPDATES_RETRY" || return 0
    if iss_older "$cache" "$ISS_UPDATES_TTL" || ! grep -q "^immich_${ISS_MAJOR}=" "$cache"; then
        iss_background iss_refresh_updates
    fi
}

# ---- Entry -------------------------------------------------------------------
status_json() {
    iss_missing python3 && { api_refuse NO_PYTHON "Thiếu python3 nên không đo được tình trạng máy" "python3 is missing, so the status cannot be measured"; return 1; }
    ( iss_status )
}
iss_status() {
    local n p i all a
    ISS_JOBS=(); ISS_PIDS=(); ISS_LEFT=0
    n="${EPOCHREALTIME//[!0-9]/}"; ISS_DEADLINE=$(( ${n:0:-3} + ISS_BUDGET_MS ))
    mkdir -p -m 700 "$ISS_RUN_DIR" && ISS_DIR=$(mktemp -d "$WORK_DIR/status.XXXXXX") && mkdir "$ISS_DIR"/{f,memo,done} \
        || { api_refuse NO_SPACE "Không ghi được tệp tạm nên không đo được" "Temporary files cannot be written, so nothing could be measured"; return 1; }
    head -1 /proc/stat > "$ISS_DIR/f/cpu0"
    iss_wrap

    APP_DIR=$(state_get APP_DIR); ISS_WAS_INSTALLED=false
    if [ -n "$APP_DIR" ]; then : > "$ISS_DIR/f/app_dir_saved"; else APP_DIR="$DEFAULT_APP_DIR"; fi
    IMMICH_INSTALLED=false; [ -f "$APP_DIR/.env" ] && IMMICH_INSTALLED=true
    # No .env, but the folder lies on a disk that is not mounted: this is a
    # missing disk. Saying "not installed" would invite a second installation.
    if [ "$IMMICH_INSTALLED" = true ]; then ISS_WAS_INSTALLED=true
    elif [ -e "$ISS_DIR/f/app_dir_saved" ] && ! restore_expected_mount_ok "$APP_DIR" >/dev/null 2>&1; then ISS_WAS_INSTALLED=true; fi
    iss_put installed "$ISS_WAS_INSTALLED"

    for p in docker services containers web version db paths health backup net disks modules telegram; do iss_spawn "$p"; done
    while :; do
        all=true
        for p in "${ISS_JOBS[@]}"; do [ -e "$ISS_DIR/done/$p" ] || all=false; done
        iss_left
        if [ "$all" = true ] || [ "$ISS_LEFT" -le 0 ]; then break; fi
        sleep 0.05
    done
    for i in "${!ISS_JOBS[@]}"; do
        p="${ISS_JOBS[i]}"
        [ -e "$ISS_DIR/done/$p" ] || { kill "${ISS_PIDS[i]}" 2>/dev/null; log "status: probe $p did not finish: $(tail -c 300 "$ISS_DIR/err.$p" 2>/dev/null)"; }
    done
    iss_refresh
    for a in "${!API_ACTIONS[@]}"; do printf '%s %s\n' "$a" "${API_ACTIONS[$a]}"; done > "$ISS_DIR/f/actions"
    for a in sec_patch_json sec_signs_json bk_issues_json bk_offline_issue_json headless_issues_json tele_state_json; do
        declare -F "$a" >/dev/null && : > "$ISS_DIR/f/has_$a"
    done

    if iss_assemble > "$ISS_DIR/out" 2>"$ISS_DIR/err" && [ -s "$ISS_DIR/out" ]; then
        api_emit "$(cat "$ISS_DIR/out")"; i=0
        # Remembered once per installation: from now on "no user" means trouble.
        if [ -s "$ISS_DIR/seen" ]; then ( state_set IMMICH_SEEN_USERS "$(cat "$ISS_DIR/seen")" ) </dev/null >/dev/null 2>&1 3>&-; fi
    else
        log "status: $(tail -c 1000 "$ISS_DIR/err")"
        api_refuse STATUS_FAILED "Không ghép được kết quả đo. Xem nhật ký." "The measurements could not be combined. See the log."; i=1
    fi
    rm -rf -- "$ISS_DIR"
    return "$i"
}

iss_assemble() {
    timeout 4 python3 -I - "$ISS_DIR" "$ISS_RUN_DIR" "$STATE_DIR" "$LANG_UI" "$VERSION" "$IMMICH_SECURITY_FLOOR" "$IMMICH_MAX_MAJOR" "$BACKUP_WARN_GB" <<'ISS_PY_END'
import json, os, re, shutil, socket, sys, time
from datetime import datetime

DIR, RUN, STATE, LANG, TOOL, FLOOR = sys.argv[1:7]
MAX_MAJOR, BK_WARN = int(sys.argv[7]), int(sys.argv[8])
NOW = int(time.time())
GIB = 1024 ** 3
TERMINAL = "sudo izz-immich"


def read(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as h:
            return h.read()
    except OSError:
        return None


def fact(name):
    return read(f"{DIR}/f/{name}")


def num(v):
    return int(v) if v is not None and re.fullmatch(r"\d+", v.strip()) else None


def lines(name):
    return [x for x in (fact(name) or "").split("\n") if x.strip()]


def keys(text):
    return dict(x.split("=", 1) for x in (text or "").split("\n") if "=" in x)


def T(vi, en):
    return {"vi": vi, "en": en}


def V(vi, en):
    """A measured value has one text only: in the language of the tool."""
    return en if LANG == "en" else vi


def many(n):
    s = f"{n:,}"
    return s.replace(",", ".") if LANG != "en" else s


def stamp(t):
    return time.strftime("%H:%M %d/%m/%Y", time.localtime(t))


def load(path, default):
    try:
        return json.loads(read(path) or "")
    except ValueError:
        return default


def save(path, value):
    try:
        with open(path + ".new", "w") as h:
            json.dump(value, h)
        os.replace(path + ".new", path)
    except OSError as e:
        print(e, file=sys.stderr)


def ver(v):
    m = re.match(r"v?(\d+)\.(\d+)\.(\d+)(.*)$", v or "")
    return (int(m[1]), int(m[2]), int(m[3]), not m[4]) if m else None      # a pre-release sorts before the release


issues = []
ACTIONS = dict(x.split(" ", 1) for x in lines("actions"))
CALLS = [c for c in ((x.split("\t") + ["", ""])[:3] for x in (read(f"{DIR}/calls") or "").split("\n")) if c[0]]


def ev(vi, en, value):
    return {"label": T(vi, en), "value": str(value)}


def act(id_, vi, en, **args):
    # A button for an action this build does not have would only fail.
    return {"id": id_, "args": args, "label": T(vi, en), "risk": ACTIONS[id_]} if id_ in ACTIONS else None


def guide(vi, en, command=TERMINAL):
    return {"text": T(vi, en), "command": command}


def issue(code, severity, part, title, summary, why, evidence=(), action=None, guide_=None, security=False, tech=""):
    if action is None and guide_ is None:
        guide_ = guide("Mở công cụ trong terminal và chọn Sửa lỗi.", "Open the tool in a terminal and choose Repair.")
    issues.append({"code": code, "severity": severity, "part": part, "title": title, "summary": summary, "why": why,
                   "evidence": list(evidence), "blocked_by": [], "action": action, "guide": None if action else guide_,
                   "security": security, "tech": tech})


def unknown(code, part, vi, en, why_vi="Lệnh đo không trả lời hoặc báo lỗi.", why_en="The measuring command failed or did not answer.", tech=""):
    issue(code + "_UNKNOWN", "info", part, T(f"Không rõ: {vi}", f"Not known: {en}"),
          T("Chưa đo được, nên không thể nói là ổn.", "It could not be measured, so it cannot be called healthy."),
          T(why_vi, why_en), guide_=guide("Đợi 1 phút. Nếu vẫn vậy, mở công cụ và chọn Chẩn đoán.", "Wait a minute. If the problem remains, open the tool and choose Diagnostics."), tech=tech)


def has(*codes):
    return any(i["code"] in codes for i in issues)


installed = fact("installed") == "true"
busy = fact("busy") == "yes"

# ---- Docker and Immich ---------------------------------------------------------
docker = fact("docker") or "unknown"
ping = fact("ping") or "unknown"
required, running = num(fact("svc_required")), num(fact("svc_running"))
lacking, sick = (fact("svc_missing") or "").split(), (fact("svc_unhealthy") or "").split()
listed = fact("svc_listed") == "yes" and bool(required)
version = fact("version")
first = fact("initialized")
assets, users = num(fact("assets")), num(fact("users"))
port = num(fact("port"))

boxes = []
for row in lines("containers"):
    c = row.split("|")
    if len(c) == 6 and num(c[2]) is not None:
        try:
            started = datetime.fromisoformat(re.sub(r"\.\d+", "", c[5]).replace("Z", "+00:00")).timestamp()
        except ValueError:
            started = 0
        boxes.append({"svc": c[0], "id": c[1], "n": int(c[2]), "state": c[3], "exit": c[4], "age": NOW - started})
state_lines = "\n".join(f"{b['svc']}: {b['state']}" + (f" ({b['exit']})" if b["state"] != "running" else "") + f", restarts {b['n']}" for b in boxes)
logs = "\n".join(f"[{b['svc']}] {l}" for b in boxes for l in lines("log_" + re.sub(r"[^A-Za-z0-9-]", "_", b["svc"]))[-5:])
tech = (state_lines + "\n" + logs).strip()
immich, admin = "off", None

if installed:
    if docker == "missing":
        issue("DOCKER_DOWN", "critical", "immich", T("Máy không có Docker", "Docker is not installed"),
              T("Immich cần Docker để chạy.", "Immich needs Docker to run."),
              T("Docker có thể đã bị gỡ. Gỡ Docker không xoá thư mục ảnh.", "Docker may have been removed. Removing it does not delete the photo folder."),
              guide_=guide("Mở công cụ và chọn Sửa lỗi để cài lại Docker.", "Open the tool and choose Repair to install Docker again."))
    elif docker == "down":
        issue("DOCKER_DOWN", "critical", "immich", T("Docker đang tắt", "Docker is stopped"),
              T("Immich chạy trong Docker nên cũng dừng theo.", "Immich runs inside Docker, so it stopped too."),
              T("Docker tắt không có nghĩa là mất ảnh.", "A stopped Docker does not mean photos are gone."),
              [ev("Docker", "Docker", V("không trả lời", "no answer"))], act("docker.start", "Khởi động Docker", "Start Docker"), tech=fact("docker_err") or "")
    elif docker == "unknown":
        unknown("DOCKER_DOWN", "immich", "Docker có chạy không", "whether Docker runs", "Docker không trả lời kịp.", "Docker did not answer in time.")

    if docker in ("down", "missing"):
        immich = {"no": "down", "yes": "ok"}.get(ping, "unknown")
    elif docker == "up" and listed:
        if running == 0:
            immich = "down"
        elif lacking or sick:
            immich = "partial"
        else:
            immich = {"yes": "ok", "no": "noanswer"}.get(ping, "unknown")
    else:
        immich = "unknown"

    count = [ev("Dịch vụ đang chạy", "Services running", f"{running} / {required}")] if required and running is not None else []
    answer = [ev("Immich trả lời", "Immich answers", {"yes": V("có", "yes"), "no": V("không", "no")}.get(ping, "?"))]
    work = [ev("Việc khác đang chạy", "Another operation is running", V("có", "yes"))] if busy else []
    start = act("immich.start", "Khởi động Immich", "Start Immich")
    if immich == "down":
        issue("IMMICH_DOWN", "critical", "immich", T("Immich đã dừng", "Immich is stopped"),
              T("Điện thoại và trình duyệt không vào được.", "Phones and browsers cannot open it."),
              T("Immich dừng không có nghĩa là mất ảnh. Nếu thấy trang tạo tài khoản quản trị, đừng tạo.",
                "A stopped Immich does not mean photos are gone. If you see a page to create an admin account, do not create one."),
              count + answer + work, start, tech=tech)
    elif immich == "partial":
        core = [s for s in lacking + sick if s != "immich-machine-learning"]
        issue("IMMICH_PARTIAL", "critical" if core else "warning", "immich", T("Immich chỉ chạy một phần", "Immich is only partly running"),
              T("Có dịch vụ dừng hoặc không khoẻ.", "Some services are stopped or unhealthy."),
              T("Immich gồm nhiều dịch vụ. Thiếu một dịch vụ thì xem ảnh, tải ảnh hoặc tìm kiếm có thể hỏng.",
                "Immich is made of several services. Without one, viewing, uploading or searching may fail."),
              count + ([ev("Chưa chạy", "Not running", ", ".join(lacking))] if lacking else [])
              + ([ev("Không khoẻ", "Unhealthy", ", ".join(sick))] if sick else []) + work, start, tech=tech)
    elif immich == "noanswer":
        young = any(b["svc"] == "immich-server" and b["age"] < 180 for b in boxes)
        issue("IMMICH_NO_ANSWER", "warning" if young else "critical", "immich", T("Immich không trả lời", "Immich does not answer"),
              T("Vừa khởi động, có thể cần thêm vài phút.", "It just started and may need a few minutes.") if young
              else T("Các dịch vụ đang chạy nhưng Immich không trả lời.", "The services run, but Immich does not answer."),
              T("Có thể Immich đang chuyển đổi database, hoặc đã treo.", "Immich may be converting its database, or it may be stuck."),
              count + answer + work, None if young else act("immich.repair", "Tạo lại dịch vụ, giữ phiên bản", "Recreate the services, same version"),
              guide("Đợi vài phút rồi xem lại. Đừng tắt máy lúc này.", "Wait a few minutes and look again. Do not turn the machine off now.", "") if young else None, tech=tech)
    elif immich == "unknown":
        code = "IMMICH_NO_ANSWER" if docker == "up" and listed else "IMMICH_DOWN"
        unknown(code, "immich", "Immich có chạy đủ không", "whether Immich fully runs", tech=tech)

    # A loop is a restart counter that rises. The last count is kept in /run.
    seen = load(f"{RUN}/restarts.json", {})
    keep, loops, unclear = {}, [], False
    for b in boxes:
        p = seen.get(b["id"]) if isinstance(seen.get(b["id"]), dict) else None
        rose = bool(p) and (b["n"] > p.get("n", 0) or (p.get("rose") and b["n"] == p.get("n")))
        keep[b["id"]] = {"n": b["n"], "rose": rose}
        if b["state"] == "restarting" or (rose and b["age"] < 300):
            loops.append((b, p.get("n") if p else None))
        elif not p and b["n"] > 0 and b["state"] == "running" and b["age"] < 300:
            unclear = True
    if boxes:
        save(f"{RUN}/restarts.json", keep)
    if loops:
        issue("RESTART_LOOP", "critical", "immich", T("Dịch vụ khởi động lại liên tục", "A service keeps restarting"),
              T("Dịch vụ vừa chạy đã dừng, rồi lặp lại.", "A service starts, stops, and starts again."),
              T("Thường do ổ đầy, thiếu ổ dữ liệu hoặc cấu hình sai. Dòng nhật ký bên dưới nói rõ hơn.",
                "The usual causes are a full disk, a missing data disk or a wrong setting. The log lines below say more."),
              [ev(b["svc"], b["svc"], f"{b['state']}, {'' if was is None or was == b['n'] else str(was) + ' → '}{b['n']}") for b, was in loops] + work,
              act("immich.repair", "Tạo lại dịch vụ, giữ phiên bản", "Recreate the services, same version"), tech=tech)
    elif not boxes and fact("containers") is None or unclear:
        unknown("RESTART_LOOP", "immich", "dịch vụ có bị khởi động lại liên tục không", "whether a service keeps restarting",
                "Chưa đọc được số lần khởi động lại, hoặc mới đo lần đầu.", "The restart counters could not be read, or this is the first look.")

# ---- Disk space ------------------------------------------------------------------
free, total, where = num(fact("disk_free")), num(fact("disk_total")), fact("disk_where") or "/"
df_ok = [c for c in CALLS if c[0] == "df" and c[1] == "0" and "avail" in c[2]]
df_bad = [c for c in CALLS if c[0] == "df" and c[1] != "0" and "avail,target" in c[2]]
if not df_ok or (free == 0 and not total):      # a failed df reads as "0 GB"
    free = None
if free is None:
    total = None
if free is not None and free < 20:
    full = free < 5
    clean = act("disk.clean", "Dọn image cũ, nhật ký, cache", "Clear old images, logs and cache", items="images,journal,apt") \
        if where in lines("clean_spots") else None
    issue("DISK_FULL" if full else "DISK_LOW", "critical" if full else "warning", "disk",
          T(f"Ổ đĩa chỉ còn {free} GB", f"Only {free} GB of disk space left"),
          T("Sửa mục này trước." if full else "Nên dọn trước khi đầy.", "Fix this first." if full else "Clear some space before it is full."),
          T("Khi hết chỗ, database của Immich dừng và Immich dừng theo.", "With no space left, the Immich database stops, and Immich with it."),
          [ev("Còn trống", "Free", f"{free} / {total} GB" if total else f"{free} GB"), ev("Vị trí", "Location", where), ev("Nên có ít nhất", "Keep at least", "20 GB")],
          clean, guide("Ổ này chứa ảnh, nên dọn tệp hệ thống không giúp được. Hãy xoá bớt trong Immich, dọn thùng rác, hoặc chuyển sang ổ lớn hơn.",
                       "This disk holds your photos, so clearing system files does not help. Delete some photos in Immich, empty its trash, or move to a larger disk.")
          if where not in lines("clean_spots") else guide("Mở công cụ và chọn Dọn dẹp.", "Open the tool and choose Cleanup."))
elif free is None or df_bad:
    unknown("DISK_FULL", "disk", "ổ đĩa còn bao nhiêu chỗ", "how much disk space is left", tech="\n".join(c[2] for c in df_bad))

# ---- Data disk, database files, markers --------------------------------------------
sets, set_name = [], None
for row in (fact("bk_sets") or "").split("\n"):
    if row.startswith("#"):
        set_name = {"id": row[1:]}
        sets.append(set_name)
    elif set_name is not None and "=" in row:
        k, v = row.split("=", 1)
        set_name.setdefault(k, v)

if installed:
    names = {"app": T("Thư mục Immich", "Immich folder"), "lib": T("Thư mục ảnh", "Photo folder"), "db": T("Thư mục database", "Database folder")}
    db_state = fact("db_state")
    gone, wrong, lost, plugged = {}, {}, [], True
    for k in names:
        m = (fact("mount_" + k) or "").split("\n")
        if len(m) == 5:
            mp, mounted, want, have, here = m
            if mounted == "no" and db_state == "mount":
                gone[mp] = want
                plugged &= here != "no"
            elif mounted == "yes" and want and have and want.lower() != have.lower():
                wrong[mp] = (want, have)
                plugged &= here != "no"
        if k == "lib" and fact("exists_lib") == "no" and not gone:
            lost.append(k)
    if db_state == "mount" and not gone:
        gone[fact("db_state_at")] = ""
    if gone or wrong or lost:
        evid = [ev("Chưa gắn", "Not mounted", f"{mp} (UUID {u or '?'})") for mp, u in gone.items()]
        evid += [ev("Sai ổ", "Wrong disk", f"{mp}: {b}, " + V("cần", "expected") + f" {a}") for mp, (a, b) in wrong.items()]
        evid += [{"label": names[k], "value": f"{fact('path_' + k)}: " + V("không thấy", "not found")} for k in lost]
        issue("DATA_MOUNT_MISSING", "critical", "disk", T("Ổ dữ liệu chưa được gắn", "The data disk is not mounted"),
              T("Máy không thấy nơi chứa dữ liệu Immich.", "The server cannot see where Immich keeps its data."),
              T("Nếu Immich chạy lúc này, nó có thể ghi vào nhầm ổ hoặc hiện như chưa có ảnh. Đừng tạo tài khoản mới.",
                "If Immich runs now, it may write to the wrong disk or look as if there were no photos. Do not create a new account."),
              evid, act("data.mount", "Gắn lại ổ dữ liệu", "Mount the data disk") if (gone or wrong) and plugged else None,
              guide("Kiểm tra dây và nguồn của ổ, cắm lại rồi đợi 1 phút. Nếu vẫn không thấy, mở công cụ và chọn Chẩn đoán.",
                    "Check the cable and power of the disk, plug it in again and wait a minute. If it is still missing, open the tool and choose Diagnostics."))
    elif db_state is None or fact("mounts_readable") != "yes":
        unknown("DATA_MOUNT_MISSING", "disk", "ổ dữ liệu đã gắn đúng chưa", "whether the data disk is mounted")

    if db_state is None or fact("state_readable") != "yes" or (db_state == "restore" and busy):
        unknown("RESTORE_INTERRUPTED", "immich", "lần khôi phục đã xong chưa", "whether a restore has finished",
                "Đang có việc khác chạy, hoặc chưa đọc được dấu trạng thái.", "Another operation is running, or the state could not be read.")
    elif db_state == "restore":
        issue("RESTORE_INTERRUPTED", "critical", "immich", T("Lần khôi phục trước bị ngắt giữa chừng", "The last restore was interrupted"),
              T("Database chưa ở đúng chỗ. Đừng tạo tài khoản mới.", "The database is not in place. Do not create a new account."),
              T("Immich có thể hiện trang tạo tài khoản như máy mới. Trang đó không có nghĩa là mất ảnh.",
                "Immich may show a create-account page, as if this were a new server. That page does not mean photos are gone."),
              guide_=guide("Mở công cụ và chọn Sửa lỗi. Công cụ sẽ hỏi trước khi đưa database cũ về chỗ.", "Open the tool and choose Repair. It asks before it puts the old database back."))

    # Was this installation ever used? Needed before "empty" can mean "lost".
    # Only positive evidence makes it "new": no photo file, and no backup that
    # holds or may hold photos, and no older database. In doubt it counts as used.
    used = (fact("originals") != "no" or bool(fact("s_IMMICH_SEEN_USERS")) and fact("s_IMMICH_SEEN_USERS") == fact("install_id")
            or any(s.get("db", "ok" if "dump" in s else "") == "ok" and num(s.get("assets")) != 0 for s in sets)
            or bool(fact("traces")) or bool(fact("bk_photos")) or (bool(fact("s_BACKUP_UUID")) and fact("bk_right_disk") != "yes"))
    never = guide("Đừng tạo tài khoản, đừng cài lại. Mở công cụ, chọn Sao lưu và khôi phục.", "Do not create an account and do not reinstall. Open the tool and choose Backup and restore.")
    if not (assets or users):
        if db_state == "missing" and used:
            issue("DB_MISSING", "critical", "disk", T("Không thấy tệp database", "The database files are missing"),
                  T("Thư mục database trống hoặc không còn.", "The database folder is empty or gone."),
                  T("Database giữ danh sách ảnh, album và tài khoản. Nếu Immich khởi động lúc này, nó sẽ tạo một database trống.",
                    "The database holds the list of photos, albums and accounts. If Immich starts now, it creates an empty one."),
                  [ev("Thư mục database", "Database folder", fact("db_state_at"))]
                  + ([ev("Còn tệp ảnh trên ổ", "Photo files on disk", V("có", "yes"))] if fact("originals") == "yes" else []), guide_=never)
        elif db_state in (None, "", "unknown"):
            unknown("DB_MISSING", "disk", "tệp database còn không", "whether the database files exist", "Không đọc được thư mục database.", "The database folder could not be read.")
    if users or first == "true":
        if fact("install_id") and fact("s_IMMICH_SEEN_USERS") != fact("install_id"):
            with open(f"{DIR}/seen", "w") as h:
                h.write(fact("install_id"))
    elif users == 0 or first == "false":
        if used:
            issue("DB_LOOKS_EMPTY", "critical", "immich", T("Immich như chưa có tài khoản nào", "Immich looks as if it had no accounts"),
                  T("Đừng tạo tài khoản mới.", "Do not create a new account."),
                  T("Máy này đã từng có dữ liệu, nhưng Immich đang mở một database trống. Thường do ổ dữ liệu chưa gắn hoặc khôi phục dở dang.",
                    "This server had data before, but Immich has opened an empty database. The usual cause is a missing data disk or an unfinished restore."),
                  [ev("Tài khoản trong database", "Accounts in the database", 0 if users == 0 else "0?"), ev("Còn tệp ảnh trên ổ", "Photo files on disk", {"yes": V("có", "yes"), "no": V("không", "no")}.get(fact("originals"), "?"))],
                  guide_=never)
    elif not has("DB_MISSING"):
        unknown("DB_LOOKS_EMPTY", "immich", "database có dữ liệu không", "whether the database holds data", "Immich hoặc database không trả lời.", "Immich or its database did not answer.")

    # ---- Immich version -------------------------------------------------------------
    admin = {"true": True, "false": False}.get(first, None if users is None else users > 0)
    marker, target = fact("s_UPDATE_IN_PROGRESS"), fact("s_UPDATE_TARGET_VERSION") or "?"
    # What immich.update accepts for an open update (flow_update_check): anything
    # else would only be refused, so it gets no button.
    undone = fact("s_UPDATE_STAGE") == "prepared" and version is not None and version == fact("s_UPDATE_FROM_VERSION")
    open_ok = bool(ver(target)) and (undone or version in (None, target))
    if marker is None or fact("state_readable") != "yes" or (marker == "1" and busy):
        unknown("UPDATE_UNVERIFIED", "immich", "lần cập nhật đã xong chưa", "whether an update has finished",
                "Đang có việc khác chạy, hoặc chưa đọc được dấu trạng thái.", "Another operation is running, or the state could not be read.")
    elif marker == "1":
        issue("UPDATE_UNVERIFIED", "warning" if immich == "ok" else "critical", "immich", T("Cập nhật chưa xác minh được", "The update is not verified"),
              T(f"Lần cập nhật lên {target} chưa xong.", f"The update to {target} has not finished."),
              T("Database có thể vẫn đang chuyển sang bản mới. Đừng khởi động lại và đừng đổi về bản cũ.",
                "The database may still be converting. Do not restart, and do not switch back."),
              [ev("Từ", "From", fact("s_UPDATE_FROM_VERSION") or "?"), ev("Lên", "To", target), ev("Bước dừng lại", "Stopped at", fact("s_UPDATE_STAGE") or "?")],
              # Not a repair: the database may still be converting. This only checks,
              # or updates again when the new version was never started.
              act("immich.update", *((f"Cập nhật lên {target}", f"Update to {target}") if undone else (f"Xác minh bản {target}", f"Verify {target}")), version=target) if open_ok else None,
              guide("Mở công cụ và chọn Sửa lỗi.", "Open the tool and choose Repair."), tech=tech)


cache_path = f"{STATE}/updates.cache"
newest = keys(read(cache_path))
cache_age = NOW - os.path.getmtime(cache_path) if os.path.exists(cache_path) else None
cache_ok = cache_age is not None and cache_age < 7 * 86400
offer, ahead = None, None
up_immich = {"id": "immich", "current": version, "available": None, "checked": False, "security": False, "action": None}
if installed:
    cur = ver(version)
    old = cur is not None and cur < ver(FLOOR)
    if cur:
        found = [newest.get(f"immich_{m}") for m in range(cur[0], MAX_MAJOR + 2)]
        found = [v for v in found if ver(v) and ver(v) > cur]
        # The move to v4 starts from v3 only: anything older goes to v3 first.
        top = MAX_MAJOR if cur[0] >= 3 else 3
        offer = next((v for v in found if ver(v)[0] <= top), None)
        ahead = next((v for v in found if ver(v)[0] > top), None)
        up_immich.update(available=offer or ahead, checked=cache_ok and f"immich_{cur[0]}" in newest, security=old,
                         action="immich.update" if offer and "immich.update" in ACTIONS else None)
    if old:
        issue("UPDATE_SECURITY", "warning", "immich", T("Immich thiếu bản vá bảo mật", "Immich lacks a security fix"),
              T("Nên cập nhật hôm nay.", "Update today."),
              T(f"Bản {version} có lỗi bảo mật nghiêm trọng đã được công bố. Cần từ {FLOOR} trở lên.", f"Version {version} has a published, serious security flaw. {FLOOR} or later is needed."),
              [ev("Đang chạy", "Running", version), ev("Đã vá từ", "Fixed in", FLOOR)],
              # The open update comes first; another version would be refused.
              act("immich.update", f"Cập nhật lên {offer}", f"Update to {offer}", version=offer) if offer and marker == "" else None,
              guide("Hoàn tất lần cập nhật đang dở trước.", "Finish the pending update first.") if marker == "1"
              else guide("Mở công cụ và chọn Cập nhật Immich.", "Open the tool and choose Update Immich."), security=True)
    elif cur is None:
        unknown("UPDATE_SECURITY", "immich", "phiên bản Immich đang chạy", "which Immich version runs", "Không đọc được phiên bản của dịch vụ.", "The version of the service could not be read.")
    elif (cache_age is None and os.path.exists(f"{STATE}/updates.fail")) or (cache_age or 0) > 7 * 86400:
        unknown("UPDATE_SECURITY", "system", "có bản Immich mới không", "whether there is a newer Immich", "Máy chưa hỏi được danh sách phiên bản trên GitHub.", "The version list on GitHub could not be read.")

# ---- Backup ------------------------------------------------------------------------
bk_uuid, enabled, h = fact("s_BACKUP_UUID"), fact("bk_enabled") or "unknown", fact("h_backup")
status = keys(fact("bk_status"))
right = fact("bk_right_disk") == "yes"
bk_free = num(fact("bk_free"))
if any(c[0] == "df" and c[1] != "0" and "output=avail " in c[2] for c in CALLS) and bk_free == 0:
    bk_free = None
good = [s for s in sets if s.get("db") == s.get("library") == s.get("config") == "ok"]


def set_time(s):
    try:
        return int(time.mktime(time.strptime(s["id"], "%Y%m%d-%H%M%S")))
    except ValueError:
        return None


last_ok = num(status.get("time")) if status.get("result") == "ok" and status.get("uuid", bk_uuid) == bk_uuid else (set_time(good[0]) if good else None)
last_ev = [ev("Bản tốt gần nhất", "Last good backup", stamp(last_ok) if last_ok else (V("chưa có", "none") if right else "?"))]
run_now = act("backup.run", "Sao lưu ngay", "Back up now")
bk_on = {"yes": True, "no": False}.get(enabled)
disk_rows = load(f"{DIR}/f/disks", {}).get("blockdevices", [])
if installed:
    if enabled == "unknown" or bk_uuid is None:
        bk_on = None
        unknown("BACKUP_OFF", "backup", "sao lưu có bật không", "whether backup is on")
    elif enabled == "no" and not bk_uuid:
        pass        # reported below, once the free disks are known
    elif enabled == "no" or h == "inactive":
        bk_on = False
        issue("BACKUP_TIMER_OFF", "warning", "backup", T("Lịch sao lưu đang tắt", "The backup schedule is off"),
              T("Máy không tự sao lưu mỗi đêm nữa.", "The server no longer backs up every night."),
              T("Ảnh thêm từ nay chỉ có một bản.", "Photos added from now on have no second copy."), last_ev, act("backup.timer", "Bật lại lịch", "Turn the schedule on"))
    elif h is None:
        unknown("BACKUP_FAILED", "backup", "lần sao lưu gần nhất ra sao", "how the last backup went")
    elif not right and fact("bk_mount_read") not in ("yes", "no"):
        unknown("BACKUP_DISK_OFFLINE", "backup", "ổ sao lưu có đang gắn không", "whether the backup disk is mounted")
    elif h == "offline":
        here = fact("bk_plugged") == "yes"
        issue("BACKUP_DISK_OFFLINE", "warning", "backup", T("Không thấy ổ sao lưu", "The backup disk is missing"),
              T("Các đêm tới sẽ không sao lưu được.", "The coming nightly backups cannot run."),
              T("Máy thấy ổ nhưng chưa gắn." if here else "Thường do lỏng dây USB hoặc ổ mất nguồn.", "The disk is connected but not mounted." if here else "Usually a loose USB cable or a disk without power."),
              [ev("Ổ đã đăng ký", "Registered disk", bk_uuid), ev("Máy thấy ổ này", "The server sees it", V("có", "yes") if here else V("không", "no"))],
              act("backup.mount", "Gắn lại ổ sao lưu", "Mount the backup disk") if here else None,
              guide("Kiểm tra dây và nguồn của ổ, cắm lại rồi đợi 1 phút.", "Check the cable and power of the disk, plug it in again and wait a minute.", "") if not here else None)
    else:
        parts = [ev(*n, status[k]) for k, n in (("db", ("Database", "Database")), ("library", ("Ảnh", "Photos")), ("config", ("Cấu hình", "Settings"))) if status.get(k)]
        log = fact("bk_log") or ""
        if h == "failed":
            issue("BACKUP_FAILED", "critical", "backup", T("Lần sao lưu gần nhất thất bại", "The last backup failed"),
                  T("Ảnh mới chưa có bản thứ hai.", "New photos have no second copy yet."),
                  T("Xem phần nào hỏng ở bên dưới, sửa nguyên nhân rồi sao lưu lại.", "See which part failed below, fix the cause, then back up again."), parts + last_ev, run_now, tech=log)
        # Every part is fine and only looks unusual: BACKUP_SUSPECT says that.
        elif h == "partial" and status.get("suspect") and "failed" not in (status.get("db"), status.get("library"), status.get("config")):
            pass
        elif h == "partial":
            issue("BACKUP_PARTIAL", "warning", "backup", T("Bản sao lưu gần nhất chưa đầy đủ", "The last backup is incomplete"),
                  T("Có phần chưa sao lưu được.", "Some parts could not be backed up."),
                  T("Khôi phục từ bản này có thể thiếu ảnh hoặc cấu hình.", "A restore from it may lack photos or settings."), parts + last_ev, run_now, tech=log)
        elif h == "stale" or (h == "unknown" and not status.get("result")):
            age = num(fact("bk_age"))
            issue("BACKUP_STALE", "warning", "backup", T(f"Đã {age // 24} ngày chưa sao lưu được" if age else "Chưa có bản sao lưu nào", f"No backup for {age // 24} days" if age else "There is no backup yet"),
                  T("Ảnh thêm gần đây chỉ có một bản.", "Recent photos have no second copy."),
                  T("Lịch có bật nhưng chưa ra bản mới. Có thể máy tắt vào ban đêm.", "The schedule is on, but there is no new backup. The server may be off at night."), last_ev, run_now, tech=log)
        elif h != "ok":
            unknown("BACKUP_FAILED", "backup", "lần sao lưu gần nhất ra sao", "how the last backup went", "Ghi chú trên ổ không thuộc ổ sao lưu đã đăng ký.", "The note on the disk does not belong to the registered backup disk.")
        if bk_free is None:
            unknown("BACKUP_DISK_LOW", "backup", "ổ sao lưu còn bao nhiêu chỗ", "how much space the backup disk has")
        elif bk_free < BK_WARN:
            issue("BACKUP_DISK_LOW", "warning", "backup", T(f"Ổ sao lưu chỉ còn {bk_free} GB", f"The backup disk has only {bk_free} GB left"),
                  T("Khi đầy, sao lưu sẽ hỏng.", "When it is full, backups fail."),
                  T("Ổ này giữ cả ảnh đã xoá trong Immich nên chỉ đầy thêm.", "It also keeps photos deleted in Immich, so it only fills up."),
                  [ev("Còn trống", "Free", f"{bk_free} GB")], guide_=guide("Chuẩn bị một ổ lớn hơn, rồi mở công cụ và chọn Sao lưu. Đừng tự xoá tệp trong ổ sao lưu.",
                                                                      "Prepare a larger disk, then open the tool and choose Backup. Do not delete files on the backup disk by hand."))

# ---- Disks ---------------------------------------------------------------------------
disks = []
sysd, datad, data_uuid, bk_ok = lines("disks_system"), lines("disks_data"), lines("disks_data_uuid"), lines("disks_backup_ok")


def whole(v):
    return round(int(v) / GIB) if v is not None and str(v).isdigit() else None


def walk(dev, tops, model, usb):
    top = tops or {dev.get("name")}
    model, usb = (dev.get("model") or model or "").strip(), usb or dev.get("tran") == "usb"
    fs, uuid, mounts = dev.get("fstype"), dev.get("uuid"), [m for m in dev.get("mountpoints") or [] if m]
    on_system = bool(top & set(sysd))
    if uuid and fs in ("ext4", "ext3", "xfs", "btrfs", "ntfs", "exfat", "vfat", "hfsplus", "apfs") \
            and not any(m.startswith("/boot") for m in mounts) and not (fs == "vfat" and on_system):
        use = ("backup" if uuid == bk_uuid else "system" if "/" in mounts else "data" if uuid in data_uuid
               else "system" if on_system else "data" if top & set(datad) else "free")
        ok_for = []
        if fs in ("ext4", "xfs", "btrfs"):
            ok_for = {"backup": ["backup"], "free": ["data"] + (["backup"] if uuid in bk_ok else []), "data": ["data"],
                      # "/" stands for the choice "system". Its other partitions are never offered.
                      "system": ["data"] if "/" in mounts else []}[use]
        old = next((d for d in disks if d["uuid"] == uuid), None)
        if not old:
            disks.append({"uuid": uuid, "label": dev.get("label") or (model + (" (USB)" if usb else "")).strip() or dev.get("name") or "", "size_gb": whole(dev.get("size")),
                          "free_gb": whole(dev.get("fsavail")), "fstype": fs, "use": use, "ok_for": ok_for})
    for child in dev.get("children") or []:
        walk(child, top, model, usb)


for row in disk_rows:
    walk(row, None, "", False)


def holds(dev, uuid):
    return dev.get("uuid") == uuid or any(holds(c, uuid) for c in dev.get("children") or [])


# Disks inside the server, for the lights of the bays. The backup disk has its own light. USB disks and memory cards count only when the
# server runs from them. The boot areas of an eMMC (mmcblk0boot0) and virtual disks are no disks.
def inside(r):
    name = str(r.get("name"))
    if r.get("type") != "disk" or int(r.get("size") or 0) <= 0 or re.match(r"(zram|zd|ram|nbd|fd)\d|mmcblk\d+(boot|rpmb)", name):
        return False
    return name in sysd or name in datad or not (r.get("tran") == "usb" or name.startswith("mmcblk") or (bk_uuid and holds(r, bk_uuid)))


# What the disks say about themselves (iss_refresh_smart). None: not known, which is never called healthy in words.
smart = {x[0]: x[1:] for x in (r.split("\t", 3) for r in (read(f"{STATE}/smart.cache") or "").split("\n")) if len(x) == 4}
smart_id = dict(x.split("\t", 1) for x in lines("smart_disks") if "\t" in x)
HOT = T("ổ quá nóng", "the disk is too hot")
MONTH = 30 * 86400
counts = load(f"{STATE}/smart.counts", {})
counts = counts if isinstance(counts, dict) else {}


def fresh_errors(key, n):
    """These counters never go down. Only what was added in the last 30 days, or was there when the disk was first seen, is news."""
    old = counts.get(key)
    if not (isinstance(old, list) and len(old) == 2 and all(type(v) is int for v in old)) or n != old[0]:
        grown = n > 0 and not (isinstance(old, list) and len(old) == 2 and type(old[0]) is int and n < old[0])
        counts[key] = old = [n, NOW if grown else 0]
        save(f"{STATE}/smart.counts", counts)
    return n > 0 and NOW - old[1] < MONTH


def judge(d, name):
    """("ok" | "warn" | "bad" | None, [what was found]) of one answer of smartctl"""
    found, serial = [], str(d.get("serial_number") or name)
    status, nv = d.get("smart_status") or {}, d.get("nvme_smart_health_information_log")
    if nv is not None:
        flags, media, worn = int(nv.get("critical_warning") or 0), int(nv.get("media_errors") or 0), int(nv.get("percentage_used") or 0)
        if flags & ~0x12:                     # all but "too warm" and "cache battery"
            return "bad", [T("ổ tự báo sắp hỏng", "the disk reports that it is failing")]
        if flags & 2:
            found.append(HOT)
        if fresh_errors(serial + "/media", media):
            found.append(T(f"{media} lỗi đọc ghi", f"{media} media errors"))
        if worn >= 100:
            found.append(T(f"đã dùng {worn}% tuổi thọ", f"{worn}% of its rated life used"))
        return ("warn" if found else "ok"), found
    if status.get("passed") is None:
        return None, []
    if status["passed"] is False:
        scsi = status.get("scsi") or {}
        if scsi.get("asc") == 11:             # a SAS disk that warns, for example about heat
            return "warn", [HOT if scsi.get("ascq") == 1 else T("ổ tự đưa ra cảnh báo", "the disk gives a warning")]
        return "bad", [T("ổ tự báo sắp hỏng", "the disk reports that it is failing")]
    for row in (d.get("ata_smart_attributes") or {}).get("table") or []:
        n, called = int((row.get("raw") or {}).get("value") or 0), row.get("name")
        if called == "Current_Pending_Sector" and n > 0:
            found.append(T(f"{n} vùng khó đọc", f"{n} sectors that are hard to read"))
        elif called == "Offline_Uncorrectable" and fresh_errors(serial + "/uncorrectable", n):
            found.append(T(f"{n} vùng không đọc được", f"{n} unreadable sectors"))
        elif row.get("when_failed") == "now" and (row.get("flags") or {}).get("prefailure"):
            found.append(T(f"{called} đã xuống dưới ngưỡng của hãng", f"{called} is below the maker's limit"))
    return ("warn" if found else "ok"), found


verdicts, silent = {}, set()


def health(dev):
    name = str(dev.get("name"))
    if name not in verdicts:
        got = None, []
        when, id_, doc = smart.get(name, ("", "", ""))
        if (read(f"{fact('sys_block')}/{name}/device/state") or "").strip() in ("offline", "transport-offline", "dead"):
            got = "bad", [T("ổ không còn trả lời", "the disk no longer answers")]
        elif doc:
            try:
                got = judge(json.loads(doc), name)
            except (ValueError, TypeError, AttributeError):
                pass
            if id_ != smart_id.get(name):             # an answer from before the restart, perhaps of another disk
                if got[0] in ("warn", "bad"):
                    silent.add(name)                  # not asked again yet: that is not the same as repaired
                got = None, []
            elif got[0] == "ok" and NOW - (num(when) or 0) > 6 * 3600:
                got = None, []
        verdicts[name] = got
    return verdicts[name]


def at_root(dev):
    return "/" in (dev.get("mountpoints") or []) or any(at_root(c) for c in dev.get("children") or [])


# One entry for each disk, the main one first: the order of the bays. Without the list of system disks or the backup disk's id it would be a guess.
drives = None
if disk_rows and sysd and bk_uuid is not None:
    drives = [{"name": r["name"], "label": (r.get("model") or r["name"]).strip(), "size_gb": whole(r.get("size")), "health": health(r)[0]}
              for r in sorted(filter(inside, disk_rows), key=lambda r: not at_root(r))]


def called(r):
    return (r.get("model") or r["name"]).strip()


def ill(part_, prefix, rows):
    """One issue for the failing disks and one for those with a warning."""
    back = part_ == "backup"
    for word, code, sev in (("bad", "FAILING", "critical"), ("warn", "WARNING", "warning")):
        them = [(r, health(r)[1]) for r in rows if health(r)[0] == word]
        if not them:
            continue
        name, hot = called(them[0][0]), all(f == [HOT] for _, f in them)
        vi, en = f"Ổ sao lưu {name}" if back else f"Ổ {name}", f"Backup disk {name}" if back else f"Disk {name}"
        fix = guide("Chuẩn bị một ổ mới, rồi mở công cụ và chọn Sao lưu để đăng ký ổ đó.", "Get a new disk, then open the tool and choose Backup to register it.") if back \
            else guide("Sao lưu ngay, rồi mới thay ổ. Muốn xem số đo đầy đủ, chạy lệnh dưới đây.", "Back up now, then replace the disk. The command below shows all its values.", f"sudo smartctl -a /dev/{them[0][0]['name']}")
        title, todo = (T(f"{vi} sắp hỏng", f"{en} is failing"), T("Nên thay ổ này càng sớm càng tốt.", "Replace this disk as soon as you can.")) if word == "bad" \
            else (T(f"{vi} có dấu hiệu xuống cấp", f"{en} shows wear"), T("Ổ vẫn chạy, nhưng nên theo dõi và chuẩn bị ổ thay.", "It still works. Keep an eye on it and have a replacement ready."))
        why = T("Nếu ổ này hỏng, bạn mất bản sao thứ hai của ảnh.", "If it fails, the second copy of your photos is gone.") if back else T("Nếu ổ này hỏng, dữ liệu trên nó sẽ mất.", "If it fails, what is on it is lost.")
        if hot:
            title, todo = T(f"{vi} quá nóng", f"{en} is too hot"), T("Ổ vẫn chạy.", "It still works.")
            why, fix = T("Nóng lâu ngày làm ổ chậm và mau hỏng.", "Heat slows a disk down and shortens its life."), guide("Kiểm tra quạt và bụi trong máy, và để máy ở chỗ thoáng.", "Check the fans and the dust in the machine, and give it some air.", "")
        issue(f"{prefix}_{code}", sev, part_, title, todo, why, [ev(called(r), called(r), "; ".join(V(f["vi"], f["en"]) for f in found)) for r, found in them], guide_=fix)
    if not has(f"{prefix}_FAILING") and any(r["name"] in silent for r in rows):
        unknown(f"{prefix}_FAILING", part_, "ổ từng báo lỗi nay ra sao", "how the disk that had trouble is doing", "Ổ chưa trả lời từ lần khởi động gần nhất.", "The disk has not answered since the last restart.")


if installed:
    ill("disk", "DISK", list(filter(inside, disk_rows)))
    if bk_uuid:
        ill("backup", "BACKUP_DISK", [r for r in disk_rows if r.get("type") == "disk" and holds(r, bk_uuid) and not inside(r)])
bk_present = any(holds(r, bk_uuid) for r in disk_rows) if disk_rows and bk_uuid else None

if installed and enabled == "no" and bk_uuid == "":
    spare = [d for d in disks if d["use"] == "free" and "backup" in d["ok_for"]]
    issue("BACKUP_OFF", "warning", "backup", T("Chưa bật sao lưu", "Backup is off"), T("Hỏng ổ chính là mất ảnh.", "If the main disk fails, the photos are gone."),
          T("Ảnh mới có một bản. Cần một ổ khác để giữ bản thứ hai.", "There is only one copy of your photos. A second copy needs a second disk."),
          [ev("Ổ dùng được", "Usable disks", ", ".join(d["label"] for d in spare) or V("không có", "none"))],
          act("backup.setup", f"Sao lưu vào ổ {spare[0]['label']}", f"Back up to {spare[0]['label']}", disk=spare[0]["uuid"]) if len(spare) == 1 else None,
          guide("Cắm một ổ khác đã định dạng ext4, rồi mở công cụ và chọn Sao lưu.", "Connect another disk formatted as ext4, then open the tool and choose Backup."))

# ---- Network ---------------------------------------------------------------------------
ts, lan, loop = fact("ts") or "unknown", fact("lan_open") or "unknown", fact("loop_only")
tj = load(f"{DIR}/f/ts_json", {}) if ts == "yes" else {}
tj = tj if isinstance(tj, dict) else {}
me = tj.get("Self") or {}
state = tj.get("BackendState")
serve = [x.split(" ") for x in lines("serve")]
phones = sum(1 for p in (tj.get("Peer") or {}).values() if isinstance(p, dict) and str(p.get("OS", "")).lower() in ("ios", "android"))
net = "off"
if ts != "missing":
    if ts == "unknown" or (ts == "yes" and not state):
        net = "unknown"
        unknown("TAILSCALE_DOWN", "net", "Tailscale có chạy không", "whether Tailscale runs")
    elif state == "NeedsLogin" and tj.get("HaveNodeKey") is not True and fact("s_FW_MODE") != "tailscale-only":
        net = "off"         # installed but never signed in: not in use, nothing is broken
    elif ts == "no" or state != "Running" or me.get("Online") is False or fact("ts_ok") == "false":
        net = "down"
        issue("TAILSCALE_DOWN", "warning", "net", T("Tailscale mất kết nối", "Tailscale is not connected"),
              T("Không vào được máy từ xa.", "The server cannot be reached from outside."),
              T("Trong nhà có thể vẫn dùng được. Thường cần đăng nhập lại Tailscale.", "It may still work at home. Usually Tailscale needs a new sign-in."),
              [ev("Trạng thái", "State", V("dịch vụ không chạy", "service not running") if ts == "no" else state + ("" if me.get("Online", True) else ", offline"))],
              act("tailscale.up", "Kết nối lại Tailscale", "Reconnect Tailscale"),
              guide("Chạy lệnh này rồi mở liên kết đăng nhập được in ra.", "Run this command and open the sign-in link it prints.", "sudo tailscale up"))
    else:
        net = "up"
        exp = me.get("KeyExpiry")
        if exp:
            try:
                days = (datetime.fromisoformat(re.sub(r"\.\d+", "", exp).replace("Z", "+00:00")).timestamp() - NOW) / 86400
            except ValueError:
                days = None
            if days is None:
                unknown("TAILSCALE_KEY_EXPIRING", "net", "khoá Tailscale còn hạn bao lâu", "when the Tailscale key expires")
            elif days < 14:
                issue("TAILSCALE_KEY_EXPIRING", "warning", "net", T(f"Khoá Tailscale còn {max(0, int(days))} ngày", f"The Tailscale key expires in {max(0, int(days))} days"),
                      T("Hết hạn là không vào được từ xa.", "After that, remote access stops."), T("Tailscale đặt hạn cho mỗi máy. Máy chủ ở nhà nên tắt hạn này.", "Tailscale sets an expiry for each machine. A home server should not have one."),
                      [ev("Hết hạn", "Expires", exp[:10])],
                      guide_=guide("Mở https://login.tailscale.com/admin/machines, chọn máy này, bấm Disable key expiry.", "Open https://login.tailscale.com/admin/machines, pick this machine, choose Disable key expiry.", ""))


def port_of(url):
    m = re.search(r":(\d+)/?$", url or "")
    return int(m[1]) if m else None


mine = [s[0] for s in serve if port and len(s) > 1 and port_of(s[1]) == port]
fw = [fact(k) for k in ("fw_timer", "fw_rules", "fw_on")]
if installed:
    if net == "up" and fact("serve_read") != "yes":
        unknown("SERVE_MISMATCH", "phone", "địa chỉ cho điện thoại có đúng không", "whether the phone address is right")
    elif net == "up" and not mine and loop == "yes":
        taken = next((s for s in serve if len(s) > 1 and not re.search(r":\d+$", s[0])), None)
        issue("SERVE_MISMATCH", "warning", "phone", T("Điện thoại chưa có địa chỉ để vào Immich", "Phones have no address for Immich"),
              T("Địa chỉ Tailscale đang trỏ sang chỗ khác." if serve else "Chưa mở địa chỉ Tailscale cho Immich.", "The Tailscale address leads somewhere else." if serve else "No Tailscale address is open for Immich."),
              T("Immich chỉ nhận kết nối trong chính máy chủ, nên điện thoại cần địa chỉ Tailscale.", "Immich only accepts connections on the server itself, so phones need the Tailscale address."),
              [ev("Cổng Immich", "Immich port", port), ev("Địa chỉ đang trỏ tới", "The address leads to", taken[1] if taken else V("không có", "none"))],
              act("tailscale.serve", "Mở địa chỉ cho Immich", "Open the address for Immich"))
    if lan == "yes":
        issue("LAN_EXPOSED", "warning", "net", T("Immich mở ra cả mạng trong nhà", "Immich is open to the whole home network"),
              T("Ai cùng Wi-Fi cũng mở được trang đăng nhập.", "Anyone on the same Wi-Fi can open the sign-in page."),
              T("Kết nối này không mã hoá. Nếu nhà bạn cố ý dùng như vậy thì có thể để nguyên.", "This connection is not encrypted. If your home uses it on purpose, you can leave it."),
              [ev("Cổng", "Port", port)], guide_=guide("Mở công cụ và chọn Bảo mật mạng.", "Open the tool and choose Network security."), security=True)
    elif lan != "no":
        unknown("LAN_EXPOSED", "net", "Immich có mở ra mạng trong nhà không", "whether Immich is open to the home network")
    if fact("s_FW_MODE") == "tailscale-only":
        if "no" in fw:
            word = {"yes": V("đúng", "right"), "no": V("sai", "wrong")}
            issue("FIREWALL_DRIFT", "warning", "net", T("Tường lửa không còn như đã đặt", "The firewall is no longer as you set it"),
                  T("Máy có thể đang mở nhiều hơn bạn nghĩ.", "The server may be more open than you think."),
                  T("Bạn đã chọn chỉ cho vào qua Tailscale. Tường lửa tắt, hoặc luật chưa theo kịp mạng Docker.", "You chose access through Tailscale only. The firewall is off, or its rules do not match the Docker networks."),
                  [ev("Tường lửa bật", "Firewall on", word.get(fw[2], "?")), ev("Luật khớp mạng Docker", "Rules match Docker", word.get(fw[1], "?")), ev("Tự đồng bộ", "Automatic sync", word.get(fw[0], "?"))],
                  guide_=guide("Mở công cụ và chọn Bảo mật mạng.", "Open the tool and choose Network security."), security=True)
        elif fw != ["yes"] * 3:
            unknown("FIREWALL_DRIFT", "net", "tường lửa có còn đúng không", "whether the firewall is still right")

    # Only when Immich is set up to use a GPU: an idle GPU is not a problem.
    if fact("accel") == "yes" and fact("gpu_ready") != "true":
        gpu = fact("gpu_type")
        pci_bad = [c for c in CALLS if c[0] == "lspci" and c[1] != "0"] or any(c[0] == "nvidia-smi" and c[1] in ("124", "125", "137") for c in CALLS)
        if gpu is None or pci_bad:
            unknown("GPU_UNAVAILABLE", "system", "GPU có dùng được không", "whether the GPU works")
        else:
            issue("GPU_UNAVAILABLE", "warning", "system", T("Không dùng được GPU", "The GPU cannot be used"), T("Xử lý video và nhận diện ảnh sẽ chậm hoặc lỗi.", "Video and image recognition will be slow or fail."),
                  T("Immich được đặt để dùng GPU nhưng máy chưa thấy driver hoặc GPU.", "Immich is set to use a GPU, but the driver or the GPU is not found."),
                  [ev("GPU", "GPU", V("không thấy", "not found") if gpu == "NONE" else gpu)], guide_=guide("Khởi động lại máy một lần. Nếu vẫn vậy, mở công cụ và chọn Sửa lỗi.", "Restart the server once. If the problem remains, open the tool and choose Repair."))

# ---- Other modules -----------------------------------------------------------------------
SHAPE = {"summary": None, "why": None, "evidence": [], "blocked_by": [], "action": None, "guide": None, "security": False, "tech": ""}


def foreign(text):
    """Issues from a JSON array or from one object per line; None when unreadable."""
    out, pos, dec = [], 0, json.JSONDecoder()
    text = (text or "").strip()
    try:
        while pos < len(text):
            v, pos = dec.raw_decode(text, pos)
            out += v if isinstance(v, list) else [v]
            while pos < len(text) and text[pos].isspace():
                pos += 1
    except ValueError:
        return None
    for i in out:
        if not (isinstance(i, dict) and re.fullmatch(r"[A-Z_]{3,60}", str(i.get("code"))) and i.get("severity") in ("critical", "warning", "info")
                and i.get("part") in ("phone", "net", "immich", "disk", "backup", "system") and isinstance(i.get("title"), dict)):
            return None
    return [{**SHAPE, "summary": i["title"], "why": i["title"], **i} for i in out]


for name, code, vi, en in (("bk_issues_json", "BACKUP_CORRUPT", "bản sao lưu có bị hỏng không", "whether the backup is damaged"),
                           ("bk_offline_issue_json", "BACKUP_OFFLINE_OLD", "bản sao rút khỏi máy còn mới không", "whether the offline copy is recent")):
    text = fact("mod_" + name)
    if not installed or fact("has_" + name) is None:
        continue
    got = foreign(text)
    # No answer at all (the probe ran out of time) is "not known", never "nothing wrong".
    if text is None or got is None or (name == "bk_issues_json" and not text.strip()):
        unknown(code, "backup", vi, en)
    issues += [i for i in got or [] if not has(i["code"])]
text = fact("mod_headless_issues_json")
got = foreign(text)
if fact("has_headless_issues_json") is not None and (text is None or got is None) and not has("DISK_LOW_UNKNOWN"):
    unknown("DISK_LOW", "system", "ổ hệ thống còn chỗ chưa dùng không", "whether the system disk has unused space")
for i in got or []:
    low = next((x for x in issues if x["code"] in ("DISK_FULL", "DISK_LOW")), None)
    if i["code"].endswith("_UNKNOWN"):
        i["part"] = "system"            # unused LVM space says nothing about free space
    if low and i["code"] == "DISK_LOW":     # one code, one issue: add the hint to the real problem
        low["evidence"] += i["evidence"]
        low["guide"] = low["guide"] and i["guide"]
    else:
        issues.append(i)
# What apt would install, by component. Read here because an issue offers it too.
pk = read(f"{RUN}/packages") or ""
pkv = keys(pk)
inst = re.findall(r"^Inst (\S+)(?: \[[^\]]*\])? \((\S+) ([^)]*)", pk, re.M)
apt = pkv.get("apt") == "yes"
groups = {"docker": ("docker-ce", "docker.io"), "tailscale": ("tailscale",)}
patches = [x for x in inst if not any(x[0] in g for g in groups.values())]
for name, code, vi, en in (("sec_patch", "PATCHES_PENDING", "máy đã vá đủ chưa", "whether the server is patched"),
                           ("sec_signs", "SIGNS_OF_INTRUSION", "có dấu hiệu bất thường không", "whether there are unusual signs")):
    if fact(f"has_{name}_json") is None:
        continue
    path = f"{RUN}/{name}.json"
    fresh = os.path.exists(path) and NOW - os.path.getmtime(path) < 1800
    got = foreign(read(path)) if fresh and (read(path) or "").strip() else None
    if got is None:
        unknown(code, "system", vi, en, "Đang kiểm tra lần đầu, hoặc lần kiểm tra bị lỗi.", "The first check is still running, or the check failed.")
    for i in got or []:
        # Only for Ubuntu's own packages: that is what this button installs, and what the helper accepts.
        if i["code"] == "PATCHES_PENDING" and patches and "system.update" in ACTIONS:
            i["action"], i["guide"] = act("system.update", f"Cài {len(patches)} bản vá Ubuntu", f"Install {len(patches)} Ubuntu update{'s' if len(patches) > 1 else ''}", what="ubuntu"), None
    issues += got or []

# ---- Telegram bot: a bot that fails cannot say so itself ------------------------------------
telegram = None
try:
    telegram = json.loads(fact("telegram") or "null")
except ValueError:
    pass
telegram = telegram if isinstance(telegram, dict) else {"enabled": True, "state": "unknown"} if fact("has_tele_state_json") is not None else None
tg = (telegram or {}).get("state")
tg_words = {"revoked": ("Telegram không nhận token của bot nữa.", "Telegram no longer accepts the token of the bot."),
            "conflict": ("Có chương trình khác đang dùng cùng token.", "Another program is using the same token."),
            "stopped": ("Dịch vụ của bot đã dừng.", "The service of the bot has stopped."),
            "offline": ("Hơn một giờ nay bot không nối được tới Telegram.", "The bot has had no connection to Telegram for more than an hour.")}
tg_guide = guide("Xem chi tiết bằng lệnh này trên máy chủ.", "See the details with this command on the server.", "sudo izz-immich telegram status")
if tg == "unknown":
    unknown("TELEGRAM_FAILED", "system", "bot Telegram có hoạt động không", "whether the Telegram bot works", "Bot chưa báo tình trạng.", "The bot has not reported its state.")
elif tg in tg_words and (tg != "offline" or (telegram.get("since") and NOW - telegram["since"] > 3600)):
    issue("TELEGRAM_FAILED", "warning", "system", T("Bot Telegram không hoạt động", "The Telegram bot is not working"), T(*tg_words[tg]),
          T("Bạn sẽ không nhận được cảnh báo qua Telegram.", "You will not get alerts through Telegram."), guide_=tg_guide)
telegram = telegram and {k: telegram.get(k) for k in ("enabled", "state", "recipients", "last_sent_at")}      # what the page knows

# ---- Root causes ---------------------------------------------------------------------------
STOPPED = ["IMMICH_DOWN", "IMMICH_PARTIAL", "IMMICH_NO_ANSWER"]
DATA = ["DATA_MOUNT_MISSING", "RESTORE_INTERRUPTED", "DB_MISSING"]
ORDER = ["DISK_FAILING", "DISK_FULL", "DATA_MOUNT_MISSING", "DOCKER_DOWN", "RESTORE_INTERRUPTED", "DB_MISSING", "DB_LOOKS_EMPTY", "UPDATE_UNVERIFIED", "RESTART_LOOP", *STOPPED,
         "SIGNS_OF_INTRUSION", "BACKUP_CORRUPT", "BACKUP_SUSPECT", "BACKUP_OFF", "BACKUP_TIMER_OFF", "BACKUP_DISK_OFFLINE", "BACKUP_DISK_FAILING", "BACKUP_DISK_LOW", "BACKUP_FAILED", "BACKUP_PARTIAL", "BACKUP_STALE", "BACKUP_OFFLINE_OLD",
         "UPDATE_SECURITY", "TAILSCALE_DOWN", "SERVE_MISMATCH", "LAN_EXPOSED", "FIREWALL_DRIFT", "TAILSCALE_KEY_EXPIRING", "DISK_LOW", "DISK_WARNING", "BACKUP_DISK_WARNING", "REBOOT_REQUIRED", "GPU_UNAVAILABLE", "PATCHES_PENDING", "TELEGRAM_FAILED"]
CAUSES = {
    "DOCKER_DOWN": ["DISK_FULL"], "RESTORE_INTERRUPTED": ["DATA_MOUNT_MISSING"], "DB_MISSING": ["DATA_MOUNT_MISSING", "RESTORE_INTERRUPTED"],
    "DB_LOOKS_EMPTY": ["DATA_MOUNT_MISSING", "RESTORE_INTERRUPTED"], "UPDATE_UNVERIFIED": ["DISK_FULL", "DOCKER_DOWN", *DATA],
    "RESTART_LOOP": ["DISK_FULL", "DOCKER_DOWN", "UPDATE_UNVERIFIED", *DATA],
    **{c: ["DISK_FULL", "DOCKER_DOWN", "UPDATE_UNVERIFIED", "RESTART_LOOP", *DATA] for c in STOPPED},
    "UPDATE_SECURITY": ["DISK_FULL", "DOCKER_DOWN", "UPDATE_UNVERIFIED", "RESTART_LOOP", "DB_LOOKS_EMPTY", *DATA, *STOPPED],
    "BACKUP_FAILED": ["DOCKER_DOWN", "RESTART_LOOP", "BACKUP_DISK_FAILING", "BACKUP_DISK_LOW", "IMMICH_DOWN", *DATA], "BACKUP_PARTIAL": ["BACKUP_DISK_LOW", "DATA_MOUNT_MISSING"],
    "BACKUP_STALE": ["DOCKER_DOWN", "IMMICH_DOWN"], "SERVE_MISMATCH": ["TAILSCALE_DOWN"], "GPU_UNAVAILABLE": ["REBOOT_REQUIRED"],
}
UNKNOWN_CAUSES = ["DISK_FULL", "DOCKER_DOWN", "RESTART_LOOP", "IMMICH_DOWN", *DATA]     # why something cannot be asked
VIA_IMMICH = ("IMMICH_", "RESTART_LOOP", "DB_LOOKS_EMPTY", "UPDATE_SECURITY", "FIREWALL_DRIFT")
present = {i["code"] for i in issues}


def ancestors(code):
    base = code.removesuffix("_UNKNOWN")
    todo = list(CAUSES.get(base, []))
    if base != code:
        todo = UNKNOWN_CAUSES if base.startswith(VIA_IMMICH) else []
    out, todo = set(), [c for c in todo if c in present and c != code]
    while todo:
        c = todo.pop()
        if c not in out:
            out.add(c)
            todo += [x for x in CAUSES.get(c, []) if x in present and x != code]
    return sorted(out, key=ORDER.index)


RANK = {"critical": 0, "warning": 1, "info": 2}
for i in issues:
    i["blocked_by"] = list(dict.fromkeys(ancestors(i["code"]) + [c for c in i["blocked_by"] if c in present and c != i["code"]]))
    # Starting Immich over missing data makes PostgreSQL create an empty database.
    if i["action"] and i["action"]["id"] in ("immich.start", "immich.repair", "immich.update") and present & {*DATA, "DB_LOOKS_EMPTY"}:
        i["action"], i["guide"] = None, guide("Đừng khởi động lúc này. Sửa mục dữ liệu ở trên trước.", "Do not start it now. Fix the data problem above first.")
rank = {}
for i in issues:            # a cause is at least as urgent as what it causes
    for c in [i["code"], *i["blocked_by"]]:
        rank[c] = min(rank.get(c, 9), RANK[i["severity"]])


def place(i):
    base = i["code"].removesuffix("_UNKNOWN")
    return rank[i["code"]], ORDER.index(base) if base in ORDER else 99


issues.sort(key=place)

# ---- Parts ------------------------------------------------------------------------------------
# Not tested lately is worth a notice, but the last backup itself did succeed.
MILD = ("BACKUP_CORRUPT_UNKNOWN", "BACKUP_OFFLINE_OLD_UNKNOWN", "DISK_FAILING_UNKNOWN", "BACKUP_DISK_FAILING_UNKNOWN")


def look(part, but=()):
    mine_ = [i for i in issues if i["part"] == part and i["code"] not in but]
    for sev, word in (("critical", "bad"), ("warning", "warn")):
        if any(i["severity"] == sev for i in mine_):
            return word
    return "unknown" if any(i["code"].endswith("_UNKNOWN") and i["code"] not in MILD for i in mine_) else "ok"


def part(state_, vi, en):
    return {"state": state_, "fact": T(vi, en)}


NOT_KNOWN = ("không rõ", "not known")
if not installed:
    p_immich = part("off", "chưa cài", "not installed")
    p_backup = part("off", "chưa bật", "off")
    p_phone = part("off", "chưa nối", "not linked")
else:
    words = {"down": ("đã dừng", "stopped"), "partial": ("chạy một phần", "partly running"), "noanswer": ("không trả lời", "no answer"), "unknown": NOT_KNOWN}
    p_immich = part(look("immich"), *(words.get(immich) or ((version, version) if version else ("đang chạy", "running"))))
    if immich == "ok" and p_immich["state"] == "ok" and fact("initialized") == "false":
        p_immich["fact"] = T("chưa có tài khoản", "no account yet")
    bw = {"BACKUP_FAILED": ("lần cuối hỏng", "last run failed"), "BACKUP_DISK_OFFLINE": ("không thấy ổ", "disk missing"), "BACKUP_TIMER_OFF": ("lịch đang tắt", "schedule off"),
          "BACKUP_PARTIAL": ("chưa đầy đủ", "incomplete"), "BACKUP_STALE": ("đã cũ", "out of date"), "BACKUP_DISK_LOW": ("ổ sắp đầy", "disk nearly full"),
          "BACKUP_DISK_FAILING": ("ổ sắp hỏng", "disk failing"), "BACKUP_DISK_WARNING": ("nên xem ổ", "check the disk"),
          "BACKUP_CORRUPT": ("có tệp hỏng", "damaged files"), "BACKUP_SUSPECT": ("bất thường", "looks unusual")}
    lb = look("backup")
    hit_ = next((bw[i["code"]] for i in issues if i["code"] in bw and i["severity"] != "info"), None)
    p_backup = part("off", "chưa bật", "off") if has("BACKUP_OFF") else part(lb, *(hit_ or (NOT_KNOWN if lb == "unknown" else ("còn mới", "recent"))))
    lp = look("phone")
    if immich in ("down", "partial", "noanswer"):
        p_phone = part("warn", "chưa vào được", "cannot connect")
    elif lp != "ok":
        p_phone = part(lp, *(("chưa có địa chỉ", "no address") if lp != "unknown" else NOT_KNOWN))
    elif immich == "unknown" or (net == "unknown" and lan != "yes"):
        p_phone = part("unknown", *NOT_KNOWN)
    elif mine and net == "up":
        p_phone = part("ok", f"{phones} điện thoại", f"{phones} phone" + ("s" if phones != 1 else "")) if phones else part("ok", "vào được từ xa", "reachable remotely")
    elif lan == "yes":
        p_phone = part("ok", "chỉ trong nhà", "home network only")
    else:
        p_phone = part("off", "chưa nối", "not linked")

ln = look("net")
if net == "off" and ln == "ok":
    p_net = part("off", "chưa bật", "off")
else:
    p_net = part(ln, *(NOT_KNOWN if ln == "unknown" else ("mất kết nối", "disconnected") if net == "down" else ("tường lửa bị lệch", "firewall changed") if has("FIREWALL_DRIFT")
                       else ("mở trong mạng nhà", "open at home") if lan == "yes" else ("đã nối", "connected")))
ld = look("disk")
sick_bay = [next((n + 1 for n, d in enumerate(drives or []) if d["health"] == x), 0) for x in ("bad", "warn")]
p_disk = part(ld, *(("chưa gắn ổ dữ liệu", "data disk missing") if has("DATA_MOUNT_MISSING") else ("thiếu database", "database missing") if has("DB_MISSING")
                    else (f"ổ {sick_bay[0]} sắp hỏng", f"disk {sick_bay[0]} is failing") if has("DISK_FAILING") and sick_bay[0]
                    else (f"ổ {sick_bay[1]} nên xem", f"check disk {sick_bay[1]}") if has("DISK_WARNING") and sick_bay[1] and ld == "warn"
                    else (f"còn {free} GB", f"{free} GB free") if free is not None else NOT_KNOWN))

# The colour of each bay. The main disk also answers for space, mounts and the database; the others only for themselves.
for n, d in enumerate(drives or []):
    d["state"] = "unknown" if d["name"] in silent else d["health"] or "ok"          # there, and nothing bad reported; "health" says whether it was measured
    if n == 0:
        rest = look("disk", ("DISK_FAILING", "DISK_WARNING"))
        d["state"] = next((x for x in ("bad", "warn", "unknown") if x in (rest, d["state"])), "ok")

real = {i["severity"] for i in issues}
blind = any(i["code"].endswith("_UNKNOWN") and i["code"] not in MILD and i["part"] in ("immich", "disk", "backup") for i in issues)
if installed and (docker == "unknown" or immich == "unknown"):
    overall = "unknown"
else:
    overall = "bad" if "critical" in real else "warn" if "warning" in real else "unknown" if blind else "ok"


# ---- Numbers of the machine ------------------------------------------------------------------------
def cpu(text):
    v = [int(x) for x in (text or "").split()[1:9]]
    return (sum(v), v[3] + v[4]) if len(v) == 8 else None


# The load since the last call; right after start only the time of this call,
# which includes the measuring itself.
now_cpu, before = cpu((read("/proc/stat") or "").split("\n")[0]), load(f"{RUN}/cpu.json", None)
if not (isinstance(before, list) and len(before) == 3 and 5 <= NOW - before[0] <= 600 and now_cpu and now_cpu[0] > before[1]):
    first_cpu = cpu(fact("cpu0"))
    before = [0, *first_cpu] if first_cpu else None
cpu_pct = None
if now_cpu and before and now_cpu[0] > before[1]:
    cpu_pct = max(0, min(100, round(100 * (1 - (now_cpu[1] - before[2]) / (now_cpu[0] - before[1])))))
if now_cpu:
    save(f"{RUN}/cpu.json", [NOW, *now_cpu])
mem = {k: int(v) for k, v in re.findall(r"^(\w+):\s+(\d+) kB", read("/proc/meminfo") or "", re.M)}
ram = round(mem["MemTotal"] / 1048576, 1) if "MemTotal" in mem else None
temps = []
try:
    for d in os.listdir("/sys/class/hwmon"):
        base = f"/sys/class/hwmon/{d}"
        if (read(f"{base}/name") or "").strip() in ("coretemp", "k10temp", "zenpower", "cpu_thermal"):
            temps += [num(read(f"{base}/{x}")) for x in os.listdir(base) if re.fullmatch(r"temp\d+_input", x)]
except OSError:
    pass
temps = [t for t in temps if t]
osr = keys(read("/etc/os-release"))
up = read("/proc/uptime")

# ---- Updates of the system, links --------------------------------------------------------------------
waiting = V(f"{len(patches)} bản vá", f"{len(patches)} patches")
if installed and fact("s_UPDATE_IN_PROGRESS") == "1" and ver(fact("s_UPDATE_TARGET_VERSION")):
    # The unfinished target is the only version that may be asked for now.
    up_immich.update(available=fact("s_UPDATE_TARGET_VERSION"), action="immich.update" if open_ok and "immich.update" in ACTIONS else None)
if present & {*DATA, "DB_LOOKS_EMPTY"}:
    up_immich["action"] = None          # as for the issues: never start over missing data
updates = [up_immich, {"id": "ubuntu", "current": osr.get("VERSION_ID", "").strip('"'), "available": waiting if patches else None, "checked": apt,
                       "security": any("-security" in x[2] for x in patches), "action": "system.update" if patches and "system.update" in ACTIONS else None}]
for g, names_ in groups.items():
    new = next((x for x in inst if x[0] in names_), None)
    # Not installed: nothing to check, so current is null and checked is true.
    updates.append({"id": g, "current": pkv.get(g) or None, "available": new[1] if new else None, "checked": shutil.which(g) is None or (apt and bool(pkv.get(g))),
                    "security": bool(new) and "-security" in new[2], "action": "system.update" if new and "system.update" in ACTIONS else None})
tool_new, latest = newest.get("tool"), newest.get("tool_latest")
tool_up = bool(ver(tool_new)) and ver(tool_new) > ver(TOOL)
updates.append({"id": "tool", "current": TOOL, "available": tool_new if tool_up else None, "checked": cache_ok and bool(ver(latest)) and (tool_up or ver(latest) <= ver(TOOL)), "security": False,
                "action": "tool.update" if tool_up and "tool.update" in ACTIONS else None})

ip = fact("lan_ip")


def address(p, open_):
    for s in serve:
        if net == "up" and len(s) > 1 and port_of(s[1]) == p:
            return s[0]
    return f"http://{ip}:{p}" if open_ and ip else f"http://127.0.0.1:{p}"


links = []
if installed and ping == "yes" and port:
    links.append({"id": "immich", "url": address(port, lan == "yes")})
if net in ("up", "down"):
    links.append({"id": "tailscale", "url": "https://login.tailscale.com/admin/machines"})
for tool in ("beszel", "dockhand"):
    for row in lines("apps"):
        name, image, ports = (row.split("|") + ["", ""])[:3]
        m = re.search(r"(\S+):(\d+)->\d+/tcp", ports)
        if tool in (name + image).lower() and "agent" not in image and m:
            links.append({"id": tool, "url": address(int(m[2]), not re.match(r"127\.|\[::1\]", m[1]))})
            break

stage = fact("s_SETUP_STAGE")
wf = fact("s_PENDING_WORKFLOW") or ("setup" if stage else None)
out = {
    "schema": 1, "measured_at": NOW, "tool_version": TOOL, "installed": installed, "overall": overall,
    "host": {"name": socket.gethostname(), "os": re.sub(r"^(\S+ \d+\.\d+).*", r"\1", osr.get("PRETTY_NAME", "").strip('"')), "cpus": os.cpu_count(),
             "ram_gb": round(ram) if ram else None, "uptime_s": int(float(up.split()[0])) if up else None},
    "parts": {"phone": p_phone, "net": p_net, "immich": p_immich, "disk": p_disk, "backup": p_backup},
    "metrics": {"cpu_pct": cpu_pct, "ram_used_gb": round((mem["MemTotal"] - mem["MemAvailable"]) / 1048576, 1) if ram and "MemAvailable" in mem else None, "ram_total_gb": ram,
                "temp_c": round(max(temps) / 1000) if temps else None, "disk_free_gb": free, "disk_total_gb": total, "backup_free_gb": bk_free},
    "immich": {"version": version, "assets": assets, "running": (running if listed else 0 if docker == "down" and ping == "no" else None) if installed else None,
               "required": required or None, "port": port, "admin_exists": admin},
    "backup": {"enabled": bk_on, "disk_present": bk_present, "last_ok_at": last_ok, "next_at": num(fact("bk_next")) if bk_on else None, "last_verify_at": num(fact("s_BACKUP_LAST_VERIFY")), "last_restoretest_at": num(fact("s_BACKUP_LAST_RESTORETEST")),
               "disk_label": next((d["label"] for d in disks if d["uuid"] == bk_uuid), None),
               "sets": [{"id": s["id"], "at": set_time(s), "version": s.get("immich_version") if s.get("immich_version") != "unknown" else None, "assets": num(s.get("assets")),
                         "state": "ok" if s in good else "partial" if s.get("db") == "ok" else "failed"} for s in sets if not (busy and s is sets[0] and "db" not in s)]},
    "updates": updates, "issues": issues, "links": links, "disks": disks, "drives": drives, "telegram": telegram,
    "pending": {"workflow": wf, "needs_reboot": stage == "reboot" or (fact("gpu_type") == "NVIDIA" and fact("gpu_ready") != "true"),
                **{k: fact("s_" + k) or None for k in ("SETUP_DISK", "SETUP_BACKUP", "SETUP_REMOTE")}} if wf else None,
}
sys.stdout.buffer.write(json.dumps(out, ensure_ascii=False, separators=(",", ":")).encode("utf-8", "replace"))
ISS_PY_END
}
