# shellcheck shell=bash
# =============================================================================
#  ONE-CLICK FIXES — docs/CONTRACT.md, section 3
#
#  docker.start  immich.start  immich.repair  disk.clean  data.mount
#  backup.run    backup.mount  backup.timer   tailscale.up  tailscale.serve
#
#  Rules of this file:
#   - no question is ever asked; when in doubt the action refuses and says why
#   - the same precondition is checked by "plan" and again by "run", because
#     minutes can pass between the two
#   - every start of the database goes through act_pre_data first
#   - "succeeded" is sent only after the goal was measured again
# =============================================================================
api_register docker.start    low
api_register immich.start    low
api_register immich.repair   medium
api_register disk.clean      medium
api_register data.mount      medium
api_register backup.run      low
api_register backup.mount    low
api_register backup.timer    low
api_register tailscale.up    low
api_register tailscale.serve medium

ACT_BACKUP_SCRIPT="/usr/local/bin/izz-immich-backup.sh"
ACT_BACKUP_TIMER_FILE="/etc/systemd/system/izz-immich-backup.timer"
ACT_APT_CACHE="/var/cache/apt/archives"
ACT_BY_UUID="/dev/disk/by-uuid"
ACT_VOLUMES="/var/lib/docker/volumes"
ACT_PLAN_SECONDS=35            # a plan is thrown away after 55 seconds
ACT_INFO_SECONDS=20            # how long a healthy Docker may take to answer
ACT_DEADLINE=""                # set while a plan is made, see act_plan_limits
ACT_MIN_FREE_GB=20             # same limit as the DISK_LOW issue
ACT_JOURNAL_KEEP_MB=500        # same limit as the interactive cleanup
ACT_KEY_WARN_DAYS=14           # a Tailscale key this close to its end is not "fine"

# Why a precondition failed. Set by act_no, read by act_refuse and act_stop.
ACT_CODE=""; ACT_VI=""; ACT_EN=""
ACT_VER=""; ACT_UPD=false
ACT_MP=(); ACT_MU=(); ACT_SHADOW=()
ACT_ITEMS=()

# ---- Small helpers -----------------------------------------------------------
act_no() { ACT_CODE="$1"; ACT_VI="$2"; ACT_EN="$3"; log "precondition $1: $3"; return 1; }
act_refuse() { api_refuse "$ACT_CODE" "$ACT_VI" "$ACT_EN"; return 1; }

# act_fail <step> <failed|verify_failed> "title vi" "title en" "detail vi" "detail en"
act_fail() { ev_step "$1" fail; ev_result "$2" "$3" "$4" "$5" "$6"; return 1; }
# act_stop <step>: end the run with the reason left by act_no.
act_stop() { act_fail "$1" failed "Chưa làm được" "Not done" "$ACT_VI (mã $ACT_CODE)" "$ACT_EN (code $ACT_CODE)"; }

act_arr() {   # act_arr "vi" "en" ["vi" "en" ...] -> JSON array of bilingual texts
    local o=""
    while [ $# -ge 2 ]; do o="${o:+$o,}$(j_t "$1" "$2")"; shift 2; done
    printf '[%s]' "$o"
}

act_args_only() {   # refuse any argument this action does not know
    local k
    for k in "${!API_ARG[@]}"; do
        case " $* " in *" $k "*) ;; *) act_no BAD_ARGUMENT "Tham số lạ: $k" "Unknown argument: $k"; return 1 ;; esac
    done
}

# Full output of a command goes to the log file; the page gets the last lines.
act_tail_log() {   # act_tail_log <file> [lines]
    local l
    cat -- "$1" >> "$LOG_FILE"
    while IFS= read -r l; do ev_log "$l"; done < <(
        tr '\r' '\n' < "$1" | sed -E 's/\x1b\[[0-9;?]*[A-Za-z]//g' | grep -v '^[[:space:]]*$' \
            | tail -n "${2:-5}" | iconv -c -f utf-8 -t utf-8 | cut -c1-300)
}

act_gb() { awk -v m="$1" 'BEGIN { printf "%.1f", m / 1024 }'; }        # MB -> GB
act_when() { if [ "$(to_int "$1")" -gt 0 ]; then date -d "@$1" '+%F %H:%M'; else printf '?'; fi; }

# act_left <seconds>: that long, or what the plan has left, but at least 1.
act_left() {
    local n="$1"
    if [ -n "$ACT_DEADLINE" ] && [ $((ACT_DEADLINE - SECONDS)) -lt "$n" ]; then n=$((ACT_DEADLINE - SECONDS)); fi
    [ "$n" -ge 1 ] || n=1
    printf '%s' "$n"
}
# A program that hangs must not use up the time a plan has. The shared helpers
# call docker and tailscale without a limit, so for the rest of this process, a
# plan and nothing else, both names get one. Counted from the start of the tool.
act_plan_limits() {
    ACT_DEADLINE=$ACT_PLAN_SECONDS
    docker()    { timeout "$(act_left 60)" docker "$@"; }
    tailscale() { timeout "$(act_left 60)" tailscale "$@"; }
}

# ---- Shared preconditions ----------------------------------------------------
act_docker_state() {   # up | down | missing
    type -P docker >/dev/null || { printf 'missing'; return; }
    if timeout "$(act_left "$ACT_INFO_SECONDS")" docker info >/dev/null 2>&1; then printf 'up'; else printf 'down'; fi
}

act_pre_docker() {
    case "$(act_docker_state)" in
        up) return 0 ;;
        missing) act_no DOCKER_MISSING "Máy chưa cài Docker" "Docker is not installed" ;;
        *) act_no DOCKER_DOWN "Docker đang tắt. Hãy bấm Khởi động Docker trước." "Docker is stopped. Start Docker first." ;;
    esac
}

# May the EXISTING database be started now? Starting PostgreSQL on a missing
# disk or an empty folder creates a new, empty database, and Immich then looks
# as if every photo were gone. The mount is checked first: the app folder and
# its .env may live on that same disk.
act_pre_data() {
    if data_mount_missing "$APP_DIR" >>"$LOG_FILE" 2>&1; then act_no_data mount; return 1; fi
    [ -f "$APP_DIR/.env" ] && [ -f "$APP_DIR/docker-compose.yml" ] \
        || { act_no NOT_INSTALLED "Chưa thấy Immich được cài trên máy này" "Immich is not installed on this machine"; return 1; }
    # db_start_state looks at the mounts, an interrupted restore and the files of
    # the database, asks nothing and starts nothing.
    db_start_state "$APP_DIR" 2>>"$LOG_FILE" && return 0
    # Only a running Docker says where a volume lives. While it is stopped, the
    # standard place answers, provided the database really is there.
    if [ "$DB_STATE" = unknown ] && [[ "$DB_STATE_AT" == "docker volume "* ]] \
       && db_dir_has_cluster "$ACT_VOLUMES/${DB_STATE_AT#docker volume }/_data"; then return 0; fi
    log "database must not be started: $DB_STATE $DB_STATE_AT"
    act_no_data "$DB_STATE"
}
act_no_data() {   # act_no_data <DB_STATE>
    case "$1" in
        mount)   act_no DATA_MOUNT_MISSING "Ổ chứa dữ liệu chưa được gắn, nên chưa khởi động gì. Ảnh vẫn nằm trên ổ đó. Hãy gắn ổ trước." \
                                           "The data disk is not mounted, so nothing was started. Your photos are still on that disk. Mount it first." ;;
        restore) act_no RESTORE_INTERRUPTED "Lần khôi phục trước bị ngắt giữa chừng. Mở terminal, chạy: sudo izz-immich, rồi chọn Sửa lỗi. Đừng tạo tài khoản mới." \
                                            "A previous restore was interrupted. In a terminal run: sudo izz-immich, then choose Repair. Do not create a new account." ;;
        missing) act_no DB_MISSING "Chưa thấy database cũ ở đúng chỗ, nên chưa khởi động gì để tránh tạo database trống. Mở terminal, chạy: sudo izz-immich" \
                                   "The existing database is not in place, so nothing was started: that would create an empty one. In a terminal run: sudo izz-immich" ;;
        *)       act_no DB_UNKNOWN "Không xác định được database của Immich nằm ở đâu, nên chưa khởi động gì. Mở terminal, chạy: sudo izz-immich, rồi chọn Sửa lỗi." \
                                   "It is not known where the Immich database is, so nothing was started. In a terminal run: sudo izz-immich, then choose Repair." ;;
    esac
}

# The exact version to run: the same decision as the interactive Repair. A
# moving tag such as "release" is never used, it could upgrade the database.
act_version() {
    local v
    ACT_VER=""; ACT_UPD=false
    if [ "$(state_get UPDATE_IN_PROGRESS)" = "1" ]; then
        ACT_UPD=true; v=$(state_get UPDATE_TARGET_VERSION)
    else
        v=$(get_running_version "$APP_DIR" 2>/dev/null) || v=""
        is_exact_immich_version "$v" || v=$(env_get IMMICH_VERSION "$APP_DIR/.env")
    fi
    is_exact_immich_version "$v" || {
        act_no VERSION_UNKNOWN "Không biết chắc phiên bản Immich đang dùng, nên không tự làm. Mở terminal, chạy: sudo izz-immich" \
                               "The exact Immich version is not known, so nothing was done. In a terminal run: sudo izz-immich"
        return 1; }
    ACT_VER="$v"
}

# ---- Measuring Immich --------------------------------------------------------
act_services() {   # "3/4", or "?" when it cannot be measured
    immich_service_state "$APP_DIR" >/dev/null 2>&1
    if [ "$SVC_REQUIRED" -gt 0 ]; then printf '%s/%s' "$SVC_RUNNING" "$SVC_REQUIRED"; else printf '?'; fi
}

act_restarts() {   # total automatic restarts of our containers; empty = not measurable
    local ids n
    ids=$(cd "$APP_DIR" 2>/dev/null && docker compose ps -aq 2>/dev/null) || return 0
    [ -n "$ids" ] || return 0
    # shellcheck disable=SC2086  # one argument per container id
    n=$(docker inspect --format '{{.RestartCount}}' $ids 2>/dev/null) || return 0
    awk '/^[0-9]+$/ { s += $1; k++ } END { if (k) print s }' <<< "$n"
}

act_immich_up() { immich_service_state "$APP_DIR" && immich_http_ok "http://127.0.0.1:$1" 5; }

# act_wait_immich <port> <tries of 5 s>. A container that keeps restarting will
# not get better by waiting longer.
act_wait_immich() {
    local port="$1" tries="$2" i base now
    base=$(act_restarts)
    for ((i = 1; i <= tries; i++)); do
        act_immich_up "$port" && return 0
        if [ $((i % 6)) -eq 0 ]; then
            now=$(act_restarts)
            ev_log "$(t 'Đang chờ' 'Waiting') ($((i * 5))s): ${SVC_MISSING:-ping} ${SVC_UNHEALTHY}"
            [ -n "$base" ] && [ -n "$now" ] && [ $((now - base)) -ge 5 ] && return 1
        fi
        sleep 5
    done
    return 1
}

# One good answer can come from a server that dies a moment later.
act_settle() {
    local port="$1" a b
    a=$(act_restarts); sleep 30
    act_immich_up "$port" || return 1
    b=$(act_restarts)
    if [ -z "$a" ] || [ -z "$b" ]; then log "restart counters not measurable"; return 0; fi
    [ "$b" -le "$a" ]
}

# Immich answers but offers to create the first administrator although this
# machine already holds photos: it is running on an empty database.
act_looks_empty() {
    local up
    [ "$(act_has_admin "$1")" = no ] || return 1
    up=$(data_paths | head -1); [ -n "$up" ] || return 1
    [ -n "$(find "$up/upload" "$up/library" -type f ! -name .immich -print -quit 2>/dev/null)" ]
}

# yes | no | "" (not measurable): does Immich have its administrator account?
act_has_admin() {
    local body
    body=$(curl -s --max-time 5 "http://127.0.0.1:$1/api/server/config" 2>/dev/null) || return 0
    [[ "$body" =~ \"isInitialized\"[[:space:]]*:[[:space:]]*(true|false) ]] || return 0
    if [ "${BASH_REMATCH[1]}" = true ]; then printf 'yes'; else printf 'no'; fi
}

# What is measurably wrong, for the message of a failed check.
act_why() {
    ACT_VI=""; ACT_EN=""
    [ -n "$SVC_MISSING" ]   && { ACT_VI+="Chưa chạy: $SVC_MISSING. ";  ACT_EN+="Not running: $SVC_MISSING. "; }
    [ -n "$SVC_UNHEALTHY" ] && { ACT_VI+="Có lỗi: $SVC_UNHEALTHY. "; ACT_EN+="Unhealthy: $SVC_UNHEALTHY. "; }
    [ -z "$ACT_VI" ] && { ACT_VI="Immich chưa trả lời ổn định. "; ACT_EN="Immich does not answer reliably. "; }
    act_free_min
    if [ "$ACT_FREE_MB" -ge 0 ] && [ "$ACT_FREE_MB" -lt 5120 ]; then
        ACT_VI+="Ổ $ACT_FREE_AT chỉ còn $(act_gb "$ACT_FREE_MB") GB: hãy dọn ổ trước. "
        ACT_EN+="Only $(act_gb "$ACT_FREE_MB") GB is free on $ACT_FREE_AT: free some space first. "
    fi
    ACT_VI+="Ảnh không bị đụng tới."; ACT_EN+="Your photos were not touched."
    (cd "$APP_DIR" && timeout 30 docker compose logs --tail 30) >>"$LOG_FILE" 2>&1
}

# act_bring_up <start|recreate> <tries>: steps "start" and "verify" of three
# actions. Images are never downloaded here, so the version cannot change.
act_bring_up() {
    local how="$1" tries="$2" port before out="$WORK_DIR/up.log" opt=--no-recreate
    [ "$how" = recreate ] && opt=--force-recreate
    ev_step start run
    port=$(get_current_port "$APP_DIR"); before=$(act_services)
    if ! (cd "$APP_DIR" && IMMICH_VERSION="$ACT_VER" timeout 900 docker compose up -d "$opt" --pull never) > "$out" 2>&1 7>&- 9>&-; then
        act_tail_log "$out"
        act_fail start failed "Không khởi động được Immich" "Immich could not be started" \
            "Docker báo lỗi, xem các dòng cuối. Ảnh không bị đụng tới. Nếu vừa bấm Khởi động, hãy thử Sửa Immich." \
            "Docker reported an error, see the last lines. Your photos were not touched. If you just pressed Start, try Repair."
        return 1
    fi
    act_tail_log "$out" 3
    firewall_sync_after_compose >>"$LOG_FILE" 2>&1 || ev_log "$(t 'Chưa đồng bộ được tường lửa, sẽ tự thử lại' 'Firewall not synchronised yet, it will be retried')"
    ev_step start ok
    ev_step verify run
    if ! act_wait_immich "$port" "$tries" || ! act_settle "$port"; then
        act_why
        act_fail verify verify_failed "Đã khởi động nhưng Immich chưa chạy ổn" "Started, but Immich is not working yet" "$ACT_VI" "$ACT_EN"
        return 1
    fi
    ev_measure "Dịch vụ đang chạy" "Services running" "$before" "$(act_services)"
    if act_looks_empty "$port"; then
        act_fail verify verify_failed "Immich đang chạy với database trống" "Immich is running on an empty database" \
            "Máy có ảnh nhưng Immich lại hiện trang tạo quản trị viên. ĐỪNG tạo tài khoản mới. Mở terminal, chạy: sudo izz-immich" \
            "This machine holds photos, yet Immich shows the create-admin page. Do NOT create an account. In a terminal run: sudo izz-immich"
        return 1
    fi
}

ACT_STEP_CHECK=(check "Kiểm tra trước khi làm" "Check before starting" "Đủ điều kiện để làm an toàn" "It is safe to go ahead")
ACT_STEP_START=(start "Khởi động Immich" "Start Immich" "Docker nhận lệnh, không đổi phiên bản" "Docker accepts it, same version")
ACT_STEP_VERIFY=(verify "Đo lại" "Measure again" "Đủ dịch vụ, Immich trả lời hai lần cách nhau 30 giây" "All services run, Immich answers twice, 30 seconds apart")

# =============================================================================
#  docker.start
# =============================================================================
# Containers restart together with the daemon, and that starts the database.
act_docker_start_pre() {
    act_args_only || return 1
    [ "$(act_docker_state)" != missing ] || { act_no DOCKER_MISSING "Máy chưa cài Docker" "Docker is not installed"; return 1; }
    # A machine without Immich may start Docker freely, but only once it is
    # certain that the app folder is not on a disk that is missing right now.
    if [ ! -f "$APP_DIR/.env" ] && [ -z "$(state_get APP_DIR)" ] && restore_expected_mount_ok "$APP_DIR" >>"$LOG_FILE" 2>&1; then return 0; fi
    act_pre_data
}
api_plan_docker_start() {
    act_plan_limits
    act_docker_start_pre || { act_refuse; return 1; }
    api_plan_json docker.start "Khởi động Docker" "Start Docker" \
        "$(act_arr "Bật dịch vụ Docker" "Start the Docker service" \
                   "Các container đang đặt tự chạy sẽ chạy lại, gồm cả Immich" "Containers set to restart will run again, Immich included")" "[]" 2
}
api_run_docker_start() {
    ev_steps "${ACT_STEP_CHECK[@]}" \
        start "Bật Docker" "Start Docker" "Docker trả lời" "Docker answers" \
        verify "Đo lại" "Measure again" "Docker vẫn trả lời sau 10 giây" "Docker still answers after 10 seconds"
    api_locked act_docker_start
}
act_docker_start() {
    local before svc
    ev_step check run
    act_docker_start_pre || { act_stop check; return 1; }
    before=$(act_docker_state)
    ev_step check ok; ev_step start run
    if ! ensure_docker_running >>"$LOG_FILE" 2>&1; then
        timeout 10 journalctl -u docker -n 15 --no-pager -o cat > "$WORK_DIR/docker.log" 2>&1; act_tail_log "$WORK_DIR/docker.log" 6
        act_fail start failed "Docker không khởi động được" "Docker did not start" \
            "Xem các dòng cuối. Thường do ổ đầy hoặc cấu hình Docker sai." "See the last lines. A full disk or a wrong Docker setting are the usual causes."
        return 1
    fi
    ev_step start ok; ev_step verify run; sleep 10
    if [ "$(act_docker_state)" != up ]; then
        act_fail verify verify_failed "Docker chạy rồi lại tắt" "Docker started, then stopped again" "Xem nhật ký: sudo journalctl -u docker -n 50" "See the log: sudo journalctl -u docker -n 50"
        return 1
    fi
    ev_measure "Docker" "Docker" "$before" up; ev_step verify ok
    svc="?"; [ -f "$APP_DIR/docker-compose.yml" ] && svc=$(act_services)
    ev_result succeeded "Docker đã chạy" "Docker is running" \
        "Dịch vụ Immich đang chạy: $svc. Nếu chưa đủ, hãy bấm Khởi động Immich." "Immich services running: $svc. If some are missing, press Start Immich."
}

# =============================================================================
#  immich.start
# =============================================================================
act_immich_start_pre() {
    act_args_only && act_pre_data && act_pre_docker && act_version || return 1
    [ "$ACT_UPD" = false ] || { act_no UPDATE_UNVERIFIED "Lần cập nhật trước chưa được xác minh. Hãy dùng Sửa Immich." "The last update is not verified. Use Repair Immich."; return 1; }
}
api_plan_immich_start() {
    act_plan_limits
    act_immich_start_pre || { act_refuse; return 1; }
    immich_service_state "$APP_DIR"
    local vi="Mọi dịch vụ đang chạy: chỉ kiểm tra lại" en="All services are running: only check again"
    [ "$SVC_REQUIRED" -gt 0 ] || { vi="Khởi động các dịch vụ còn thiếu. Hiện chưa đo được thiếu dịch vụ nào."; en="Start the services that are missing. Which ones could not be measured."; }
    [ -n "$SVC_MISSING" ] && { vi="Khởi động: $SVC_MISSING"; en="Start: $SVC_MISSING"; }
    api_plan_json immich.start "Khởi động Immich" "Start Immich" \
        "$(act_arr "$vi" "$en" "Giữ nguyên phiên bản $ACT_VER, không tải gì về" "Keep version $ACT_VER, download nothing" \
                   "Không đụng tới ảnh và database" "Photos and database are not touched")" "[]" 3
}
api_run_immich_start() {
    ev_steps "${ACT_STEP_CHECK[@]}" "${ACT_STEP_START[@]}" "${ACT_STEP_VERIFY[@]}"
    api_locked act_immich_start
}
act_immich_start() {
    ev_step check run
    act_immich_start_pre || { act_stop check; return 1; }
    ev_step check ok
    act_bring_up start 60 || return 1
    ev_step verify ok
    ev_result succeeded "Immich đang chạy" "Immich is running" "Phiên bản $ACT_VER, đủ $(act_services) dịch vụ." "Version $ACT_VER, $(act_services) services."
}

# =============================================================================
#  immich.repair
# =============================================================================
act_immich_repair_pre() { act_args_only && act_pre_data && act_pre_docker && act_version && act_no_migration; }
# Recreating the containers in the middle of a database migration cuts it off.
# After an unverified update the database must therefore be stopped, or provably
# quiet. "idle in transaction" and lock waits count as work: a migration spends
# time in both. Three looks, because it is idle for moments between statements.
act_no_migration() {
    local cid u d n i cur
    [ "$ACT_UPD" = true ] || return 0
    cur=$(get_running_version "$APP_DIR" 2>/dev/null) || cur=""
    if is_exact_immich_version "$cur" && [ "$cur" != "$ACT_VER" ]; then
        # The old version is still in place. Before the start of the new one,
        # "repair" would be the update itself, without its fresh backup.
        if [ "$(state_get UPDATE_STAGE)" = prepared ]; then
            act_no UPDATE_NOT_STARTED "Lần cập nhật lên $ACT_VER mới chuẩn bị, chưa bắt đầu. Hãy dùng Cập nhật Immich, đúng phiên bản $ACT_VER." \
                                      "The update to $ACT_VER was prepared but not started. Use Update Immich with the same version $ACT_VER."
            return 1
        fi
        # No migration of the new version can run without its container. Update
        # refuses this state and sends people here, so it must not go back.
        return 0
    fi
    cid=$(svc_cid database immich_postgres); [ -n "$cid" ] || return 0
    u=$(env_get DB_USERNAME "$APP_DIR/.env"); d=$(env_get DB_DATABASE_NAME "$APP_DIR/.env")
    for i in 1 2 3; do
        n=$(timeout "$(act_left 20)" docker exec "$cid" psql -X -U "${u:-postgres}" -d "${d:-immich}" -tAc \
            "SELECT count(*) FROM pg_stat_activity WHERE datname = current_database() AND pid <> pg_backend_pid() AND backend_type = 'client backend' AND state <> 'idle'" 2>>"$LOG_FILE") || n=""
        if [ "$n" != 0 ]; then
            act_no MIGRATION_RUNNING "Lần cập nhật lên $ACT_VER chưa xong, database có thể còn đang chuyển đổi. Đừng tắt máy. Hãy dùng Cập nhật Immich, đúng phiên bản $ACT_VER, để theo dõi tới khi xong." \
                                     "The update to $ACT_VER is not finished and the database may still be converting. Do not turn the machine off. Use Update Immich with the same version $ACT_VER, which follows it to the end."
            return 1
        fi
        [ "$i" -eq 3 ] || sleep 2
    done
}
act_images_local() {   # every image of version ACT_VER is on this machine
    local refs r
    refs=$(cd "$APP_DIR" && IMMICH_VERSION="$ACT_VER" docker compose config --images 2>/dev/null) || return 1
    [ -n "$refs" ] || return 1
    while IFS= read -r r; do docker image inspect "$r" >/dev/null 2>&1 || return 1; done <<< "$refs"
}
api_plan_immich_repair() {
    act_plan_limits
    act_immich_repair_pre || { act_refuse; return 1; }
    local -a c=("Tạo lại các container của Immich, đúng phiên bản $ACT_VER" "Recreate the Immich containers, exactly version $ACT_VER")
    local w="[]"
    [ "$(env_get IMMICH_VERSION "$APP_DIR/.env")" = "$ACT_VER" ] || c+=("Ghi phiên bản $ACT_VER vào tệp .env" "Write version $ACT_VER into the .env file")
    act_images_local || c+=("Tải các image còn thiếu của $ACT_VER" "Download the missing images of $ACT_VER")
    c+=("Không đụng tới ảnh và database" "Photos and database are not touched")
    [ "$ACT_UPD" = true ] && w=$(act_arr "Lần cập nhật lên $ACT_VER chưa xong: database có thể được chuyển đổi tiếp và không quay lại được. Bản sao lưu trước cập nhật vẫn còn." \
                                         "The update to $ACT_VER is unfinished: the database may be converted further, which cannot be undone. The backup from before the update is kept.")
    api_plan_json immich.repair "Sửa Immich" "Repair Immich" "$(act_arr "${c[@]}")" "$w" 10
}
api_run_immich_repair() {
    ev_steps "${ACT_STEP_CHECK[@]}" \
        image "Chuẩn bị đúng phiên bản" "Prepare the same version" "Đủ image của phiên bản này trên máy" "All images of this version are on the machine" \
        start "Tạo lại container" "Recreate the containers" "Docker nhận lệnh, không đổi phiên bản" "Docker accepts it, same version" \
        "${ACT_STEP_VERIFY[@]}"
    api_locked act_immich_repair
}
act_immich_repair() {
    local actual tries=60
    ev_step check run
    act_immich_repair_pre || { act_stop check; return 1; }
    ev_step check ok; ev_step image run
    if ! act_images_local; then
        ev_log "$(t 'Đang tải image' 'Downloading images'): $ACT_VER"
        IMMICH_VERSION="$ACT_VER" pull_guarded "$APP_DIR" >>"$LOG_FILE" 2>&1
        if ! act_images_local; then
            [ -f "$WORK_DIR/pull.log" ] && act_tail_log "$WORK_DIR/pull.log"
            act_fail image failed "Chưa tải đủ image" "The images could not be downloaded" \
                "Container giữ nguyên như cũ. Kiểm tra mạng và dung lượng ổ rồi thử lại." "The containers were left as they were. Check the network and the free space, then try again."
            return 1
        fi
    fi
    if [ "$(env_get IMMICH_VERSION "$APP_DIR/.env")" != "$ACT_VER" ] && ! env_set IMMICH_VERSION "$ACT_VER" "$APP_DIR/.env" >>"$LOG_FILE" 2>&1; then
        act_fail image failed "Không ghi được phiên bản vào .env" "Could not write the version into .env" "Container giữ nguyên như cũ." "The containers were left as they were."
        return 1
    fi
    # The download may have taken a while: look once more, right before it counts.
    act_no_migration || { act_stop image; return 1; }
    ev_step image ok
    # An unfinished update may still have database migrations to run, and those
    # take as long as they take.
    [ "$ACT_UPD" = true ] && { ev_no_return start; tries=360; }
    act_bring_up recreate "$tries" || return 1
    actual=$(get_running_version "$APP_DIR" 2>/dev/null) || actual=""
    if [ "$actual" != "$ACT_VER" ]; then
        act_fail verify verify_failed "Immich trả lời nhưng sai phiên bản" "Immich answers, but the version is wrong" "Cần $ACT_VER, đang chạy ${actual:-không rõ}." "Expected $ACT_VER, running ${actual:-unknown}."
        return 1
    fi
    if [ "$ACT_UPD" = true ] && ! update_finish_state "$(state_get UPDATE_FROM_VERSION)" "$ACT_VER" "$(state_get UPDATE_BACKUP_SET)"; then
        act_fail verify verify_failed "Immich đã chạy nhưng chưa ghi được trạng thái" "Immich runs, but its state could not be saved" "Có thể ổ hệ thống đã đầy. Hãy dọn ổ rồi bấm lại." "The system disk may be full. Free some space, then try again."
        return 1
    fi
    if [ "$(state_get PENDING_WORKFLOW)" = repair ] && ! clear_pending; then log "pending marker not cleared"; fi
    ev_step verify ok
    ev_result succeeded "Đã sửa xong, Immich đang chạy" "Repaired, Immich is running" "Phiên bản $ACT_VER, đủ $(act_services) dịch vụ." "Version $ACT_VER, $(act_services) services."
}

# =============================================================================
#  disk.clean
# =============================================================================
# Filesystems that matter for Immich, one line each: "<free MB> <mount point>".
act_free_table() {
    local p line a
    { printf '/\n%s\n' "$APP_DIR"; data_paths; timeout 20 docker info --format '{{.DockerRootDir}}' 2>/dev/null; } | while IFS= read -r p; do
        [[ "$p" == /* ]] && [ -e "$p" ] || continue
        line=$(df -BM --output=avail,target "$p" 2>/dev/null | tail -1) || continue
        [[ "$line" =~ ^[[:space:]]*([0-9]+)([MG])[[:space:]]+(/.*)$ ]] || continue
        a="${BASH_REMATCH[1]}"; [ "${BASH_REMATCH[2]}" = G ] && a=$((a * 1024))
        printf '%s %s\n' "$a" "${BASH_REMATCH[3]}"
    done | sort -k2 -u
}
act_free_min() {   # sets ACT_FREE_MB (-1 = not measurable) and ACT_FREE_AT
    local l; l=$(act_free_table | sort -n | head -1)
    ACT_FREE_MB="${l%% *}"; ACT_FREE_AT="${l#* }"
    [ -n "$l" ] || { ACT_FREE_MB=-1; ACT_FREE_AT="?"; }
}

act_journal_mb() {   # size of the system journal in MB; empty = not measurable
    local s
    s=$(LC_ALL=C timeout "$(act_left 10)" journalctl --disk-usage 2>/dev/null) || return 0
    [[ "$s" =~ ([0-9]+(\.[0-9]+)?)([BKMGT])[[:space:]] ]] || return 0
    awk -v n="${BASH_REMATCH[1]}" -v u="${BASH_REMATCH[3]}" 'BEGIN { f["B"]=1/1048576; f["K"]=1/1024; f["M"]=1; f["G"]=1024; f["T"]=1048576; printf "%d", n * f[u] }'
}
act_apt_mb() { local s; s=$(timeout "$(act_left 10)" du -sm "$ACT_APT_CACHE" 2>/dev/null) || true; to_int "${s%%[!0-9]*}"; }

# Images that may go: "<id>|<bytes>|<tags>". Kept: used by any container (also
# stopped ones), named by the current Compose files, the pinned Immich version,
# the version on either side of an unfinished update, the pinned immich-cli, and
# named images without a registry digest, which could not be downloaded again.
# Returns 1 when the list of images to keep cannot be determined.
act_unused_images() {
    local ids used="" keep="" refs="" cids v r tag info id size digests tags drop
    local -a vers=()
    ids=$(docker image ls -q --no-trunc 2>/dev/null) || return 1
    ids=$(sort -u <<< "$ids"); [ -n "$ids" ] || return 0
    cids=$(docker ps -aq --no-trunc 2>/dev/null) || return 1
    if [ -n "$cids" ]; then
        # shellcheck disable=SC2086
        used=$(docker inspect --format '{{.Image}} {{.Config.Image}}' $cids 2>/dev/null) || return 1
    fi
    if [ -f "$APP_DIR/.env" ]; then
        act_version || return 1
        vers=("$ACT_VER")
        [ "$ACT_UPD" = true ] && vers+=("$(state_get UPDATE_FROM_VERSION)")
        for v in "" "${vers[@]}"; do
            if [ -n "$v" ]; then r=$(cd "$APP_DIR" && IMMICH_VERSION="$v" docker compose config --images 2>/dev/null) || return 1
            else r=$(cd "$APP_DIR" && docker compose config --images 2>/dev/null) || return 1; fi
            [ -n "$r" ] || return 1
            refs+="$r"$'\n'
        done
    fi
    refs+="$IMMICH_CLI_IMAGE"
    while IFS= read -r r; do
        [ -n "$r" ] || continue
        keep+=" $(docker image inspect --format '{{.Id}}' "$r" 2>/dev/null)"
    done <<< "$refs"
    used=" $(tr '\n' ' ' <<< "$used")"
    # shellcheck disable=SC2086
    info=$(docker image inspect --format '{{.Id}}|{{.Size}}|{{len .RepoDigests}}|{{range .RepoTags}}{{.}} {{end}}' $ids 2>/dev/null) || return 1
    while IFS='|' read -r id size digests tags; do
        [ -n "$id" ] || continue
        [[ "$used " == *" $id "* || "$keep " == *" $id "* ]] && continue
        [ -n "$tags" ] && [ "$(to_int "$digests")" -eq 0 ] && continue
        drop=true
        for r in $tags; do
            [[ "$used " == *" $r "* ]] && drop=false
            tag="${r##*:}"
            for v in ${vers[@]+"${vers[@]}"}; do
                [[ "$r" == */immich-app/* ]] && { [ "$tag" = "$v" ] || [[ "$tag" == "$v"-* ]]; } && drop=false
            done
        done
        [ "$drop" = true ] && printf '%s|%s|%s\n' "$id" "$(to_int "$size")" "${tags% }"
    done <<< "$info"
    return 0
}

act_disk_clean_pre() {
    local i raw
    act_args_only items || return 1
    raw="${API_ARG[items]:-images,journal,apt}"; ACT_ITEMS=()
    for i in ${raw//,/ }; do
        case "$i" in
            images|journal) ;;
            apt) # Without the right to change packages the cache is left alone.
                 if [ "$PLATFORM_CAN_MUTATE" != true ]; then
                     [ "$raw" = apt ] && { act_no NOT_SUPPORTED "Chỉ dọn bộ đệm gói trên Ubuntu 24.04" "The package cache is cleaned on Ubuntu 24.04 only"; return 1; }
                     continue
                 fi ;;
            *) act_no BAD_ARGUMENT "Mục dọn không hợp lệ: $i" "Unknown item: $i"; return 1 ;;
        esac
        [[ " ${ACT_ITEMS[*]-} " == *" $i "* ]] || ACT_ITEMS+=("$i")
    done
    [ ${#ACT_ITEMS[@]} -gt 0 ] || { act_no BAD_ARGUMENT "Chưa chọn mục cần dọn" "Nothing selected to clean"; return 1; }
    if [ "${ACT_ITEMS[*]}" = images ]; then act_pre_docker || return 1; fi
}
api_plan_disk_clean() {
    act_plan_limits
    act_disk_clean_pre || { act_refuse; return 1; }
    local i list n mb names; local -a c=() w=()
    for i in "${ACT_ITEMS[@]}"; do
        case "$i" in
            images)
                if [ "$(act_docker_state)" != up ]; then w+=("Docker đang tắt nên chưa dọn được image" "Docker is stopped, so images cannot be cleaned"); continue; fi
                if ! list=$(act_unused_images); then w+=("Không xác định được image nào cần giữ, nên sẽ không xoá image nào" "It is not known which images to keep, so none will be deleted"); continue; fi
                n=$(count_matches . <<< "$list")
                [ "$n" -gt 0 ] || { c+=("Image Docker: không có gì để xoá" "Docker images: nothing to delete"); continue; }
                mb=$(awk -F'|' '{ s += $2 } END { printf "%d", s / 1048576 }' <<< "$list")
                names=$(awk -F'|' '{ split($3, a, " "); print (a[1] == "" ? substr($1, 8, 12) : a[1]) }' <<< "$list" | head -8 | paste -sd' ')
                [ "$n" -gt 8 ] && names+=" ..."
                c+=("Xoá $n image Docker không container nào dùng, tối đa $(act_gb "$mb") GB: $names" "Delete $n Docker images no container uses, up to $(act_gb "$mb") GB: $names") ;;
            journal)
                mb=$(act_journal_mb)
                c+=("Rút nhật ký hệ thống còn $ACT_JOURNAL_KEEP_MB MB, đang là ${mb:-?} MB" "Trim the system log to $ACT_JOURNAL_KEEP_MB MB, now ${mb:-?} MB")
                w+=("Nhật ký cũ sẽ mất. Nếu bạn đang nghi máy bị xâm nhập, hãy giữ lại nhật ký." "Old log entries will be gone. Keep them if you suspect a break-in.") ;;
            apt) c+=("Xoá bộ đệm cài đặt gói, $(act_apt_mb) MB" "Delete the package cache, $(act_apt_mb) MB") ;;
        esac
    done
    c+=("Không đụng tới ảnh, database và bản sao lưu" "Photos, database and backups are not touched")
    api_plan_json disk.clean "Dọn ổ đĩa" "Free disk space" "$(act_arr "${c[@]}")" "$(act_arr ${w[@]+"${w[@]}"})" 5
}
api_run_disk_clean() {
    local i; local -a s=()
    # An invalid request still gets its "steps" event first, then the reason.
    if act_disk_clean_pre; then
        for i in "${ACT_ITEMS[@]}"; do
            case "$i" in
                images)  s+=(images "Xoá image Docker không dùng" "Delete unused Docker images" "Không còn image thừa, image của Immich còn đủ" "No unused images are left, and the Immich images are still there") ;;
                journal) s+=(journal "Rút gọn nhật ký hệ thống" "Trim the system log" "Nhật ký còn khoảng $ACT_JOURNAL_KEEP_MB MB" "The log is trimmed to about $ACT_JOURNAL_KEEP_MB MB") ;;
                apt)     s+=(apt "Xoá bộ đệm gói" "Delete the package cache" "Không còn tệp .deb trong bộ đệm" "No .deb file left in the cache") ;;
            esac
        done
    fi
    ev_steps "${ACT_STEP_CHECK[@]}" ${s[@]+"${s[@]}"} verify "Đo lại dung lượng" "Measure the free space" "Còn trống từ $ACT_MIN_FREE_GB GB" "At least $ACT_MIN_FREE_GB GB free"
    api_locked act_disk_clean
}
act_clean_images() {
    local list id refs r out="$WORK_DIR/rmi.log" left
    [ "$(act_docker_state)" = up ] || { ev_log "$(t 'Docker đang tắt: chưa dọn image' 'Docker is stopped: images not cleaned')"; return 1; }
    list=$(act_unused_images) || { ev_log "$(t 'Không rõ image nào cần giữ: không xoá gì' 'It is not known which images to keep: nothing was deleted')"; return 1; }
    [ -n "$list" ] || return 0
    : > "$out"
    # Never with -f: Docker then refuses by itself when a container needs one.
    while IFS='|' read -r id _ refs; do
        if [ -z "$refs" ]; then docker image rm "$id" >> "$out" 2>&1 </dev/null
        else for r in $refs; do docker image rm "$r" >> "$out" 2>&1 </dev/null; done; fi
    done <<< "$list"
    cat "$out" >> "$LOG_FILE"
    left=$(act_unused_images) || return 1
    [ -z "$left" ] || { ev_log "$(t 'Chưa xoá được' 'Not deleted'): $(cut -d'|' -f1,3 <<< "$left" | tr '\n' ' ')"; return 1; }
    [ ! -f "$APP_DIR/.env" ] || [ "$1" != yes ] || act_images_local
}
act_clean_journal() {
    local a
    LC_ALL=C journalctl --rotate --vacuum-size="${ACT_JOURNAL_KEEP_MB}M" >>"$LOG_FILE" 2>&1
    a=$(act_journal_mb)
    # Active files are never removed, so allow a little more than the limit.
    [ -n "$a" ] && [ "$a" -le $((ACT_JOURNAL_KEEP_MB + 200)) ]
}
act_clean_apt() {
    apt_get clean >>"$LOG_FILE" 2>&1 || return 1
    [ -z "$(find "$ACT_APT_CACHE" -maxdepth 2 -name '*.deb' -print -quit 2>/dev/null)" ]
}
act_disk_clean() {
    local i before after fmb at b bad="" had=no
    ev_step check run
    act_disk_clean_pre || { act_stop check; return 1; }
    before=$(act_free_table)
    [ -n "$before" ] || { act_no DISK_UNKNOWN "Không đo được dung lượng trống, nên không dọn" "The free space cannot be measured, so nothing was cleaned"; act_stop check; return 1; }
    ev_step check ok
    # Remember whether Immich's images were complete, to prove they still are.
    [ -f "$APP_DIR/.env" ] && act_version && act_images_local && had=yes
    for i in "${ACT_ITEMS[@]}"; do
        ev_step "$i" run
        if "act_clean_$i" "$had"; then ev_step "$i" ok; else ev_step "$i" fail; bad="$bad $i"; fi
    done
    ev_step verify run
    after=$(act_free_table)
    while read -r fmb at; do
        [ -n "$at" ] || continue
        b=$(awk -v m="$at" '{ a = $1; sub(/^[0-9]+ /, ""); if ($0 == m) print a }' <<< "$before")
        ev_measure "Còn trống tại $at" "Free on $at" "$(act_gb "$(to_int "$b")") GB" "$(act_gb "$fmb") GB"
    done <<< "$after"
    act_free_min
    if [ "$ACT_FREE_MB" -lt 0 ]; then
        act_fail verify verify_failed "Không đo lại được dung lượng" "The free space could not be measured again" "Tình trạng ổ hiện không rõ." "The state of the disk is not known."; return 1
    fi
    if [ "$ACT_FREE_MB" -lt $((ACT_MIN_FREE_GB * 1024)) ]; then
        act_fail verify verify_failed "Đã dọn nhưng ổ vẫn gần đầy" "Cleaned, but the disk is still nearly full" \
            "$ACT_FREE_AT còn $(act_gb "$ACT_FREE_MB") GB, cần từ $ACT_MIN_FREE_GB GB. Cần thêm ổ hoặc chuyển bớt dữ liệu khác. Đừng xoá thư mục của Immich bằng tay." \
            "$ACT_FREE_AT has $(act_gb "$ACT_FREE_MB") GB free, $ACT_MIN_FREE_GB GB is needed. Add a disk or move other data away. Do not delete Immich folders by hand."
        return 1
    fi
    if [ -n "$bad" ]; then
        act_fail verify verify_failed "Đủ dung lượng, nhưng có mục chưa dọn được" "Enough free space, but not everything was cleaned" "Chưa dọn được:$bad. Còn trống $(act_gb "$ACT_FREE_MB") GB." "Not cleaned:$bad. $(act_gb "$ACT_FREE_MB") GB free."
        return 1
    fi
    ev_step verify ok
    ev_result succeeded "Đã dọn xong" "Disk space freed" "$ACT_FREE_AT còn trống $(act_gb "$ACT_FREE_MB") GB." "$ACT_FREE_AT has $(act_gb "$ACT_FREE_MB") GB free."
}

# =============================================================================
#  data.mount
# =============================================================================
# UUID that /etc/fstab names for a mount point. Names such as /dev/sdb1 change
# when a disk is added, so they are not accepted as an identity.
act_fstab_uuid() {
    local s u=""
    s=$(findmnt --fstab -rn -M "$1" -o SOURCE 2>/dev/null | head -1)
    case "$s" in
        UUID=*) u="${s#UUID=}"; u="${u//\"/}" ;;
        /dev/disk/by-uuid/*) u="${s##*/}" ;;
        /dev/mapper/*|/dev/disk/by-id/*) u=$(lsblk -dno UUID "$s" 2>/dev/null) ;;
    esac
    [[ "$u" =~ ^[A-Za-z0-9-]+$ ]] && printf '%s' "$u"
}
act_is_mounted()   { findmnt -rn -M "$1" >/dev/null 2>&1; }
act_mounted_uuid() { findmnt -rn -M "$1" -o UUID 2>/dev/null | head -1; }

# Fills ACT_MP/ACT_MU with the configured data mounts that are missing now, and
# ACT_SHADOW with those whose empty-looking folder has been written to meanwhile.
act_data_mount_pre() {
    local p mp u seen=" "
    ACT_MP=(); ACT_MU=(); ACT_SHADOW=()
    act_args_only || return 1
    while IFS= read -r p; do
        mp=$(fstab_mount_ancestor "$p")
        [ -n "$mp" ] && [ "$mp" != / ] && [[ "$seen" != *" $mp "* ]] || continue
        seen+="$mp "
        u=$(act_fstab_uuid "$mp") || {
            act_no DATA_NOT_BY_UUID "Dòng gắn $mp trong /etc/fstab không dùng UUID, nên không tự gắn để tránh nhầm ổ" "The /etc/fstab line for $mp does not use a UUID, so it is not mounted automatically: it could be the wrong disk"; return 1; }
        if act_is_mounted "$mp"; then
            [ "$(act_mounted_uuid "$mp")" = "$u" ] && continue
            act_no WRONG_DISK "Một ổ khác đang gắn ở $mp. Hãy tháo ổ đó trong terminal." "Another disk is mounted on $mp. Unmount it in a terminal."; return 1
        fi
        [ -e "$ACT_BY_UUID/$u" ] || {
            act_no DATA_DISK_ABSENT "Máy không thấy ổ dữ liệu (UUID $u). Kiểm tra dây cắm và nguồn của ổ." "The data disk (UUID $u) is not detected. Check its cable and power."; return 1; }
        ACT_MP+=("$mp"); ACT_MU+=("$u")
        [ -n "$(ls -A "$mp" 2>/dev/null)" ] && ACT_SHADOW+=("$mp")
    done < <({ printf '%s\n' "$APP_DIR"; data_paths; } | awk '{ print length($0) " " $0 }' | sort -n | cut -d' ' -f2-)
    [ "$seen" != " " ] || { act_no NO_DATA_MOUNT "/etc/fstab không có ổ riêng cho dữ liệu Immich" "/etc/fstab has no separate disk for the Immich data"; return 1; }
    return 0
}
api_plan_data_mount() {
    act_plan_limits
    act_data_mount_pre || { act_refuse; return 1; }
    [ ${#ACT_MP[@]} -gt 0 ] || { api_refuse NOT_NEEDED "Ổ dữ liệu đã được gắn đúng" "The data disk is already mounted correctly"; return 1; }
    local i w="[]"; local -a c=("Dừng Immich trong vài phút" "Stop Immich for a few minutes")
    for i in "${!ACT_MP[@]}"; do c+=("Gắn ổ có UUID ${ACT_MU[i]} vào ${ACT_MP[i]}" "Mount the disk with UUID ${ACT_MU[i]} on ${ACT_MP[i]}"); done
    c+=("Khởi động lại Immich, giữ nguyên phiên bản" "Start Immich again, same version" "Không định dạng, không xoá gì" "Nothing is formatted or deleted")
    [ ${#ACT_SHADOW[@]} -gt 0 ] && w=$(act_arr "Khi ổ chưa gắn đã có tệp ghi nhầm vào ${ACT_SHADOW[*]}. Các tệp đó được giữ nguyên nhưng sẽ bị che sau khi gắn ổ." \
                                              "While the disk was missing, files were written into ${ACT_SHADOW[*]}. They are kept, but hidden once the disk is mounted.")
    api_plan_json data.mount "Gắn lại ổ dữ liệu" "Mount the data disk" "$(act_arr "${c[@]}")" "$w" 5
}
api_run_data_mount() {
    ev_steps "${ACT_STEP_CHECK[@]}" \
        stop "Dừng Immich" "Stop Immich" "Không còn container nào của Immich chạy" "No Immich container is running" \
        mount "Gắn ổ theo UUID" "Mount the disk by UUID" "Đúng UUID và ghi được" "The right UUID, and writable" \
        "${ACT_STEP_START[@]}" "${ACT_STEP_VERIFY[@]}"
    api_locked act_data_mount
}
# The label is set by Compose itself, so it also finds the containers when the
# app folder is on the missing disk. Returns 1 when it cannot be measured.
act_immich_cids() { docker ps -q --filter "label=com.docker.compose.project.working_dir=$APP_DIR" 2>/dev/null; }
act_stop_immich() {
    local ids
    case "$(act_docker_state)" in
        up) ;;
        missing) return 0 ;;
        *)  # Containers can outlive a crashed daemon. Do not guess.
            systemctl is-active --quiet docker 2>/dev/null && return 1
            pgrep -f 'containerd-shim-runc' >/dev/null 2>&1 && return 1
            return 0 ;;
    esac
    ids=$(act_immich_cids) || return 1
    if [ -f "$APP_DIR/docker-compose.yml" ]; then (cd "$APP_DIR" && timeout 300 docker compose stop -t 60) >>"$LOG_FILE" 2>&1 7>&-
    elif [ -n "$ids" ]; then
        # shellcheck disable=SC2086
        timeout 300 docker stop -t 60 $ids >>"$LOG_FILE" 2>&1
    fi
    ids=$(act_immich_cids) || return 1
    [ -z "$ids" ] || return 1
    [ ! -f "$APP_DIR/docker-compose.yml" ] || [ -z "$(cd "$APP_DIR" && docker compose ps --status running --services 2>/dev/null)" ]
}
act_data_mount() {
    local i mp opts out="$WORK_DIR/mount.log" d_vi="" d_en=""
    ev_step check run
    act_data_mount_pre || { act_stop check; return 1; }
    ev_step check ok; ev_step stop run
    if [ ${#ACT_MP[@]} -gt 0 ] && ! act_stop_immich; then
        act_fail stop failed "Chưa dừng được Immich nên chưa gắn ổ" "Immich could not be stopped, so the disk was not mounted" "Hãy khởi động lại máy rồi thử lại." "Restart the machine, then try again."
        return 1
    fi
    ev_step stop ok; ev_step mount run
    for i in ${ACT_MP[@]+"${!ACT_MP[@]}"}; do
        mp="${ACT_MP[i]}"
        mkdir -p "$mp"
        timeout 90 mount -o nosuid,nodev "$mp" > "$out" 2>&1 7>&-
        opts=",$(findmnt -rn -M "$mp" -o OPTIONS 2>/dev/null | head -1),"
        if ! act_is_mounted "$mp" || [ "$(act_mounted_uuid "$mp")" != "${ACT_MU[i]}" ] || [[ "$opts" == *,ro,* ]]; then
            act_tail_log "$out"
            act_fail mount failed "Chưa gắn được ổ dữ liệu" "The data disk could not be mounted" \
                "Sai UUID, ổ chỉ đọc hoặc ổ có lỗi. Immich đang dừng để không ghi nhầm chỗ. Ổ không bị sửa hay xoá gì." \
                "Wrong UUID, a read-only disk or a disk error. Immich stays stopped so that nothing is written to the wrong place. The disk was not changed."
            return 1
        fi
        ev_measure "$mp" "$mp" "$(t 'chưa gắn' 'not mounted')" "UUID ${ACT_MU[i]}"
    done
    ev_step mount ok
    scan_hardware >>"$LOG_FILE" 2>&1      # the app folder may have appeared with the disk
    act_pre_data || { act_stop start; return 1; }
    ensure_docker_running >>"$LOG_FILE" 2>&1
    act_immich_start_pre || { act_stop start; return 1; }
    act_bring_up start 60 || return 1
    ev_step verify ok
    if [ ${#ACT_SHADOW[@]} -gt 0 ]; then
        d_vi=" Có tệp ghi nhầm lúc ổ chưa gắn, vẫn còn nguyên bên dưới ${ACT_SHADOW[*]}."
        d_en=" Files written while the disk was missing are still there, underneath ${ACT_SHADOW[*]}."
    fi
    ev_result succeeded "Đã gắn ổ dữ liệu, Immich đang chạy" "Data disk mounted, Immich is running" "Phiên bản $ACT_VER.$d_vi" "Version $ACT_VER.$d_en"
}

# =============================================================================
#  backup.mount / backup.timer / backup.run
# =============================================================================
act_backup_uuid_pre() {
    ACT_BU=$(state_get BACKUP_UUID)
    [[ "$ACT_BU" =~ ^[A-Za-z0-9-]+$ ]] || { act_no BACKUP_OFF "Chưa bật sao lưu trên máy này" "Backup is not set up on this machine"; return 1; }
}
act_backup_disk_ok() { [ -n "${ACT_BU:-}" ] && [ "$(findmnt -no UUID "$BACKUP_MOUNT" 2>/dev/null | head -1)" = "$ACT_BU" ]; }
act_backup_writable() {   # a file of our own, removed at once
    local f
    f=$(mktemp "$BACKUP_MOUNT/.izz-write-test.XXXXXX" 2>/dev/null) || return 1
    rm -f -- "$f"
}

act_backup_mount_pre() {
    act_args_only && act_backup_uuid_pre || return 1
    act_backup_disk_ok && return 0
    if mountpoint -q "$BACKUP_MOUNT" 2>/dev/null; then
        act_no WRONG_DISK "Một ổ khác đang gắn ở $BACKUP_MOUNT. Hãy tháo ổ đó trong terminal." "Another disk is mounted on $BACKUP_MOUNT. Unmount it in a terminal."; return 1
    fi
    [ -e "$ACT_BY_UUID/$ACT_BU" ] || { act_no BACKUP_DISK_ABSENT "Máy không thấy ổ sao lưu. Hãy cắm ổ, chờ 10 giây rồi thử lại." "The backup disk is not detected. Plug it in, wait 10 seconds, then try again."; return 1; }
}
api_plan_backup_mount() {
    act_plan_limits
    act_backup_mount_pre || { act_refuse; return 1; }
    api_plan_json backup.mount "Gắn ổ sao lưu" "Mount the backup disk" \
        "$(act_arr "Gắn ổ có UUID $ACT_BU vào $BACKUP_MOUNT" "Mount the disk with UUID $ACT_BU on $BACKUP_MOUNT" "Không định dạng, không xoá gì" "Nothing is formatted or deleted")" "[]" 1
}
api_run_backup_mount() {
    ev_steps "${ACT_STEP_CHECK[@]}" \
        mount "Gắn ổ theo UUID" "Mount the disk by UUID" "Đúng ổ đã đăng ký" "It is the registered disk" \
        verify "Thử ghi" "Write test" "Ghi được vào ổ" "The disk is writable"
    api_locked act_backup_mount
}
act_backup_mount() {
    local out="$WORK_DIR/mount.log"
    ev_step check run
    act_backup_mount_pre || { act_stop check; return 1; }
    ev_step check ok; ev_step mount run
    if ! act_backup_disk_ok; then
        mkdir -p "$BACKUP_MOUNT"
        # By UUID and not through fstab: that line could name another disk.
        timeout 90 mount -o nosuid,nodev "UUID=$ACT_BU" "$BACKUP_MOUNT" > "$out" 2>&1 7>&-
        if ! act_backup_disk_ok; then
            act_tail_log "$out"
            act_fail mount failed "Chưa gắn được ổ sao lưu" "The backup disk could not be mounted" "Xem các dòng cuối. Ổ không bị sửa hay xoá gì." "See the last lines. The disk was not changed."
            return 1
        fi
    fi
    ev_step mount ok; ev_step verify run
    if ! act_backup_writable || ! act_backup_disk_ok; then
        act_fail verify verify_failed "Đã gắn ổ nhưng không ghi được" "Mounted, but the disk is not writable" "Ổ có thể đầy, chỉ đọc hoặc đang hỏng." "The disk may be full, read-only or failing."
        return 1
    fi
    ev_step verify ok
    if [ "$(act_fstab_uuid "$BACKUP_MOUNT")" = "$ACT_BU" ]; then
        ev_result succeeded "Ổ sao lưu đã sẵn sàng" "The backup disk is ready" "Đúng ổ, ghi được. Bạn có thể bấm Sao lưu ngay." "The right disk, writable. You can run a backup now."
    else
        ev_result succeeded "Ổ sao lưu đã sẵn sàng" "The backup disk is ready" "Đúng ổ, ghi được. Lưu ý: ổ sẽ không tự gắn sau khi khởi động lại máy. Hãy thiết lập lại sao lưu." "The right disk, writable. Note: it will not be mounted by itself after a restart. Set up the backup again."
    fi
}

act_backup_timer_pre() {
    act_args_only && act_backup_uuid_pre || return 1
    [ -f "$ACT_BACKUP_TIMER_FILE" ] && [ -x "$ACT_BACKUP_SCRIPT" ] || { act_no BACKUP_OFF "Chưa thiết lập sao lưu hằng đêm. Hãy dùng Bật sao lưu." "The nightly backup is not set up. Use Set up backup."; return 1; }
}
act_timer_next() {   # next run as text; empty = none planned
    local v
    v=$(LC_ALL=C systemctl show -p NextElapseUSecRealtime --value izz-immich-backup.timer 2>/dev/null) || return 0
    [ -n "$v" ] && [ "$v" != n/a ] && date -d "$v" '+%F %H:%M' 2>/dev/null
}
api_plan_backup_timer() {
    act_plan_limits
    act_backup_timer_pre || { act_refuse; return 1; }
    api_plan_json backup.timer "Bật lại lịch sao lưu" "Turn the backup schedule on again" \
        "$(act_arr "Bật lịch sao lưu hằng đêm" "Turn the nightly backup on" "Nếu đã lỡ một đêm, máy sẽ sao lưu bù ngay" "If a night was missed, a backup starts at once")" "[]" 1
}
api_run_backup_timer() {
    ev_steps "${ACT_STEP_CHECK[@]}" \
        enable "Bật lịch" "Turn the schedule on" "Lịch được bật và đang chạy" "The schedule is on and active" \
        verify "Đo lại" "Measure again" "Có giờ chạy tiếp theo" "A next run is planned"
    act_backup_timer
}
# The operation lock is NOT taken here: the timer may start a missed backup at
# once, and that job skips itself when the lock is held.
act_backup_timer() {
    local out="$WORK_DIR/timer.log" next
    ev_step check run
    act_backup_timer_pre || { act_stop check; return 1; }
    ev_step check ok; ev_step enable run
    systemctl daemon-reload > "$out" 2>&1
    systemctl enable --now izz-immich-backup.timer >> "$out" 2>&1
    if ! systemctl is-enabled --quiet izz-immich-backup.timer 2>/dev/null || ! systemctl is-active --quiet izz-immich-backup.timer 2>/dev/null; then
        act_tail_log "$out"
        act_fail enable failed "Chưa bật được lịch sao lưu" "The schedule could not be turned on" "Hãy thiết lập lại sao lưu." "Set up the backup again."
        return 1
    fi
    ev_step enable ok; ev_step verify run
    next=$(act_timer_next)
    if [ -z "$next" ]; then
        act_fail verify verify_failed "Lịch đã bật nhưng chưa có giờ chạy" "The schedule is on, but no run is planned" "Hãy thiết lập lại sao lưu." "Set up the backup again."
        return 1
    fi
    ev_step verify ok
    ev_result succeeded "Đã bật lại lịch sao lưu" "The backup schedule is on" "Lần tới: $next." "Next run: $next."
}

act_backup_run_pre() {
    act_args_only && act_backup_uuid_pre || return 1
    [ -x "$ACT_BACKUP_SCRIPT" ] || { act_no BACKUP_OFF "Chưa thiết lập sao lưu" "Backup is not set up"; return 1; }
    act_backup_disk_ok || { act_no BACKUP_DISK_OFFLINE "Ổ sao lưu chưa được gắn. Hãy bấm Gắn ổ sao lưu trước." "The backup disk is not mounted. Mount it first."; return 1; }
    # A missing data disk or a half-restored database would give a backup that
    # looks fine and holds nothing.
    act_pre_data && act_pre_docker || return 1
    [ -n "$(svc_cid database immich_postgres)" ] || { act_no IMMICH_DOWN "Database của Immich chưa chạy nên chưa sao lưu được. Hãy khởi động Immich trước." "The Immich database is not running, so it cannot be backed up. Start Immich first."; return 1; }
}
api_plan_backup_run() {
    act_plan_limits
    act_backup_run_pre || { act_refuse; return 1; }
    api_plan_json backup.run "Sao lưu ngay" "Back up now" \
        "$(act_arr "Chép database, ảnh mới và cấu hình sang ổ sao lưu" "Copy the database, new photos and settings to the backup disk" \
                   "Immich vẫn dùng được trong lúc sao lưu" "You can keep using Immich during the backup" \
                   "Xoá bộ sao lưu cũ hơn 14 ngày, luôn giữ ít nhất $MIN_OK_SETS bộ tốt mới nhất" "Delete backup sets older than 14 days, always keeping at least the $MIN_OK_SETS newest good ones")" "[]" 10
}
api_run_backup_run() {
    ev_steps "${ACT_STEP_CHECK[@]}" \
        database "Sao lưu database" "Back up the database" "Tệp sao lưu đọc được" "The backup file is readable" \
        library "Chép ảnh" "Copy the photos" "Chép xong không lỗi" "Copied without errors" \
        config "Chép cấu hình" "Copy the settings" "Bản chép giống bản gốc" "The copy equals the original" \
        verify "Kiểm lại bản sao lưu" "Check the backup again" "Database đọc được tới cuối, không thiếu tệp ảnh nào" "The database can be read to the end and no photo is missing"
    act_backup_run
}

# Files that are in the library but not (or differently) in the backup, ignoring
# those that changed after the backup began. Prints the count; returns 1 when it
# could not be measured.
act_library_missing() {   # act_library_missing <library> <start epoch>
    local list f c n=0
    list=$(LC_ALL=C timeout 3600 rsync -an8 --out-format='%i|%n' --exclude='/backups/' "$1/" "$BACKUP_MOUNT/library/" 2>>"$LOG_FILE") || return 1
    while IFS= read -r f; do
        [[ "$f" == '>f'* ]] || continue
        f="${f#*|}"
        # rsync writes control characters in a name as \#ooo. Such a name cannot
        # be looked up, so the file counts as missing instead of being skipped.
        if [[ "$f" != *'\#'* ]]; then
            c=$(stat -c %Z -- "$1/$f" 2>/dev/null) || continue     # removed meanwhile
            [ "$c" -gt "$2" ] && continue
        fi
        n=$((n + 1)); [ "$n" -le 5 ] && log "missing in backup: $f"
    done <<< "$list"
    printf '%s' "$n"
}

# The job itself takes the operation lock, so it must not be held here.
act_backup_run() {
    local out="$WORK_DIR/backup.log" lib start prev total=0 dbprev=0 used0="" pid rc set dump st s k v miss tail_txt
    local cur=0 done_n shown=-1 man
    local -a phase=(database library config)
    ev_step check run
    act_backup_run_pre || { act_stop check; return 1; }
    lib=$(data_paths | head -1)
    prev=$(backup_status_get time)
    # Yardsticks for the progress bar. Without them there is no bar, no guess.
    dump=$(find "$BACKUP_MOUNT/sets" -mindepth 2 -maxdepth 2 -name immich-db.sql.gz -size +0 -printf '%p %s\n' 2>/dev/null | sort | tail -1)
    dbprev=$(( $(to_int "${dump##* }") / 1048576 ))
    st=$(LC_ALL=C timeout 60 rsync -an --stats --no-human-readable --exclude='/backups/' "$lib/" "$BACKUP_MOUNT/library/" 2>/dev/null) \
        && total=$(( $(to_int "$(sed -n 's/^Total transferred file size: \([0-9,]*\).*/\1/p' <<< "$st" | tr -d ,)") / 1048576 ))
    ev_step check ok

    start=$(date +%s); : > "$out"
    "$ACT_BACKUP_SCRIPT" > "$out" 2>&1 3>&- 7>&- 9>&- </dev/null &
    pid=$!
    ev_step database run
    while :; do
        kill -0 "$pid" 2>/dev/null && k=alive || k=gone
        # Which part is running follows from the job's own messages.
        while [ "$cur" -lt 3 ]; do
            if grep -qE "^OK ${phase[cur]}" "$out"; then ev_step "${phase[cur]}" ok
            elif grep -qE "^ERROR.*${phase[cur]}" "$out"; then ev_step "${phase[cur]}" fail
            else break; fi
            cur=$((cur + 1)); shown=-1
            [ "$cur" -lt 3 ] && ev_step "${phase[cur]}" run
        done
        [ "$k" = gone ] && break
        set=$(sed -n 's/^=== backup \([0-9-]*\) start.*/\1/p' "$out" | head -1)
        if [ "$cur" -eq 0 ] && [ "$dbprev" -gt 0 ] && [ -n "$set" ]; then
            done_n=$(( $(to_int "$(stat -c %s "$BACKUP_MOUNT/sets/$set/immich-db.sql.gz" 2>/dev/null)") / 1048576 ))
            [ "$done_n" -gt "$dbprev" ] && done_n=$dbprev
            [ "$done_n" -ne "$shown" ] && { ev_progress database "$done_n" "$dbprev" MB; shown=$done_n; }
        elif [ "$cur" -eq 1 ] && [ "$total" -gt 0 ]; then
            v=$(df -BM --output=used "$BACKUP_MOUNT" 2>/dev/null | tail -1 | tr -dc '0-9'); v=$(to_int "$v")
            [ -n "$used0" ] || used0=$v
            done_n=$((v - used0)); [ "$done_n" -lt 0 ] && done_n=0
            [ "$done_n" -gt "$total" ] && done_n=$total
            [ "$done_n" -ne "$shown" ] && { ev_progress library "$done_n" "$total" MB; shown=$done_n; }
        fi
        sleep 3
    done
    wait "$pid"; rc=$?
    log "backup job exit code $rc"; act_tail_log "$out" 5

    if [ "$rc" -eq 75 ]; then
        [ "$cur" -lt 3 ] && ev_step "${phase[cur]}" fail
        ev_result failed "Chưa sao lưu: đang có việc khác chạy" "No backup: another operation is running" "Thử lại khi việc đó xong." "Try again when it has finished."
        return 1
    fi
    set=$(sed -n 's/^=== backup \([0-9-]*\) start.*/\1/p' "$out" | head -1)
    [ -n "$set" ] || set=$(backup_status_get set)
    man="$BACKUP_MOUNT/sets/$set/manifest"
    # Parts the job did not mention are taken from its manifest.
    while [ "$cur" -lt 3 ]; do
        s="${phase[cur]}"; k="$s"; [ "$s" = database ] && k=db
        if [ -n "$set" ] && grep -q "^$k=ok" "$man" 2>/dev/null; then ev_step "$s" ok; else ev_step "$s" fail; fi
        cur=$((cur + 1))
    done
    if [ "$rc" -eq 76 ] && [ -n "$(sed -n 's/^suspect=//p' "$man" 2>/dev/null)" ]; then
        act_fail verify verify_failed "Đã sao lưu, nhưng có thay đổi đáng ngờ" "Backed up, but there are suspicious changes" \
            "Ảnh hoặc tài khoản thay đổi nhiều bất thường so với lần trước. Không bộ sao lưu cũ nào bị xoá. Hãy mở Immich xem ảnh còn đủ không." \
            "Photos or accounts changed far more than usual since the last backup. No older backup is deleted. Open Immich and check that your photos are all there."
        return 1
    elif [ "$rc" -eq 76 ]; then
        act_fail verify verify_failed "Sao lưu chưa đầy đủ" "The backup is incomplete" "Database đã có bản sao, nhưng ảnh hoặc cấu hình còn lỗi. Các bộ sao lưu cũ vẫn còn." "The database is saved, but photos or settings had errors. Older backups are kept."
        return 1
    elif [ "$rc" -ne 0 ]; then
        act_fail verify failed "Sao lưu thất bại" "The backup failed" "Xem các dòng cuối. Các bộ sao lưu cũ vẫn còn." "See the last lines. Older backups are kept."
        return 1
    fi

    # Exit code 0 is a claim. What is on the disk decides.
    ev_step verify run
    ACT_VI=""; ACT_EN=""
    if ! act_backup_disk_ok; then ACT_VI="Ổ sao lưu đã bị tháo."; ACT_EN="The backup disk was removed."
    elif [ -z "$set" ] || [ "$(backup_status_get result)" != ok ] || [ "$(to_int "$(backup_status_get time)")" -lt "$start" ] || [ "$(backup_status_get uuid)" != "$ACT_BU" ]; then
        ACT_VI="Không có kết quả mới của lần chạy này trên ổ sao lưu."; ACT_EN="The backup disk holds no new result of this run."
    elif ! { grep -q '^db=ok' "$man" && grep -q '^library=ok' "$man" && grep -q '^config=ok' "$man"; } 2>/dev/null; then
        ACT_VI="Bảng kê của bộ sao lưu báo thiếu."; ACT_EN="The manifest of this backup reports a missing part."
    elif ! tail_txt=$(zcat -- "$BACKUP_MOUNT/sets/$set/immich-db.sql.gz" 2>/dev/null | tail -n 5) || [[ "$tail_txt" != *"cluster dump complete"* ]]; then
        ACT_VI="Bản sao database không đọc được tới cuối."; ACT_EN="The database copy cannot be read to its end."
    elif ! miss=$(act_library_missing "$lib" "$start"); then
        ACT_VI="Không đối chiếu được ảnh gốc với bản sao, nên chưa rõ có đủ không."; ACT_EN="Photos and copy could not be compared, so it is not known whether it is complete."
    elif [ "$miss" -ne 0 ]; then
        ACT_VI="Còn $miss tệp ảnh chưa có trong bản sao."; ACT_EN="$miss files are not in the copy."
    fi
    if [ -n "$ACT_VI" ]; then
        act_fail verify verify_failed "Sao lưu chạy xong nhưng kiểm lại chưa đạt" "The backup ran, but the check failed" "$ACT_VI" "$ACT_EN"; return 1
    fi
    ev_measure "Bản sao lưu tốt gần nhất" "Last good backup" "$(act_when "$prev")" "$(act_when "$(backup_status_get time)")"
    ev_step verify ok
    ev_result succeeded "Đã sao lưu xong" "Backup complete" "Bộ $set: đủ database, ảnh và cấu hình." "Set $set: database, photos and settings."
}

# =============================================================================
#  tailscale.up / tailscale.serve
# =============================================================================
# Sets TSS_STATE TSS_ONLINE TSS_URL TSS_DNS TSS_DAYS TSS_IP; returns 1 when the
# Tailscale service gives no answer.
act_ts_read() {
    local j; local -a o=()
    j=$(timeout "$(act_left 15)" tailscale status --json 2>/dev/null) || true
    mapfile -t o < <(printf '%s' "$j" | python3 -I -c '
import datetime, json, sys
d = json.load(sys.stdin)
s = d.get("Self") or {}
days = ""
if s.get("KeyExpiry"):
    end = datetime.datetime.fromisoformat(s["KeyExpiry"])
    days = (end - datetime.datetime.now(datetime.timezone.utc)).days
ip = [i for i in (d.get("TailscaleIPs") or []) if ":" not in i]
for v in (d.get("BackendState") or "", "yes" if s.get("Online") else "no", d.get("AuthURL") or "",
          (s.get("DNSName") or "").rstrip("."), days, ip[0] if ip else ""):
    print(str(v).replace("\n", " "))
' 2>/dev/null)
    TSS_STATE="${o[0]:-}"; TSS_ONLINE="${o[1]:-no}"; TSS_URL="${o[2]:-}"; TSS_DNS="${o[3]:-}"; TSS_DAYS="${o[4]:-}"; TSS_IP="${o[5]:-}"
    [ -n "$TSS_STATE" ] && [ "$TSS_STATE" != NoState ]
}
act_ts_online()   { act_ts_read && [ "$TSS_STATE" = Running ] && [ "$TSS_ONLINE" = yes ] && [ -n "$TSS_IP" ]; }
act_ts_key_soon() { [[ "$TSS_DAYS" =~ ^-?[0-9]+$ ]] && [ "$TSS_DAYS" -lt "$ACT_KEY_WARN_DAYS" ]; }
act_ts_link_ok()  { [[ "$1" =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?/[A-Za-z0-9/_.?=%\&-]*$ ]]; }

act_tailscale_up_pre() {
    act_args_only || return 1
    type -P tailscale >/dev/null || { act_no TAILSCALE_MISSING "Máy chưa cài Tailscale" "Tailscale is not installed"; return 1; }
    command -v python3 >/dev/null 2>&1 || { act_no PYTHON_MISSING "Thiếu python3 nên không đọc được trạng thái Tailscale" "python3 is missing, so the Tailscale state cannot be read"; return 1; }
}
api_plan_tailscale_up() {
    act_plan_limits
    act_tailscale_up_pre || { act_refuse; return 1; }
    local -a c=()
    if act_ts_online && act_ts_key_soon; then
        c=("Mở trang quản trị Tailscale để bạn tắt hạn khoá của máy này, còn $TSS_DAYS ngày" "Open the Tailscale admin page, where you turn off key expiry for this machine, $TSS_DAYS days left")
    else
        c=("Kết nối máy này với Tailscale" "Connect this machine to Tailscale" "Nếu cần đăng nhập, một đường dẫn sẽ hiện ra. Bạn có 10 phút để mở." "If a sign-in is needed, a link appears. You have 10 minutes to open it.")
    fi
    c+=("Giữ nguyên các thiết lập Tailscale khác" "Other Tailscale settings stay as they are")
    api_plan_json tailscale.up "Kết nối Tailscale" "Connect Tailscale" "$(act_arr "${c[@]}")" "[]" 3
}
api_run_tailscale_up() {
    ev_steps "${ACT_STEP_CHECK[@]}" \
        login "Kết nối và đăng nhập" "Connect and sign in" "Tailscale nhận máy này" "Tailscale accepts this machine" \
        verify "Đo lại" "Measure again" "Máy đang trực tuyến và có địa chỉ" "The machine is online and has an address"
    act_tailscale_up
}
# No operation lock: waiting 10 minutes for a person must not make the nightly
# backup skip itself, and nothing here touches Docker or the data.
act_tailscale_up() {
    local out="$WORK_DIR/tsup.log" pid i last="" days rc
    ev_step check run
    act_tailscale_up_pre || { act_stop check; return 1; }
    if ! act_ts_read; then
        systemctl start tailscaled >>"$LOG_FILE" 2>&1
        for i in 1 2 3 4 5 6 7 8 9 10; do act_ts_read && break; sleep 2; done
        [ -n "$TSS_STATE" ] || { act_no TAILSCALED_DOWN "Dịch vụ Tailscale không chạy. Xem: sudo journalctl -u tailscaled -n 50" "The Tailscale service is not running. See: sudo journalctl -u tailscaled -n 50"; act_stop check; return 1; }
    fi
    ev_step check ok; ev_step login run
    if ! act_ts_online; then
        # Bare "up": the only form that keeps every setting made earlier. The
        # link is read from the daemon, not from text meant for people.
        : > "$out"
        tailscale up > "$out" 2>&1 3>&- 7>&- 9>&- </dev/null &
        pid=$!
        for ((i = 0; i < 300; i++)); do
            act_ts_online && break
            if [ "$TSS_STATE" = NeedsLogin ] && [ -n "$TSS_URL" ] && [ "$TSS_URL" != "$last" ] && act_ts_link_ok "$TSS_URL"; then
                last="$TSS_URL"; ev_link "$last" "Đăng nhập Tailscale" "Sign in to Tailscale"
            elif [ "$TSS_STATE" = NeedsMachineAuth ] && [ "$last" != approve ]; then
                last=approve; ev_link "https://login.tailscale.com/admin/machines" "Duyệt máy này trong Tailscale" "Approve this machine in Tailscale"
            fi
            if ! kill -0 "$pid" 2>/dev/null; then
                wait "$pid"; rc=$?
                [ "$rc" -eq 0 ] || break
            fi
            sleep 2
        done
        kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
        if ! act_ts_online; then
            [ -z "$last" ] && act_tail_log "$out"
            if [ -n "$last" ]; then act_fail login failed "Chưa đăng nhập xong" "Not signed in yet" "Đã hết 10 phút hoặc đăng nhập bị từ chối. Bấm lại để có đường dẫn mới." "The 10 minutes are up, or the sign-in was refused. Try again to get a new link."
            else act_fail login failed "Chưa kết nối được Tailscale" "Tailscale could not connect" "Trạng thái: ${TSS_STATE:-không rõ}. Kiểm tra mạng của máy." "State: ${TSS_STATE:-unknown}. Check the network of this machine."; fi
            return 1
        fi
    fi
    ev_step login ok; ev_step verify run; sleep 5
    if ! act_ts_online; then
        act_fail verify verify_failed "Đã đăng nhập nhưng máy chưa trực tuyến" "Signed in, but the machine is not online" "Trạng thái: ${TSS_STATE:-không rõ}." "State: ${TSS_STATE:-unknown}."
        return 1
    fi
    # A key that is about to end cuts remote access within days. Signing in again
    # from here would drop the very connection the user may be using, so the
    # expiry is turned off by the user in the admin console and measured here.
    if act_ts_key_soon; then
        days="$TSS_DAYS"
        ev_link "https://login.tailscale.com/admin/machines" "Chọn máy này, rồi chọn Disable key expiry" "Choose this machine, then Disable key expiry"
        for ((i = 0; i < 120; i++)); do sleep 5; act_ts_online && ! act_ts_key_soon && break; done
        if ! act_ts_online || act_ts_key_soon; then
            act_fail verify verify_failed "Đang kết nối, nhưng khoá sắp hết hạn" "Connected, but the key is about to expire" "Còn ${TSS_DAYS:-$days} ngày. Hãy tắt hạn khoá trong trang quản trị Tailscale." "${TSS_DAYS:-$days} days left. Turn off key expiry in the Tailscale admin page."
            return 1
        fi
        ev_measure "Hạn khoá (ngày)" "Key expiry (days)" "$days" "${TSS_DAYS:-$(t 'không hết hạn' 'never')}"
    fi
    ev_step verify ok
    ev_result succeeded "Tailscale đã kết nối" "Tailscale is connected" "Tên máy: ${TSS_DNS:-không rõ}, địa chỉ $TSS_IP." "Name: ${TSS_DNS:-unknown}, address $TSS_IP."
}

# Who owns https://<this machine>/ ? Prints free, ours, or what it points to;
# returns 1 when it cannot be measured. serve_https_target sees proxies only, so
# the full configuration is read too: a folder, a text or a TCP forward on :443
# belongs to somebody as well.
act_serve_owner() {   # act_serve_owner <immich port>
    local j v txt
    j=$(timeout "$(act_left 15)" tailscale serve status --json 2>/dev/null) || return 1
    v=$(printf '%s' "${j:-null}" | python3 -I -c '
import json, sys
root = json.load(sys.stdin) or {}
found = []
if any(on and name.endswith(":443") for name, on in (root.get("AllowFunnel") or {}).items()):
    print("funnel"); sys.exit()
for c in [root] + list((root.get("Foreground") or {}).values()):
    tcp = (c.get("TCP") or {}).get("443")
    if tcp and not tcp.get("HTTPS"):
        found.append("TCP " + str(tcp.get("TCPForward") or "443"))
    for name, web in (c.get("Web") or {}).items():
        h = (web.get("Handlers") or {}).get("/")
        if name.endswith(":443") and h is not None:
            found.append(str(h.get("Proxy") or h.get("Path") or "text"))
print((found or ["free"])[0].replace("\n", " "))
' 2>/dev/null) || return 1
    [ -n "$v" ] || return 1
    txt=$(serve_https_target 443)
    [ "$v" = free ] && [ -n "$txt" ] && v="$txt"
    case "$v" in "http://127.0.0.1:$1"|"http://localhost:$1"|"127.0.0.1:$1"|"localhost:$1") v=ours ;; esac
    printf '%s' "$v"
}
act_tailscale_serve_pre() {
    act_tailscale_up_pre && act_pre_data || return 1
    act_ts_online || { act_no TAILSCALE_DOWN "Tailscale chưa kết nối. Hãy bấm Kết nối Tailscale trước." "Tailscale is not connected. Connect it first."; return 1; }
    [ -n "$TSS_DNS" ] || { act_no NO_MAGICDNS "Máy chưa có tên trong Tailscale. Bật MagicDNS tại https://login.tailscale.com/admin/dns" "This machine has no Tailscale name. Turn on MagicDNS at https://login.tailscale.com/admin/dns"; return 1; }
    ACT_PORT=$(get_current_port "$APP_DIR")
    immich_http_ok "http://127.0.0.1:$ACT_PORT" 5 || { act_no IMMICH_DOWN "Immich chưa trả lời trên máy này. Hãy khởi động Immich trước." "Immich does not answer on this machine. Start Immich first."; return 1; }
    # Whoever opens an Immich without an administrator first becomes one.
    case "$(act_has_admin "$ACT_PORT")" in
        yes) ;;
        no) act_no NO_ADMIN "Immich chưa có tài khoản quản trị. Nếu mới cài, hãy tạo tài khoản trước. Nếu máy đã từng có ảnh, đừng tạo, hãy chạy: sudo izz-immich" "Immich has no administrator account. On a new installation, create it first. If this machine already held photos, do not: run sudo izz-immich"; return 1 ;;
        *) act_no ADMIN_UNKNOWN "Không xác định được Immich đã có tài khoản quản trị chưa, nên chưa mở ra ngoài" "It is not known whether Immich has an administrator account, so no address was created"; return 1 ;;
    esac
    ACT_OWNER=$(act_serve_owner "$ACT_PORT") || { act_no SERVE_UNKNOWN "Không đọc được cấu hình địa chỉ HTTPS của Tailscale, nên không thay đổi gì" "The Tailscale HTTPS configuration cannot be read, so nothing was changed"; return 1; }
    case "$ACT_OWNER" in
        free|ours) ;;
        funnel) act_no FUNNEL_ON "Địa chỉ này đang mở ra Internet qua Tailscale Funnel. Hãy tắt trong terminal: sudo tailscale funnel --https=443 off" "This address is open to the internet through Tailscale Funnel. Turn it off in a terminal: sudo tailscale funnel --https=443 off"; return 1 ;;
        *) act_no PORT_IN_USE "Địa chỉ này đang thuộc dịch vụ khác: $ACT_OWNER. izz-immich không ghi đè." "This address already belongs to another service: $ACT_OWNER. izz-immich does not overwrite it."; return 1 ;;
    esac
}
api_plan_tailscale_serve() {
    act_plan_limits
    act_tailscale_serve_pre || { act_refuse; return 1; }
    local vi="Mở Immich tại https://$TSS_DNS" en="Offer Immich at https://$TSS_DNS"
    [ "$ACT_OWNER" = ours ] && { vi="Địa chỉ https://$TSS_DNS đã có: chỉ kiểm tra lại"; en="https://$TSS_DNS exists already: only check it"; }
    api_plan_json tailscale.serve "Địa chỉ xem ảnh từ xa" "Address for remote access" \
        "$(act_arr "$vi" "$en" "Chỉ thiết bị trong mạng Tailscale của bạn mở được" "Only devices in your Tailscale network can open it")" \
        "$(act_arr "Tên máy sẽ xuất hiện trong danh bạ chứng chỉ công khai" "The machine name will appear in the public certificate log")" 3
}
api_run_tailscale_serve() {
    ev_steps "${ACT_STEP_CHECK[@]}" \
        serve "Tạo địa chỉ HTTPS" "Create the HTTPS address" "Địa chỉ trỏ đúng tới Immich" "The address points to Immich" \
        verify "Mở thử" "Try it" "Immich trả lời qua HTTPS" "Immich answers over HTTPS"
    api_locked act_tailscale_serve
}
# One attempt, under the operation lock: look again, then claim a FREE address.
act_serve_once() {
    [ "$(act_serve_owner "$ACT_PORT")" = free ] || return 1
    timeout 20 tailscale serve --bg "$ACT_PORT" > "$WORK_DIR/serve.log" 2>&1 7>&- 9>&- </dev/null
    return 0
}
act_https_pong() {
    local body
    immich_http_ok "https://$TSS_DNS" 15 && return 0
    # The server itself may not use Tailscale's DNS. Certificate and name are
    # still checked here, only the lookup is skipped.
    body=$(curl -s --max-time 15 --resolve "$TSS_DNS:443:$TSS_IP" "https://$TSS_DNS/api/server/ping" 2>/dev/null) || return 1
    [[ "$body" == *pong* ]]
}
act_tailscale_serve() {
    local i url sent=false owner="" ok=false
    ev_step check run
    act_tailscale_serve_pre || { act_stop check; return 1; }
    ev_step check ok; ev_step serve run
    # HTTPS must be allowed once per Tailscale network. Until then the command
    # prints a link and may even exit 0 without having done anything.
    for ((i = 0; i < 20; i++)); do
        owner=$(act_serve_owner "$ACT_PORT") || owner="?"
        [ "$owner" = ours ] && break
        [ "$owner" = free ] || break
        : > "$WORK_DIR/serve.log"
        act_serve_once
        owner=$(act_serve_owner "$ACT_PORT") || owner="?"
        [ "$owner" = ours ] && break
        url=$(grep -oE 'https://login\.tailscale\.com/[A-Za-z0-9/_.?=%&-]+' "$WORK_DIR/serve.log" | head -1)
        [ -n "$url" ] || break
        [ "$sent" = true ] || { ev_link "$url" "Cho phép HTTPS trong Tailscale" "Allow HTTPS in Tailscale"; sent=true; }
        sleep 10
    done
    if [ "$owner" != ours ]; then
        act_tail_log "$WORK_DIR/serve.log"
        if [ "$sent" = true ]; then act_fail serve failed "Chưa bật HTTPS trong Tailscale" "HTTPS is not allowed in Tailscale yet" "Mở đường dẫn để cho phép, rồi bấm lại." "Open the link to allow it, then try again."
        else act_fail serve verify_failed "Chưa tạo được địa chỉ" "The address was not created" "Kiểm tra MagicDNS và HTTPS tại https://login.tailscale.com/admin/dns" "Check MagicDNS and HTTPS at https://login.tailscale.com/admin/dns"; fi
        return 1
    fi
    ev_step serve ok; ev_step verify run
    for ((i = 0; i < 12; i++)); do act_https_pong && { ok=true; break; }; sleep 5; done    # the first certificate takes a while
    if [ "$ok" != true ]; then
        act_fail verify verify_failed "Địa chỉ đã tạo nhưng chưa mở được" "The address exists, but does not answer yet" "https://$TSS_DNS chưa trả lời. Chờ vài phút để cấp chứng chỉ rồi bấm lại." "https://$TSS_DNS does not answer. Wait a few minutes for the certificate, then try again."
        return 1
    fi
    ev_step verify ok
    ev_result succeeded "Đã xem được Immich từ xa" "Immich can be opened remotely" "Địa chỉ: https://$TSS_DNS" "Address: https://$TSS_DNS"
}
