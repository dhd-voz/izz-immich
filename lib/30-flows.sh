# shellcheck shell=bash
# =============================================================================
#  FLOWS WITHOUT QUESTIONS — immich.update, immich.setup, backup.setup
#  (docs/CONTRACT.md, section 3)
#
#  Same safety conditions as the menu versions in izz-immich.sh: a fresh and
#  complete backup before an update, a recovery marker before the first start
#  of a new version, an exact version pin, no downgrade, no major version past
#  IMMICH_MAX_MAJOR, no formatting and no deletion of anything on any disk.
#
#  Every function here that can fail sets FLOW_CODE / FLOW_VI / FLOW_EN through
#  flow_err, so the plan, the events and the log all give the same reason.
# =============================================================================
api_register immich.update high
api_register immich.setup  high
api_register backup.setup  high

FLOW_FSTAB="/etc/fstab"
FLOW_DATA_MOUNT="/mnt/immich-data"         # the tool chooses the folder, never the caller
FLOW_BK_SCRIPT="/usr/local/bin/izz-immich-backup.sh"
FLOW_UNIT_DIR="/etc/systemd/system"
FLOW_LOGROTATE="/etc/logrotate.d/izz-immich"
FLOW_BOOT_ID_FILE="/proc/sys/kernel/random/boot_id"
FLOW_POLL_SEC=5
FLOW_STALL_SEC=900                         # no sign of work for this long = stuck
FLOW_WAIT_MAX=21600                        # give up watching (never stops Immich) after 6 h
FLOW_MAX_CRASHES=5
FLOW_NEED_GB=10                            # same floor as preflight_setup

FLOW_CODE=""; FLOW_VI=""; FLOW_EN=""       # reason of the last failure
FLOW_STEP=""; FLOW_QUIET_STEPS=false; FLOW_TICK_PID=""
FLOW_CHANGES=(); FLOW_WARNINGS=()
FLOW_NOTES_VI=""; FLOW_NOTES_EN=""         # true but not fatal: shown in the result

# ---- Small helpers -----------------------------------------------------------
flow_err() {   # flow_err <CODE> "vi" "en"
    FLOW_CODE="$1"; FLOW_VI="$2"; FLOW_EN="$3"
    log "FLOW $1: $3"
    return 1
}
flow_note()   { FLOW_NOTES_VI="${FLOW_NOTES_VI} $1"; FLOW_NOTES_EN="${FLOW_NOTES_EN} $2"; log "FLOW note: $2"; }
flow_change() { FLOW_CHANGES+=("$(j_t "$1" "$2")"); }
flow_warn()   { FLOW_WARNINGS+=("$(j_t "$1" "$2")"); }
flow_list()   { local IFS=,; printf '[%s]' "$*"; }
flow_now()    { date +%s; }

flow_begin() { [ "$FLOW_QUIET_STEPS" = true ] && return 0; FLOW_STEP="$1"; ev_step "$1" run; }
flow_done()  { [ "$FLOW_QUIET_STEPS" = true ] && return 0; ev_step "$FLOW_STEP" ok; FLOW_STEP=""; }

# flow_stop <state> "title vi" "title en" ["what is safe / what next" vi en]
flow_stop() {
    [ -n "$FLOW_STEP" ] && ev_step "$FLOW_STEP" fail
    FLOW_STEP=""
    ev_result "$1" "$2" "$3" "${FLOW_VI}${4:+ $4} (mã ${FLOW_CODE:-UNKNOWN})" "${FLOW_EN}${5:+ $5} (code ${FLOW_CODE:-UNKNOWN})"
    return 1
}

# A caller that sends an argument we do not know is refused, not ignored.
flow_args_only() {
    local k a ok
    for k in ${API_ARG[@]+"${!API_ARG[@]}"}; do
        ok=false; for a in "$@"; do [ "$k" = "$a" ] && ok=true; done
        [ "$ok" = true ] || { flow_err BAD_ARGUMENT "Có tham số lạ: $k." "Unknown argument: $k."; return 1; }
    done
}

flow_lock_free() {
    ( exec 8>"$OP_LOCK" && flock -n 8 ) && return 0
    flow_err BUSY "Đang có việc khác chạy, ví dụ sao lưu. Hãy thử lại sau ít phút." \
                  "Another operation is running, for example a backup. Try again in a few minutes."
}

# Whole GB free on the filesystem that holds PATH. Empty = could not measure.
flow_free_gb() {
    local p n
    p=$(existing_parent "$1"); [ -n "$p" ] || return 1
    n=$(df -BG --output=avail "$p" 2>/dev/null | tail -1 | tr -dc '0-9') || return 1
    [[ "$n" =~ ^[0-9]+$ ]] && printf '%s' "$n"
}
flow_need_space() {   # flow_need_space <path> <GB> "what vi" "what en"
    local free; free=$(flow_free_gb "$1") || free=""
    [ -n "$free" ] || { flow_err DISK_UNKNOWN "Không đo được chỗ trống của $3." "Could not measure the free space of $4."; return 1; }
    [ "$free" -ge "$2" ] || { flow_err DISK_FULL "Chỗ trống của $3 còn $free GB, cần ít nhất $2 GB." "Only $free GB free on $4, at least $2 GB is needed."; return 1; }
}

# Copies the last line of a growing file into the events, so that a long
# download or backup is visibly alive. The helper process must hold neither the
# operation lock nor, through its sleep, the event stream after we are done.
flow_tick_start() {   # flow_tick_start <file> [step id whose image layers are counted]
    local f="$1" step="${2:-}"
    (
        exec 7>&- 9>&-
        last=""; seen=""
        while kill -0 "$$" 2>/dev/null; do
            line=$(tail -c 4000 "$f" 2>/dev/null | tr '\r' '\n' | sed -e 's/\x1b\[[0-9;?]*[A-Za-z]//g' -e '/^[[:space:]]*$/d' | tail -n 1 | cut -c1-200)
            if [ -n "$line" ] && [ "$line" != "$last" ]; then last="$line"; ev_log "$line"; fi
            if [ -n "$step" ]; then
                all=$(grep -aoE '^ *[0-9a-f]{12} (Pulling fs layer|Already exists)' "$f" 2>/dev/null | awk '{print $1}' | sort -u | count_matches .)
                got=$(grep -aoE '^ *[0-9a-f]{12} (Pull complete|Already exists)' "$f" 2>/dev/null | awk '{print $1}' | sort -u | count_matches .)
                if [ "$all" -gt 0 ] && [ "$got/$all" != "$seen" ]; then seen="$got/$all"; ev_progress "$step" $((got * 100 / all)) 100 "%"; fi
            fi
            sleep "$FLOW_POLL_SEC" 3>&-
        done
    ) &
    FLOW_TICK_PID=$!
}
flow_tick_stop() {
    [ -n "$FLOW_TICK_PID" ] || return 0
    kill "$FLOW_TICK_PID" 2>/dev/null
    wait "$FLOW_TICK_PID" 2>/dev/null
    FLOW_TICK_PID=""
}

# ---- Facts about Immich ------------------------------------------------------
flow_db_has_cluster() {   # flow_db_has_cluster <database dir>
    db_dir_has_cluster "$1"
}

# Number of photos and videos in the running database. Empty = not measured.
flow_assets() {
    local cid u d
    cid=$(svc_cid database immich_postgres); [ -n "$cid" ] || return 0
    u=$(env_get DB_USERNAME "$APP_DIR/.env") || u=""; d=$(env_get DB_DATABASE_NAME "$APP_DIR/.env") || d=""
    asset_count "$cid" "${u:-postgres}" "${d:-immich}"
}

# The version an image really contains, not the one its tag promises. A compose
# file with a fixed image ignores IMMICH_VERSION: that shows here, before any
# change, instead of after the restart.
flow_image_version() {   # flow_image_version <dir> <version>
    local img v
    img=$(cd "$1" 2>/dev/null && IMMICH_VERSION="$2" docker compose config --images 2>/dev/null | grep -E '/immich-server([:@]|$)') || return 1
    img="${img%%$'\n'*}"
    v=$(docker image inspect "$img" --format '{{index .Config.Labels "org.opencontainers.image.version"}}' 2>/dev/null | tr -d ' \r\n"') || return 1
    case "$v" in ""|"<no value>"|"<nil>") return 1 ;; esac
    [[ "$v" == v* ]] || v="v$v"
    printf '%s' "$v"
}

flow_images_present() {   # every image of the compose graph is on this machine
    local img imgs
    imgs=$(cd "$1" 2>/dev/null && docker compose config --images 2>/dev/null) || return 1
    [ -n "$imgs" ] || return 1
    while IFS= read -r img; do
        docker image inspect "$img" >/dev/null 2>&1 || { log "image missing: $img"; return 1; }
    done <<< "$imgs"
}

# The folders in .env must be on the disks they were set up on. A missing disk
# leaves an empty folder of the same name on the system disk.
flow_data_mounts_ok() {
    local p u m
    while IFS= read -r p; do
        restore_expected_mount_ok "$p" >>"$LOG_FILE" 2>&1 \
            || { flow_err DATA_MOUNT_MISSING "Ổ chứa ảnh chưa được gắn: $p." "The disk that holds your photos is not mounted: $p."; return 1; }
    done < <(data_paths)
    u=$(state_get DATA_UUID); m=$(state_get DATA_MOUNT)
    if [ -n "$u" ] && [ -n "$m" ] && [ "$(findmnt -no UUID -M "$m" 2>/dev/null)" != "$u" ]; then
        flow_err DATA_MOUNT_MISSING "Ổ chứa ảnh chưa được gắn đúng ở $m." "The photo disk is not mounted correctly at $m."; return 1
    fi
}

# ---- Waiting for Immich, by progress -----------------------------------------
# A database migration takes seconds on a small library and can take hours on a
# large one, with the web page silent and the container "unhealthy" meanwhile.
# So the clock restarts whenever there is evidence of work: new log lines, a
# container state change, or a statement running in the database.
#   0 ready   1 no progress   2 keeps crashing   3 Docker does not answer   4 watched too long
flow_wait_immich() {   # flow_wait_immich <dir> <port>
    local dir="$1" port="$2" t0 last now sig old="" srv db n base="" tot=0 bad=0 nodocker=0 stopped=0 line shown="" u d busy
    t0=$(flow_now); last=$t0
    u=$(env_get DB_USERNAME "$dir/.env") || u=""; u="${u:-postgres}"
    d=$(env_get DB_DATABASE_NAME "$dir/.env") || d=""; d="${d:-immich}"
    while :; do
        now=$(flow_now)
        if ! timeout 20 docker info >/dev/null 2>&1; then
            nodocker=$((nodocker + 1))
            [ "$nodocker" -ge 6 ] && return 3
        else
            nodocker=0
            immich_service_state "$dir" && immich_http_ok "http://127.0.0.1:${port}" 5 && return 0
            srv=$(svc_cid_all immich-server immich_server); db=$(svc_cid_all database immich_postgres)
            busy=0
            [ -n "$db" ] && busy=$(timeout 20 docker exec "$db" psql -X -U "$u" -d "$d" -tAc \
                "SELECT count(*) FROM pg_stat_activity WHERE datname = current_database() AND pid <> pg_backend_pid() AND backend_type = 'client backend' AND state = 'active' AND coalesce(wait_event_type, '') <> 'Lock'" 2>/dev/null)
            busy=$(to_int "$busy")
            line=$(cd "$dir" && timeout 20 docker compose logs --no-color --timestamps --tail 15 immich-server database 2>/dev/null)
            sig="${SVC_RUNNING}/${SVC_MISSING}/${SVC_UNHEALTHY}/$(cksum <<< "$line")"
            if [ "$sig" != "$old" ] || [ "$busy" -gt 0 ]; then old="$sig"; last=$now; fi
            line=$(sed -e 's/\x1b\[[0-9;?]*[A-Za-z]//g' -e '/^[[:space:]]*$/d' <<< "$line" | tail -n 1 | cut -c1-200)
            if [ -n "$line" ] && [ "$line" != "$shown" ]; then shown="$line"; ev_log "$line"; fi

            # New log lines are no progress when each start ends in a crash. A
            # few restarts are normal while the database is still coming up.
            n=$(to_int "$(docker inspect --format '{{.RestartCount}}' "${srv:-none}" 2>/dev/null)")
            if [ -n "$base" ] && [ "$n" -gt "$base" ]; then
                tot=$((tot + n - base))
                [ -n "$db" ] && timeout 20 docker exec "$db" pg_isready -q -U "$u" >/dev/null 2>&1 && bad=$((bad + n - base))
            fi
            base="$n"
            { [ "$bad" -ge "$FLOW_MAX_CRASHES" ] || [ "$tot" -ge $((FLOW_MAX_CRASHES * 6)) ]; } && return 2
            case "$(docker inspect --format '{{.State.Status}}' "${srv:-none}" 2>/dev/null)" in
                exited|dead|created|"") stopped=$((stopped + 1)); [ "$stopped" -ge 12 ] && return 2 ;;
                *) stopped=0 ;;
            esac
        fi
        [ $((now - last)) -ge "$FLOW_STALL_SEC" ] && return 1
        [ $((now - t0)) -ge "$FLOW_WAIT_MAX" ] && return 4
        sleep "$FLOW_POLL_SEC"
    done
}
flow_wait_reason() {   # turns the code of flow_wait_immich into a reason
    case "$1" in
        1) flow_err NO_PROGRESS "Immich chưa trả lời và $((FLOW_STALL_SEC / 60)) phút qua không có tiến triển." "Immich does not answer and showed no progress for $((FLOW_STALL_SEC / 60)) minutes." ;;
        2) flow_err CRASHING "Immich khởi động rồi lại dừng." "Immich starts and then stops again." ;;
        3) flow_err DOCKER_DOWN "Docker không trả lời." "Docker does not answer." ;;
        *) flow_err STILL_WORKING "Immich vẫn đang làm việc sau $((FLOW_WAIT_MAX / 3600)) giờ. Công cụ thôi theo dõi, Immich vẫn chạy tiếp." "Immich is still working after $((FLOW_WAIT_MAX / 3600)) hours. The tool stopped watching; Immich keeps running." ;;
    esac
}

# =============================================================================
#  immich.update
# =============================================================================
# "verify" when this very update was started earlier and only its result is
# still open: then nothing may be recreated, a running migration would be cut.
flow_update_mode() {
    if [ "$(state_get UPDATE_IN_PROGRESS)" = 1 ] && [ -n "$1" ] && [ "$(state_get UPDATE_TARGET_VERSION)" = "$1" ] \
       && [ "$(state_get UPDATE_STAGE)" != prepared ] && [ "$(get_running_version "$APP_DIR" 2>/dev/null)" = "$1" ]; then
        printf verify
    else
        printf full
    fi
}

FU_CURRENT=""; FU_UNDO=false; FU_SAVED=""
# Read-only. Everything that can be known before the backup is checked here, so
# that the plan refuses early instead of the run failing late.
flow_update_check() {   # flow_update_check <target> <mode>
    local target="$1" mode="$2" cur rel uuid cmaj tmaj
    FU_CURRENT=""; FU_UNDO=false
    [ -n "$target" ] || { flow_err MISSING_VERSION "Chưa chọn phiên bản." "No version was chosen."; return 1; }
    is_stable_immich_version "$target" || { flow_err BAD_VERSION "Phiên bản phải có dạng v3.4.3." "The version must look like v3.4.3."; return 1; }
    [ -f "$APP_DIR/.env" ] || { flow_err NOT_INSTALLED "Chưa cài Immich." "Immich is not installed."; return 1; }
    restore_interrupted && { flow_err RESTORE_INTERRUPTED "Lần khôi phục trước bị ngắt giữa chừng. Hãy mở terminal, chạy sudo izz-immich rồi chọn Sửa lỗi." "A previous restore was interrupted. Open a terminal, run sudo izz-immich and choose Repair."; return 1; }
    timeout 20 docker info >/dev/null 2>&1 || { flow_err DOCKER_DOWN "Docker không chạy." "Docker is not running."; return 1; }

    cur=$(get_running_version "$APP_DIR" 2>/dev/null) || cur=""
    is_exact_immich_version "$cur" || { flow_err VERSION_UNKNOWN "Không đọc được phiên bản Immich đang chạy nên không cập nhật." "The running Immich version could not be read, so there is no update."; return 1; }
    FU_CURRENT="$cur"
    if [ "$mode" = verify ]; then
        FU_CURRENT=$(state_get UPDATE_FROM_VERSION); FU_CURRENT="${FU_CURRENT:-unknown}"
        return 0
    fi

    if [ "$(state_get UPDATE_IN_PROGRESS)" = 1 ]; then
        # Stage "prepared" is written before the new version may start. If the
        # old version is still the one running, nothing was started.
        if [ "$(state_get UPDATE_STAGE)" = prepared ] && [ "$(state_get UPDATE_FROM_VERSION)" = "$cur" ]; then
            FU_UNDO=true
        else
            flow_err UPDATE_UNVERIFIED "Lần cập nhật trước chưa được xác minh. Hãy chạy Sửa lỗi trước." "The previous update is not verified yet. Run Repair first."; return 1
        fi
    fi

    tmaj=$(immich_major "$target"); cmaj=$(immich_major "$cur")
    if [ "$tmaj" -gt "$IMMICH_MAX_MAJOR" ] || [ "$cmaj" -gt "$IMMICH_MAX_MAJOR" ]; then
        flow_err MAJOR_NOT_SUPPORTED "Bản izz-immich này mới được thử tới Immich v${IMMICH_MAX_MAJOR}. Hãy cập nhật izz-immich trước." "This izz-immich release has only been tested up to Immich v${IMMICH_MAX_MAJOR}. Update izz-immich first."; return 1
    fi
    rel=$(version_target_relation "$cur" "$target")
    case "$rel" in
        newer) ;;
        same)  flow_err ALREADY_CURRENT "Immich đã là $target." "Immich is already at $target."; return 1 ;;
        older) flow_err DOWNGRADE_REFUSED "$target cũ hơn bản đang chạy ($cur). Immich không hỗ trợ hạ phiên bản." "$target is older than the running version ($cur). Immich does not support downgrades."; return 1 ;;
        *)     flow_err VERSION_UNKNOWN "Không so sánh được phiên bản." "The versions could not be compared."; return 1 ;;
    esac

    if ! immich_service_state "$APP_DIR" || ! immich_http_ok "http://127.0.0.1:$(get_current_port "$APP_DIR")" 5; then
        flow_err NOT_HEALTHY "Immich đang có lỗi. Hãy sửa lỗi trước, rồi cập nhật." "Immich has a problem. Repair it first, then update."; return 1
    fi
    flow_data_mounts_ok || return 1

    uuid=$(state_get BACKUP_UUID)
    if [ ! -x "$FLOW_BK_SCRIPT" ] || [ -z "$uuid" ]; then
        flow_err BACKUP_REQUIRED "Chưa bật sao lưu. Cập nhật cần một bản sao lưu mới ngay trước đó." "Backup is not set up. An update needs a fresh backup right before it."; return 1
    fi
    [ "$(findmnt -no UUID "$BACKUP_MOUNT" 2>/dev/null)" = "$uuid" ] \
        || { flow_err BACKUP_DISK_OFFLINE "Ổ sao lưu chưa được gắn." "The backup disk is not mounted."; return 1; }

    # Running out of space in the middle of a migration damages more than a
    # refused update does.
    flow_need_space "$(env_get DB_DATA_LOCATION "$APP_DIR/.env" | sed "s#^\./#$APP_DIR/#")" 5 "ổ chứa database" "the database disk" || return 1
    flow_need_space "$(flow_docker_root)" 5 "ổ chứa Docker" "the Docker disk" || return 1

    immich_release_exists "$target" \
        || { flow_err RELEASE_NOT_FOUND "Không xác minh được bản $target trên GitHub. Hãy kiểm tra mạng và số phiên bản." "Release $target could not be verified on GitHub. Check the network and the version."; return 1; }
}
flow_docker_root() {
    local r; r=$(docker info --format '{{.DockerRootDir}}' 2>/dev/null) || r=""
    [[ "$r" == /* ]] && printf '%s' "$r" || printf '/var/lib/docker'
}

api_plan_immich_update() {
    local target="${API_ARG[version]:-}" mode n
    mode=$(flow_update_mode "$target")
    flow_args_only version && flow_update_check "$target" "$mode" || { api_refuse "$FLOW_CODE" "$FLOW_VI" "$FLOW_EN"; return 1; }
    if [ "$mode" = verify ]; then
        flow_change "Kiểm tra lại lần cập nhật lên $target. Không tải hay khởi động lại gì." "Check the update to $target again. Nothing is downloaded or restarted."
        api_plan_json immich.update "Xác minh bản cập nhật $target" "Verify the update to $target" "$(flow_list "${FLOW_CHANGES[@]}")" "[]" 5
        return 0
    fi
    if v4_is_move "$FU_CURRENT" "$target"; then v4_api_plan "$target"; return; fi
    flow_change "Sao lưu đầy đủ một lần trước khi làm. Sao lưu lỗi thì dừng, không cập nhật." "Make one complete backup first. If the backup fails, the update does not start."
    flow_change "Tải Immich $target." "Download Immich $target."
    flow_change "Chuyển Immich từ $FU_CURRENT lên $target. Immich tạm ngừng trong lúc này." "Update Immich from $FU_CURRENT to $target. Immich is unavailable in the meantime."
    flow_warn "Database có thể được nâng cấp một chiều. Muốn quay lại bản cũ thì phải khôi phục bản sao lưu." "The database upgrade cannot be undone. Going back means restoring the backup."
    flow_warn "Hãy cập nhật ứng dụng Immich trên điện thoại trước." "Update the Immich app on your phones first."
    [ "$(immich_major "$target")" != "$(immich_major "$FU_CURRENT")" ] \
        && flow_warn "Đây là thế hệ mới của Immich. Hãy đọc những thay đổi trước: ${IMMICH_UPSTREAM_REPO}/releases/tag/${target}" "This is a new generation of Immich. Read the changes first: ${IMMICH_UPSTREAM_REPO}/releases/tag/${target}"
    [ "$(version_target_relation "$target" "$IMMICH_SECURITY_FLOOR")" = newer ] \
        && flow_warn "$target vẫn thiếu bản vá bảo mật nghiêm trọng, có từ $IMMICH_SECURITY_FLOOR." "$target still lacks a critical security fix, available from $IMMICH_SECURITY_FLOOR."
    n=$(flow_assets)
    if [ -n "$n" ] && [ "$n" -gt 100000 ]; then
        flow_warn "Thư viện lớn ($n ảnh): nâng cấp database có thể mất nhiều giờ. Đừng tắt máy." "Large library ($n items): the database upgrade can take hours. Do not turn the machine off."
    fi
    api_plan_json immich.update "Cập nhật Immich lên $target" "Update Immich to $target" "$(flow_list "${FLOW_CHANGES[@]}")" "$(flow_list "${FLOW_WARNINGS[@]}")" 20
}

api_run_immich_update() {
    local target="${API_ARG[version]:-}" mode rc
    mode=$(flow_update_mode "$target")
    if [ "$mode" != verify ] && [ "$IMMICH_MAX_MAJOR" -ge 4 ] && v4_is_move "$(get_running_version "$APP_DIR" 2>/dev/null)" "$target"; then v4_api_run "$target"; return; fi
    if [ "$mode" = verify ]; then
        ev_steps check "Kiểm tra trước" "Check first" "Đúng lần cập nhật đang dở" "It is the update that is still pending" \
                 verify "Đợi Immich và đo lại" "Wait for Immich and measure again" "Trả lời, đúng phiên bản, đủ ảnh" "It answers, right version, all photos"
    else
        ev_steps check  "Kiểm tra trước" "Check first" "Immich khoẻ, ổ sao lưu đã gắn, đủ chỗ trống" "Immich healthy, backup disk mounted, enough space" \
                 backup "Sao lưu mới" "Fresh backup" "Bộ sao lưu đủ database, ảnh, cấu hình" "The set has database, photos and configuration" \
                 pull   "Tải bản mới" "Download the new version" "Phiên bản bên trong đúng là $target" "The version inside is really $target" \
                 start  "Khởi động bản mới" "Start the new version" "Docker nhận lệnh khởi động" "Docker accepted the start" \
                 verify "Đợi nâng cấp database và đo lại" "Wait for the database upgrade and measure again" "Trả lời, đúng phiên bản, đủ ảnh" "It answers, right version, all photos"
    fi

    flow_begin check
    if ! { flow_args_only version && flow_update_check "$target" "$mode" && flow_lock_free; }; then
        flow_stop failed "Chưa cập nhật được" "The update did not start" "Chưa thay đổi gì." "Nothing was changed."; return 1
    fi
    flow_done
    [ "$mode" = verify ] && { api_locked flow_update_verify "$FU_CURRENT" "$target" "$(state_get UPDATE_BACKUP_SET)"; return $?; }

    # The backup job takes the operation lock itself, so it runs before ours.
    # Version and backup set are checked again once we hold the lock.
    flow_begin backup
    flow_tick_start "${BACKUP_MOUNT}/backup.log"
    update_preupgrade_backup "$FU_CURRENT"; rc=$?
    flow_tick_stop
    if [ "$rc" -ne 0 ] || [ -z "$UPDATE_BACKUP_SET" ]; then
        flow_err BACKUP_FAILED "Không tạo được một bản sao lưu đầy đủ." "A complete backup could not be made."
        flow_stop failed "Dừng trước khi cập nhật" "Stopped before the update" "Immich vẫn chạy bản $FU_CURRENT, chưa thay đổi gì." "Immich still runs $FU_CURRENT, nothing was changed."; return 1
    fi
    ev_log "$UPDATE_BACKUP_SET"
    flow_done
    api_locked flow_update_apply "$FU_CURRENT" "$target" "$UPDATE_BACKUP_SET"
}

flow_update_clear_marker() {
    state_write_pairs UPDATE_IN_PROGRESS "" UPDATE_STAGE "" UPDATE_FROM_VERSION "" \
                      UPDATE_TARGET_VERSION "" UPDATE_BACKUP_SET "" UPDATE_ASSETS ""
}

# Before the first start of the new version everything can be put back exactly.
flow_update_revert() {
    if [ -n "$FU_SAVED" ] && [ -f "$FU_SAVED/.env" ] && flow_put_file "$FU_SAVED/.env" "$APP_DIR/.env" && flow_update_clear_marker; then
        return 0
    fi
    FLOW_VI="$FLOW_VI Chưa trả lại được cấu hình cũ; bản sao nằm ở $FU_SAVED."
    FLOW_EN="$FLOW_EN The old configuration could not be put back; a copy is in $FU_SAVED."
    return 1
}

flow_update_apply() {   # flow_update_apply <current> <target> <backup set>   (holds the operation lock)
    local current="$1" target="$2" set="$3" rc got assets old
    local t_vi="Dừng trước khi cập nhật" t_en="Stopped before the update"
    local s_vi="Immich vẫn chạy bản $current, chưa thay đổi gì." s_en="Immich still runs $current, nothing was changed."

    flow_begin pull
    old=$(get_running_version "$APP_DIR" 2>/dev/null) || old=""
    if [ "$old" != "$current" ]; then
        flow_err VERSION_CHANGED "Phiên bản đang chạy vừa thay đổi ($current, nay là ${old:-không rõ})." "The running version just changed ($current, now ${old:-unknown})."
        flow_stop failed "$t_vi" "$t_en" "Hãy thử lại." "Try again."; return 1
    fi
    if restore_interrupted; then
        flow_err RESTORE_INTERRUPTED "Lần khôi phục trước bị ngắt giữa chừng." "A previous restore was interrupted."
        flow_stop failed "$t_vi" "$t_en" "$s_vi" "$s_en"; return 1
    fi
    if ! update_backup_set_valid "$set" "$current"; then
        flow_err BACKUP_FAILED "Bộ sao lưu vừa tạo không còn đọc được đầy đủ." "The new backup set can no longer be read completely."
        flow_stop failed "$t_vi" "$t_en" "$s_vi" "$s_en"; return 1
    fi
    flow_data_mounts_ok || { flow_stop failed "$t_vi" "$t_en" "$s_vi" "$s_en"; return 1; }
    if [ "$FU_UNDO" = true ]; then
        # An earlier run stopped after pinning the new version and before
        # starting it: return to the version that is really running.
        if ! { env_set IMMICH_VERSION "$current" "$APP_DIR/.env" && flow_update_clear_marker; }; then
            flow_err STATE_WRITE "Không dọn được dấu của lần cập nhật dở trước." "The marker of the earlier unfinished update could not be cleared."
            flow_stop failed "$t_vi" "$t_en" "$s_vi" "$s_en"; return 1
        fi
    fi
    if ! (cd "$APP_DIR" && IMMICH_VERSION="$target" docker compose config >/dev/null 2>&1); then
        flow_err COMPOSE_INVALID "File docker-compose.yml không dùng được với $target." "docker-compose.yml does not work with $target."
        flow_stop failed "$t_vi" "$t_en" "$s_vi" "$s_en"; return 1
    fi
    flow_tick_start "$WORK_DIR/pull.log" pull
    IMMICH_VERSION="$target" pull_guarded "$APP_DIR"; rc=$?
    flow_tick_stop
    if [ "$rc" -ne 0 ]; then
        flow_err PULL_FAILED "Tải bản mới không xong." "The new version could not be downloaded."
        flow_stop failed "$t_vi" "$t_en" "$s_vi" "$s_en"; return 1
    fi
    got=$(flow_image_version "$APP_DIR" "$target") || got=""
    if [ "$got" != "$target" ]; then
        flow_err IMAGE_MISMATCH "Bản sẽ chạy là ${got:-không rõ}, không phải $target. Có thể docker-compose.yml đã được sửa để dùng một bản cố định." "The version that would run is ${got:-unknown}, not $target. docker-compose.yml may have been edited to use a fixed version."
        flow_stop failed "$t_vi" "$t_en" "$s_vi" "$s_en"; return 1
    fi
    flow_done

    flow_begin start
    if ! refuse_unsafe_db_start "$APP_DIR"; then
        flow_err DB_NOT_SAFE "Database không ở đúng chỗ. Khởi động lúc này có thể tạo ra một database trống." "The database is not in place. Starting now could create an empty database."
        flow_stop failed "$t_vi" "$t_en" "$s_vi" "$s_en"; return 1
    fi
    assets=$(flow_assets)
    FU_SAVED="${STATE_DIR}/config-backups/$(date +%Y%m%d-%H%M%S)-update"
    if ! { mkdir -p "$FU_SAVED" && cp -p "$APP_DIR/.env" "$APP_DIR/docker-compose.yml" "$FU_SAVED/" && cmp -s "$APP_DIR/.env" "$FU_SAVED/.env"; }; then
        flow_err STATE_WRITE "Không lưu được bản sao cấu hình." "The configuration could not be saved."
        flow_stop failed "$t_vi" "$t_en" "$s_vi" "$s_en"; return 1
    fi
    # Marker first, pin second, stage last: whatever moment the power goes, the
    # next run can tell whether the new version may have touched the database.
    if ! { state_write_pairs UPDATE_IN_PROGRESS 1 UPDATE_STAGE prepared UPDATE_FROM_VERSION "$current" \
                             UPDATE_TARGET_VERSION "$target" UPDATE_BACKUP_SET "$set" UPDATE_ASSETS "$assets" \
           && env_set IMMICH_VERSION "$target" "$APP_DIR/.env" \
           && state_set UPDATE_STAGE starting; }; then
        flow_err STATE_WRITE "Không ghi được trạng thái cập nhật. Ổ hệ thống có thể đã đầy." "The update state could not be written. The system disk may be full."
        if flow_update_revert; then flow_stop failed "$t_vi" "$t_en" "$s_vi" "$s_en"
        else flow_stop failed "$t_vi" "$t_en" "Immich vẫn chạy bản $current." "Immich still runs $current."; fi
        return 1
    fi

    ev_no_return start
    (cd "$APP_DIR" && docker compose up -d) >>"$LOG_FILE" 2>&1; rc=$?
    firewall_sync_after_compose || flow_note "Tường lửa chưa nhận mạng Docker mới." "The firewall has not picked up the new Docker network."
    if [ "$rc" -ne 0 ]; then
        state_set UPDATE_STAGE verify_failed || log "could not record stage verify_failed"
        flow_err START_FAILED "Docker báo lỗi khi khởi động $target." "Docker reported an error while starting $target."
        flow_update_failed "$current" "$target" "$set"; return 1
    fi
    flow_done
    flow_update_verify "$current" "$target" "$set"
}

flow_update_failed() {   # after the point of no return: say what must NOT be done
    flow_stop verify_failed "Chưa xác minh được bản $2" "The update to $2 is not verified" \
        "Ảnh gốc không bị đụng tới. Đừng đổi về $1: database có thể đã được nâng cấp. Hãy chạy Sửa lỗi. Nếu cần quay lại, khôi phục bộ sao lưu $(basename "${3:-?}") trong terminal." \
        "The original photos were not touched. Do not switch back to $1: the database may already be upgraded. Run Repair. To go back, restore the backup set $(basename "${3:-?}") in the terminal."
}

flow_update_verify() {   # flow_update_verify <from> <target> <backup set>
    local from="$1" target="$2" set="$3" rc actual before after
    flow_begin verify
    state_set UPDATE_STAGE verifying || log "could not record stage verifying"
    before=$(state_get UPDATE_ASSETS)
    flow_wait_immich "$APP_DIR" "$(get_current_port "$APP_DIR")"; rc=$?
    if [ "$rc" -eq 0 ]; then
        actual=$(get_running_version "$APP_DIR" 2>/dev/null) || actual=""
        after=$(flow_assets)
        ev_measure "Phiên bản Immich" "Immich version" "$from" "${actual:-?}"
        ev_measure "Số ảnh và video" "Photos and videos" "${before:-?}" "${after:-?}"
        if [ "$actual" != "$target" ]; then
            rc=1; flow_err VERSION_MISMATCH "Bản đang chạy là ${actual:-không rõ}, không phải $target." "The running version is ${actual:-unknown}, not $target."
        elif [ -n "$before" ] && [ -z "$after" ]; then
            rc=1; flow_err ASSETS_UNKNOWN "Không đếm được số ảnh sau khi cập nhật." "The photos could not be counted after the update."
        elif [ -n "$before" ] && [ "$after" -lt "$before" ]; then
            rc=1; flow_err ASSETS_LOST "Số ảnh giảm từ $before xuống $after." "The number of photos fell from $before to $after."
        fi
    else
        flow_wait_reason "$rc"
    fi
    if [ "$rc" -ne 0 ]; then
        state_set UPDATE_STAGE verify_failed || log "could not record stage verify_failed"
        flow_update_failed "$from" "$target" "$set"; return 1
    fi
    if ! { update_finish_state "$from" "$target" "$set" && state_set UPDATE_ASSETS "" && [ -z "$(state_get UPDATE_IN_PROGRESS)" ]; }; then
        flow_err STATE_WRITE "Immich đã chạy đúng $target nhưng không ghi được là đã xong. Ổ hệ thống có thể đã đầy." "Immich runs $target, but completion could not be recorded. The system disk may be full."
        flow_stop verify_failed "Đã cập nhật, chưa ghi được trạng thái" "Updated, but the state was not saved"; return 1
    fi
    [ -n "$before" ] || flow_note "Không so được số ảnh vì trước đó không đếm được." "The photo count could not be compared because it was unknown before."
    flow_done
    ev_result succeeded "Immich đã lên $target" "Immich is now $target" \
        "Đã đo lại: Immich trả lời, đúng phiên bản${after:+, có $after ảnh và video}. Bản sao lưu trước khi cập nhật: $(basename "$set").${FLOW_NOTES_VI}" \
        "Measured again: Immich answers, the version is right${after:+, $after photos and videos}. Backup from before the update: $(basename "$set").${FLOW_NOTES_EN}"
}

# =============================================================================
#  Disks: found by UUID, never by a path from outside
# =============================================================================
FD_PATH=""; FD_FSTYPE=""; FD_SIZE=""; FD_LABEL=""; FD_DISKS=""
# flow_disk_check <uuid>: the disk exists once, has a usable filesystem and is
# not the system disk. A disk whose place cannot be determined is refused.
flow_disk_check() {
    local uuid="$1" out line p t sys d n=0
    FD_PATH=""; FD_FSTYPE=""; FD_SIZE=""; FD_LABEL=""; FD_DISKS=""
    [[ "$uuid" =~ ^[A-Za-z0-9-]{4,64}$ ]] || { flow_err BAD_ARGUMENT "Mã ổ đĩa không hợp lệ." "The disk ID is not valid."; return 1; }
    out=$(lsblk -P -o PATH,SIZE,FSTYPE,UUID,TYPE,LABEL 2>/dev/null) || { flow_err DISK_UNKNOWN "Không đọc được danh sách ổ đĩa." "The list of disks could not be read."; return 1; }
    while IFS= read -r line; do
        [ "$(lsblk_field "$line" UUID)" = "$uuid" ] || continue
        p=$(lsblk_field "$line" PATH); t=$(lsblk_field "$line" TYPE)
        case "$t" in part|disk|lvm|raid1|raid5|raid6|raid10) ;; *) continue ;; esac
        [ "$p" = "$FD_PATH" ] && continue        # RAID: listed once per member
        n=$((n + 1)); FD_PATH="$p"
        FD_FSTYPE=$(lsblk_field "$line" FSTYPE); FD_SIZE=$(lsblk_field "$line" SIZE); FD_LABEL=$(lsblk_field "$line" LABEL)
    done <<< "$out"
    [ "$n" -gt 0 ] || { flow_err DISK_NOT_FOUND "Không thấy ổ đã chọn. Hãy kiểm tra dây cắm rồi thử lại." "The chosen disk was not found. Check the cable and try again."; return 1; }
    case "$FD_FSTYPE" in ext4|xfs|btrfs) ;; *) flow_err DISK_FORMAT "Ổ này có định dạng ${FD_FSTYPE:-không rõ}. Cần ext4, xfs hoặc btrfs. Công cụ không tự định dạng ổ." "This disk is formatted as ${FD_FSTYPE:-unknown}. It must be ext4, xfs or btrfs. The tool never formats a disk."; return 1 ;; esac
    # A cloned disk carries the same UUID: mounting by UUID would then pick one
    # of the two at random. (btrfs over several disks shares one on purpose.)
    if [ "$n" -gt 1 ] && [ "$FD_FSTYPE" != btrfs ]; then
        flow_err DISK_AMBIGUOUS "Có $n ổ mang cùng một mã, có thể do nhân bản ổ. Hãy rút bớt một ổ." "$n disks have the same ID, perhaps because one was cloned. Unplug one of them."; return 1
    fi
    FD_DISKS=$(parent_disks "$FD_PATH"); sys=$(system_disks)
    if [ -z "$FD_DISKS" ] || [ -z "$sys" ]; then
        flow_err DISK_UNKNOWN "Không xác định được ổ nào đang chứa hệ thống nên không dám dùng ổ này." "It is not clear which disk holds the system, so this disk is not used."; return 1
    fi
    for d in $FD_DISKS; do
        grep -qx "$d" <<< "$sys" && { flow_err DISK_IS_SYSTEM "Ổ này đang chứa hệ điều hành." "This disk holds the operating system."; return 1; }
    done
    return 0
}
flow_disk_text() { printf '%s (%s, %s)' "${FD_LABEL:-$(basename "$FD_PATH")}" "$FD_SIZE" "$FD_FSTYPE"; }

# Replace a file as a whole: a power cut leaves the old or the new one.
flow_put_file() {   # flow_put_file <source> <existing destination>
    local tmp
    [ -f "$2" ] || return 1
    tmp=$(mktemp "$2.XXXXXX") || return 1
    if ! { cat "$1" > "$tmp" && chown --reference="$2" "$tmp" && chmod --reference="$2" "$tmp" && sync -f "$tmp" && mv -f "$tmp" "$2"; }; then
        rm -f "$tmp"; return 1
    fi
    cmp -s "$1" "$2"
}

# Active fstab lines for one mountpoint ("only") or all other lines ("rest").
flow_fstab_lines() {   # flow_fstab_lines <only|rest> <file> <mountpoint>
    awk -v want="$1" -v mp="$3" '
        { t = $2; if (t != "/") sub(/\/+$/, "", t); hit = ($0 !~ /^[[:space:]]*#/ && t == mp) }
        want == "only" ? hit : !hit { print }' "$2"
}

# The versions before 4.0 wrote the line of the backup disk without nosuid,nodev.
# Only that very line is changed, recognised by every one of its fields; a line
# that somebody edited is theirs. It counts from the next time the disk is mounted.
flow_fstab_harden() {
    local new="$WORK_DIR/fstab.harden" snap before after
    [ -f "$FLOW_FSTAB" ] && [ ! -L "$FLOW_FSTAB" ] || return 0
    awk -v mp="$BACKUP_MOUNT" -v u="$(state_get BACKUP_UUID)" '
        NF == 6 && $1 ~ /^UUID=/ && (u == "" || $1 == "UUID=" u) && $2 == mp && $3 ~ /^(ext4|xfs|btrfs)$/ \
            && $4 == "defaults,nofail,x-systemd.device-timeout=10s" && $5 == "0" && $6 == "2" { sub(/defaults,nofail,/, "defaults,nofail,nosuid,nodev,") }
        { print }' "$FLOW_FSTAB" > "$new" || return 1
    cmp -s "$FLOW_FSTAB" "$new" && return 0
    # An fstab may have had complaints before; ours must not add one.
    before=$(flow_fstab_errors "$FLOW_FSTAB") && after=$(flow_fstab_errors "$new") && [ "$after" -le "$before" ] \
        || { log "fstab: nosuid,nodev not added, the new file could not be verified"; return 1; }
    snap="${STATE_DIR}/fstab.bak-$(date +%s)-$$"
    cp -p "$FLOW_FSTAB" "$snap" && cmp -s "$FLOW_FSTAB" "$snap" || { log "fstab: no copy could be saved, nothing changed"; return 1; }
    if flow_put_file "$new" "$FLOW_FSTAB" && after=$(flow_fstab_errors "$FLOW_FSTAB") && [ "$after" -le "$before" ] && systemctl daemon-reload >>"$LOG_FILE" 2>&1; then
        log "fstab: nosuid,nodev added to the line of the backup disk; the old file is $snap"; return 0
    fi
    if flow_put_file "$snap" "$FLOW_FSTAB"; then log "fstab: change undone"
    else say_bad "$(t "Không trả lại được $FLOW_FSTAB. Bản cũ ở $snap" "$FLOW_FSTAB could not be put back. The old file is $snap")"; fi
    systemctl daemon-reload >>"$LOG_FILE" 2>&1
    return 1
}
flow_fstab_errors() {   # number of errors that findmnt sees; 1 = could not check
    local out
    out=$(LC_ALL=C timeout 30 findmnt --verify --tab-file "$1" 2>&1)
    grep -oE '^(Success, no errors|0 parse errors, [0-9]+ errors?|[0-9]+ parse errors?, [0-9]+ errors?)' <<< "$out" | tail -1 \
        | awk '/^Success/{print 0; ok=1} /parse/{print $1 + $4; ok=1} END{exit !ok}'
}

FM_MP=""; FM_SNAP=""; FM_CHANGED=false; FM_MOUNTED=false; FM_PREV=""; FM_MADE=false
# Mount a disk permanently, as a transaction. Everything already in fstab stays
# byte for byte; a failure at any point puts the machine back as it was.
flow_mount_disk() {   # flow_mount_disk <uuid> <mountpoint> <fstype> <options> <our previous uuid or ""> <data|backup>
    local uuid="$1" mp="$2" fstype="$3" opts="$4" prev="$5" kind="$6" cur src line new="$WORK_DIR/fstab.new"
    FM_MP="$mp"; FM_SNAP=""; FM_CHANGED=false; FM_MOUNTED=false; FM_PREV=""; FM_MADE=false
    [ -f "$FLOW_FSTAB" ] || { flow_err FSTAB "Không đọc được $FLOW_FSTAB." "$FLOW_FSTAB could not be read."; return 1; }

    src=$(flow_fstab_lines only "$FLOW_FSTAB" "$mp" | awk '{print $1}')
    if [ -n "$src" ] && [ "$src" != "UUID=$uuid" ] && { [ -z "$prev" ] || [ "$src" != "UUID=$prev" ]; }; then
        flow_err MOUNTPOINT_IN_USE "$mp đã được dành cho ổ khác trong $FLOW_FSTAB." "$mp is already assigned to another disk in $FLOW_FSTAB."; return 1
    fi
    if mountpoint -q "$mp" 2>/dev/null; then
        cur=$(findmnt -no UUID -M "$mp" 2>/dev/null) || cur=""
        if [ "$cur" = "$uuid" ]; then :
        elif [ -n "$prev" ] && [ "$cur" = "$prev" ]; then
            if ! umount "$mp" >>"$LOG_FILE" 2>&1 || mountpoint -q "$mp"; then
                flow_err UNMOUNT_FAILED "Không tháo được ổ đang dùng ở $mp." "The disk in use at $mp could not be unmounted."; return 1
            fi
            FM_PREV="$prev"
        else
            flow_err MOUNTPOINT_IN_USE "$mp đang gắn một ổ khác." "Another disk is mounted at $mp."; return 1
        fi
    fi

    FM_SNAP="${STATE_DIR}/fstab.bak-$(date +%s)-$$"
    if ! { cp -p "$FLOW_FSTAB" "$FM_SNAP" && cmp -s "$FLOW_FSTAB" "$FM_SNAP"; }; then
        flow_err STATE_WRITE "Không lưu được bản sao $FLOW_FSTAB." "$FLOW_FSTAB could not be saved."; flow_mount_undo; return 1
    fi
    if ! mountpoint -q "$mp"; then
        if [ ! -d "$mp" ]; then mkdir -p "$mp" || { flow_err MKDIR "Không tạo được $mp." "$mp could not be created."; flow_mount_undo; return 1; }; FM_MADE=true; fi
        if [ "$kind" = data ]; then
            # Files here would disappear under the mount.
            if [ -n "$(ls -A "$mp" 2>/dev/null)" ]; then
                flow_err MOUNTPOINT_NOT_EMPTY "Thư mục $mp trên ổ hệ thống đang có dữ liệu. Hãy xem và chuyển đi trước." "The folder $mp on the system disk contains data. Look at it and move it first."; flow_mount_undo; return 1
            fi
            # Docker creates missing folders. With the disk absent it would make
            # an empty library on the system disk; an immutable mountpoint makes
            # that start fail instead. Mounting over it still works.
            chattr +i "$mp" >>"$LOG_FILE" 2>&1
            [[ "$(lsattr -d "$mp" 2>/dev/null | awk '{print $1}')" == *i* ]] || log "mountpoint $mp could not be made immutable"
        fi
    fi

    line="UUID=$uuid $mp $fstype $opts 0 2"
    if [ "$(flow_fstab_lines only "$FLOW_FSTAB" "$mp")" != "$line" ]; then
        { flow_fstab_lines rest "$FM_SNAP" "$mp"; printf '%s\n' "$line"; } > "$new"
        FM_CHANGED=true
        if ! flow_put_file "$new" "$FLOW_FSTAB" \
           || [ "$(flow_fstab_lines only "$FLOW_FSTAB" "$mp")" != "$line" ] \
           || ! cmp -s <(flow_fstab_lines rest "$FM_SNAP" "$mp") <(flow_fstab_lines rest "$FLOW_FSTAB" "$mp"); then
            flow_err FSTAB "Không ghi được $FLOW_FSTAB." "$FLOW_FSTAB could not be written."; flow_mount_undo; return 1
        fi
    fi
    systemctl daemon-reload >>"$LOG_FILE" 2>&1 || { flow_err SYSTEMD "systemd không đọc lại được cấu hình." "systemd could not reload its configuration."; flow_mount_undo; return 1; }
    if ! mountpoint -q "$mp"; then
        FM_MOUNTED=true
        timeout 90 mount -o nosuid,nodev -T "$FLOW_FSTAB" "$mp" >>"$LOG_FILE" 2>&1 || log "mount $mp reported an error"
    fi
    flow_mount_ok "$uuid" "$mp" || { flow_mount_undo; return 1; }
}

# The right disk, writable, proven by a file that was written and read back.
flow_mount_ok() {   # flow_mount_ok <uuid> <mountpoint>
    local t="" got=""
    [ "$(findmnt -no UUID -M "$2" 2>/dev/null)" = "$1" ] \
        || { flow_err MOUNT_FAILED "Không gắn được ổ vào $2." "The disk could not be mounted at $2."; return 1; }
    t=$(mktemp "$2/.izz-write-test.XXXXXX" 2>/dev/null) && printf 'izz' > "$t" && sync -f "$t" 2>/dev/null && got=$(cat "$t")
    [ -n "$t" ] && rm -f "$t"
    [ "$got" = izz ] || { flow_err DISK_READONLY "Đã gắn ổ nhưng không ghi được. Ổ có thể bị khoá hoặc có lỗi." "The disk is mounted but cannot be written to. It may be locked or faulty."; return 1; }
}

# Keeps the reason of the failure and adds whether everything was put back.
flow_mount_undo() {
    local bad=0
    if [ "$FM_MOUNTED" = true ] && mountpoint -q "$FM_MP"; then
        umount "$FM_MP" >>"$LOG_FILE" 2>&1; mountpoint -q "$FM_MP" && bad=1
    fi
    if [ "$FM_CHANGED" = true ]; then
        flow_put_file "$FM_SNAP" "$FLOW_FSTAB" || bad=1
        systemctl daemon-reload >>"$LOG_FILE" 2>&1 || bad=1
    fi
    if [ -n "$FM_PREV" ]; then
        timeout 90 mount -o nosuid,nodev -T "$FLOW_FSTAB" "$FM_MP" >>"$LOG_FILE" 2>&1
        [ "$(findmnt -no UUID -M "$FM_MP" 2>/dev/null)" = "$FM_PREV" ] || bad=1
    fi
    if [ "$FM_MADE" = true ] && ! mountpoint -q "$FM_MP"; then
        chattr -i "$FM_MP" >>"$LOG_FILE" 2>&1
        rmdir "$FM_MP" >>"$LOG_FILE" 2>&1 || log "left behind: empty folder $FM_MP"     # rmdir only removes an empty folder
    fi
    FM_MOUNTED=false; FM_CHANGED=false; FM_PREV=""; FM_MADE=false
    if [ "$bad" = 0 ]; then
        FLOW_VI="$FLOW_VI Đã trả máy về như trước."; FLOW_EN="$FLOW_EN The machine was put back as it was."
    else
        FLOW_VI="$FLOW_VI CHƯA trả lại được hết như trước. Bản cũ của $FLOW_FSTAB ở $FM_SNAP."
        FLOW_EN="$FLOW_EN NOT everything could be put back. The old $FLOW_FSTAB is at $FM_SNAP."
    fi
    return "$bad"
}

# =============================================================================
#  backup.setup
# =============================================================================
flow_backup_check() {   # flow_backup_check <uuid>
    local d data
    [ -f "$APP_DIR/.env" ] || { flow_err NOT_INSTALLED "Chưa cài Immich." "Immich is not installed."; return 1; }
    [ -n "$1" ] || { flow_err MISSING_DISK "Chưa chọn ổ sao lưu." "No backup disk was chosen."; return 1; }
    flow_disk_check "$1" || return 1
    flow_data_mounts_ok || return 1
    data=$(data_disks)
    [ -n "$data" ] || { flow_err DISK_UNKNOWN "Không xác định được ổ nào đang chứa ảnh nên không dám chọn ổ sao lưu." "It is not clear which disk holds the photos, so no backup disk is chosen."; return 1; }
    for d in $FD_DISKS; do
        grep -qx "$d" <<< "$data" && { flow_err DISK_HAS_DATA "Ổ này đang chứa ảnh hoặc database. Ổ hỏng thì mất cả bản gốc lẫn bản sao." "This disk holds the photos or the database. If it fails, you lose both the original and the copy."; return 1; }
    done
    return 0
}

# Sets of another installation must not be mixed with ours: after a few nights
# the retention rule would remove the old ones, perhaps the only copy left.
flow_backup_foreign() {   # 0 = foreign sets are present
    local s any=false pw
    pw=$(env_get DB_PASSWORD "$APP_DIR/.env") || pw=""
    for s in "$BACKUP_MOUNT"/sets/*/; do
        [ -d "$s" ] || continue
        any=true
        [ -n "$pw" ] && [ "$(env_get DB_PASSWORD "$s/config/.env")" = "$pw" ] && return 1
    done
    [ "$any" = true ]
}

flow_backup_files() { printf '%s\n' "$FLOW_BK_SCRIPT" "$FLOW_UNIT_DIR/izz-immich-backup.service" "$FLOW_UNIT_DIR/izz-immich-backup.timer" "$FLOW_LOGROTATE"; }
flow_backup_save() {
    local f d="$WORK_DIR/backup-before"
    rm -rf -- "$d"; mkdir -p "$d" || return 1
    while IFS= read -r f; do
        if [ -e "$f" ]; then cp -a "$f" "$d/$(basename "$f")" || return 1; fi
    done < <(flow_backup_files)
    systemctl is-enabled --quiet izz-immich-backup.timer 2>/dev/null && : > "$d/enabled"
    systemctl is-active  --quiet izz-immich-backup.timer 2>/dev/null && : > "$d/active"
    return 0
}
flow_backup_undo() {   # job files and timer first, then the mount
    local f d="$WORK_DIR/backup-before" bad=0
    systemctl disable --now izz-immich-backup.timer >>"$LOG_FILE" 2>&1 || log "timer was not enabled"
    while IFS= read -r f; do
        if [ -e "$d/$(basename "$f")" ]; then cp -a "$d/$(basename "$f")" "$f" || bad=1; else rm -f "$f" || bad=1; fi
    done < <(flow_backup_files)
    systemctl daemon-reload >>"$LOG_FILE" 2>&1 || bad=1
    flow_mount_undo || bad=1
    if [ -e "$d/enabled" ]; then systemctl enable izz-immich-backup.timer >>"$LOG_FILE" 2>&1 || bad=1; fi
    if [ -e "$d/active" ]; then systemctl start izz-immich-backup.timer >>"$LOG_FILE" 2>&1 || bad=1; fi
    [ "$bad" = 0 ] || { FLOW_VI="$FLOW_VI Lịch sao lưu cũ chưa chắc đã chạy lại."; FLOW_EN="$FLOW_EN The previous backup schedule may not be active."; }
}

# Used by backup.setup and by the last part of immich.setup. Holds the lock.
flow_backup_apply() {   # flow_backup_apply <uuid>
    local uuid="$1" prev lib="" size prevset
    flow_begin mount
    # Checked again under the lock: the plan may be minutes old.
    flow_backup_check "$uuid" || return 1
    prev=$(state_get BACKUP_UUID); prevset="$prev"
    if ! command -v rsync >/dev/null 2>&1 && ! apt_install rsync; then
        flow_err NO_RSYNC "Không cài được rsync, công cụ dùng để chép ảnh." "rsync, which copies the photos, could not be installed."; return 1
    fi
    flow_backup_save || { flow_err STATE_WRITE "Không lưu được cấu hình sao lưu hiện tại." "The current backup configuration could not be saved."; return 1; }
    flow_mount_disk "$uuid" "$BACKUP_MOUNT" "$FD_FSTYPE" "defaults,nofail,nosuid,nodev,x-systemd.device-timeout=10s" "$prev" backup || return 1
    if [ "$uuid" != "$prevset" ] && flow_backup_foreign; then
        flow_err BACKUP_DISK_HAS_SETS "Ổ này đang giữ bản sao lưu của một lần cài Immich khác. Công cụ không ghi lẫn vào để khỏi mất bản cũ. Hãy dùng ổ khác, hoặc khôi phục bản đó trong terminal: sudo izz-immich." \
            "This disk holds backups of another Immich installation. The tool does not mix them, so that the old ones are not lost. Use another disk, or restore them in the terminal: sudo izz-immich."
        flow_backup_undo; return 1
    fi
    # A disk smaller than the library would fill up and never hold a full copy.
    lib=$(env_get UPLOAD_LOCATION "$APP_DIR/.env") || lib=""; [[ "$lib" == /* ]] || lib="$APP_DIR/${lib#./}"
    lib=$(timeout 60 du -s -BG "$lib" 2>/dev/null | awk '{sub(/G$/, "", $1); print $1}')
    size=$(df -BG --output=size "$BACKUP_MOUNT" 2>/dev/null | tail -1 | tr -dc '0-9')
    if [[ "$lib" =~ ^[0-9]+$ ]] && [[ "$size" =~ ^[0-9]+$ ]]; then
        if [ "$lib" -ge "$size" ]; then
            flow_err BACKUP_DISK_TOO_SMALL "Ổ sao lưu chỉ có $size GB, trong khi thư viện ảnh đã $lib GB." "The backup disk has only $size GB while the photo library already takes $lib GB."
            flow_backup_undo; return 1
        fi
    else
        flow_note "Chưa so được cỡ ổ sao lưu với thư viện ảnh." "The size of the backup disk could not be compared with the library."
    fi
    flow_done

    flow_begin job
    if ! { mkdir -p "$BACKUP_MOUNT/sets" "$BACKUP_MOUNT/library" && { [ "$(state_get BACKUP_UUID)" = "$uuid" ] || backup_protect_found_sets >>"$LOG_FILE"; } \
           && write_backup_script "$APP_DIR" "$uuid" && backup_install_units \
           && systemctl enable --now izz-immich-backup.timer >>"$LOG_FILE" 2>&1 && state_set BACKUP_UUID "$uuid"; }; then
        flow_err BACKUP_JOB "Không cài được việc sao lưu hằng đêm." "The nightly backup job could not be installed."
        flow_backup_undo; return 1
    fi
    flow_done

    flow_begin verify
    if ! flow_backup_measure "$uuid"; then
        flow_backup_undo
        state_set BACKUP_UUID "$prev" || log "could not restore BACKUP_UUID"
        return 1
    fi
    flow_done
}
# Reads everything back from the system instead of trusting the exit codes.
flow_backup_measure() {
    flow_mount_ok "$1" "$BACKUP_MOUNT" || return 1
    if [ ! -x "$FLOW_BK_SCRIPT" ] || ! bash -n "$FLOW_BK_SCRIPT" 2>/dev/null || ! grep -qF -- "$1" "$FLOW_BK_SCRIPT"; then
        flow_err BACKUP_JOB "File sao lưu không đúng với ổ đã chọn." "The backup script does not match the chosen disk."; return 1
    fi
    if ! systemctl is-enabled --quiet izz-immich-backup.timer 2>/dev/null || ! systemctl is-active --quiet izz-immich-backup.timer 2>/dev/null; then
        flow_err BACKUP_TIMER_OFF "Lịch sao lưu hằng đêm chưa hoạt động." "The nightly backup schedule is not active."; return 1
    fi
    [ "$(state_get BACKUP_UUID)" = "$1" ] || { flow_err STATE_WRITE "Không ghi nhớ được ổ sao lưu." "The backup disk could not be saved."; return 1; }
}

api_plan_backup_setup() {
    local uuid="${API_ARG[disk]:-}" prev
    flow_args_only disk && flow_backup_check "$uuid" || { api_refuse "$FLOW_CODE" "$FLOW_VI" "$FLOW_EN"; return 1; }
    prev=$(state_get BACKUP_UUID)
    flow_change "Gắn ổ $(flow_disk_text) vào $BACKUP_MOUNT, cả sau khi khởi động lại." "Mount the disk $(flow_disk_text) at $BACKUP_MOUNT, also after a restart."
    flow_change "Sao lưu database, ảnh và cấu hình lúc 03:17 mỗi đêm." "Back up database, photos and configuration at 03:17 every night."
    flow_change "Không định dạng ổ, không xoá gì đang có trên ổ." "The disk is not formatted and nothing on it is deleted."
    if [ -n "$prev" ] && [ "$prev" != "$uuid" ]; then
        flow_warn "Ổ sao lưu cũ sẽ không được dùng nữa. Dữ liệu trên đó vẫn còn." "The previous backup disk will no longer be used. Its data stays."
    fi
    flow_warn "Bản sao lưu chứa ảnh, vị trí chụp và mật khẩu database. Hãy cất ổ ở nơi an toàn." "The backup contains photos, locations and the database password. Keep the disk in a safe place."
    api_plan_json backup.setup "Bật sao lưu hằng đêm" "Turn on nightly backup" "$(flow_list "${FLOW_CHANGES[@]}")" "$(flow_list "${FLOW_WARNINGS[@]}")" 2
}

api_run_backup_setup() {
    ev_steps check  "Kiểm tra ổ" "Check the disk" "Ổ khác với ổ hệ thống và ổ chứa ảnh" "Not the system disk and not the photo disk" \
             mount  "Gắn ổ" "Mount the disk" "Đúng ổ và ghi được" "The right disk, writable" \
             job    "Cài lịch sao lưu" "Install the schedule" "File sao lưu và lịch đã có" "Script and schedule are in place" \
             verify "Đo lại" "Measure again" "Ổ, file và lịch đều đúng" "Disk, script and schedule are right"
    flow_begin check
    if ! { flow_args_only disk && flow_backup_check "${API_ARG[disk]:-}" && flow_lock_free; }; then
        flow_stop failed "Chưa bật được sao lưu" "Backup was not turned on" "Chưa thay đổi gì." "Nothing was changed."; return 1
    fi
    flow_done
    api_locked flow_backup_run "${API_ARG[disk]}"
}
flow_backup_run() {
    local free
    flow_backup_apply "$1" || { flow_stop failed "Chưa bật được sao lưu" "Backup was not turned on"; return 1; }
    free=$(flow_free_gb "$BACKUP_MOUNT") || free=""
    ev_result succeeded "Đã bật sao lưu hằng đêm" "Nightly backup is on" \
        "Đã đo lại: đúng ổ, ghi được, lịch 03:17 đang chạy, còn ${free:-?} GB trống. Hãy bấm Sao lưu ngay để có bản đầu tiên.${FLOW_NOTES_VI}" \
        "Measured again: right disk, writable, the 03:17 schedule is active, ${free:-?} GB free. Press Back up now to get the first copy.${FLOW_NOTES_EN}"
}

# =============================================================================
#  immich.setup
#
#  State keys: SETUP_STAGE (empty = no setup is open; checking, config, reboot,
#  starting, verifying, finish = only backup or Tailscale is open), SETUP_DISK, SETUP_BACKUP, SETUP_REMOTE, SETUP_LIB,
#  SETUP_BOOT_ID, SETUP_DB_SEEN. A second run finds them and goes on; each step
#  first looks whether its result is already there.
# =============================================================================
FS_DISK=""; FS_BACKUP=""; FS_REMOTE=""; FS_DIR=""; FS_LIB=""; FS_DB=""; FS_PORT=""

flow_setup_args() {
    local v old
    flow_args_only disk backup remote || return 1
    FS_DIR="$DEFAULT_APP_DIR"; FS_PORT="$DEFAULT_PORT"; FS_DB="$FS_DIR/postgres"
    FS_DISK="${API_ARG[disk]:-$(state_get SETUP_DISK)}"
    FS_BACKUP="${API_ARG[backup]:-$(state_get SETUP_BACKUP)}"; FS_BACKUP="${FS_BACKUP:-later}"
    FS_REMOTE="${API_ARG[remote]:-$(state_get SETUP_REMOTE)}"; FS_REMOTE="${FS_REMOTE:-none}"
    [ -n "$FS_DISK" ] || { flow_err MISSING_DISK "Chưa chọn ổ chứa ảnh." "No disk was chosen for the photos."; return 1; }
    for v in "$FS_DISK" "$FS_BACKUP"; do
        [[ "$v" =~ ^[A-Za-z0-9-]{4,64}$ ]] || { flow_err BAD_ARGUMENT "Mã ổ đĩa không hợp lệ." "The disk ID is not valid."; return 1; }
    done
    case "$FS_REMOTE" in tailscale|none) ;; *) flow_err BAD_ARGUMENT "Lựa chọn truy cập từ xa không hợp lệ." "The remote access choice is not valid."; return 1 ;; esac
    # Once the configuration names a folder on one disk, another choice would
    # split the library over two places.
    old=$(state_get SETUP_DISK)
    if [ -n "$(state_get SETUP_STAGE)" ] && [ -f "$FS_DIR/.env" ] && [ -n "$old" ] && [ "$old" != "$FS_DISK" ]; then
        flow_err SETUP_OTHER_DISK "Lần cài đang dở đã chọn một ổ khác để chứa ảnh. Hãy tiếp tục với ổ đó." "The unfinished setup already uses another disk for the photos. Continue with that disk."; return 1
    fi
    # The database stays on the system disk: usually the faster one, and a photo
    # disk that is missing at start-up can then never lead to a new, empty
    # database. Only the photos go to the chosen disk.
    if [ "$FS_DISK" = system ]; then FS_LIB="$FS_DIR/library"; else FS_LIB="$FLOW_DATA_MOUNT/immich/library"; fi
}

flow_setup_check() {   # read-only
    local stage wf need=$FLOW_NEED_GB d data=""
    stage=$(state_get SETUP_STAGE); wf=$(state_get PENDING_WORKFLOW)
    if [ "$(state_get RESTORE_IN_PROGRESS)" = 1 ]; then
        flow_err RESTORE_INTERRUPTED "Lần khôi phục trước bị ngắt giữa chừng. Hãy mở terminal, chạy sudo izz-immich rồi chọn Sửa lỗi." "A previous restore was interrupted. Open a terminal, run sudo izz-immich and choose Repair."; return 1
    fi
    if [ -n "$wf" ] && { [ "$wf" != setup ] || [ -z "$stage" ]; }; then
        flow_err PENDING_IN_TERMINAL "Có một việc đang chờ trong terminal. Hãy chạy sudo izz-immich và chọn Tiếp tục." "A task is waiting in the terminal. Run sudo izz-immich and choose Resume."; return 1
    fi
    if [ -z "$stage" ]; then
        if [ -f "$APP_DIR/.env" ] || [ -f "$FS_DIR/.env" ] || [ -n "$(docker ps -aq -f 'name=^immich_server$' 2>/dev/null)" ]; then
            flow_err ALREADY_INSTALLED "Máy này đã có Immich. Không cài đè lên." "Immich is already on this machine. It will not be installed over it."; return 1
        fi
        if [ -e "$FS_DIR" ] && [ -n "$(ls -A "$FS_DIR" 2>/dev/null)" ]; then
            flow_err FOLDER_NOT_EMPTY "Thư mục $FS_DIR đang có dữ liệu khác. Hãy xem và chuyển đi trước." "The folder $FS_DIR contains other data. Look at it and move it first."; return 1
        fi
    fi

    if snap list docker >/dev/null 2>&1; then
        flow_err DOCKER_SNAP "Docker đang được cài bằng snap và không hợp với Immich. Chuyển đổi cần bạn xác nhận trong terminal: sudo izz-immich, mục Cài đặt." "Docker is installed as a snap, which does not work with Immich. Switching needs your confirmation in the terminal: sudo izz-immich, Setup."; return 1
    fi
    if ! chk_docker_ok; then
        [ "$PLATFORM_CAN_MUTATE" = true ] || { flow_err OS_NOT_SUPPORTED "Chỉ tự cài được Docker trên Ubuntu 24.04." "Docker can only be installed automatically on Ubuntu 24.04."; return 1; }
        # Works, but without compose: replacing it would stop someone's containers.
        if docker info >/dev/null 2>&1 && [ -n "$(docker ps -aq 2>/dev/null)" ]; then
            flow_err DOCKER_INCOMPLETE "Docker đang chạy dịch vụ khác nhưng thiếu docker compose. Hãy cài gói docker-compose-plugin hoặc docker-compose-v2 trước." "Docker runs other services but has no docker compose. Install docker-compose-plugin or docker-compose-v2 first."; return 1
        fi
    fi
    if [ -n "$(port_local_addrs "$FS_PORT")" ] && { [ -z "$stage" ] || [ -z "$(svc_cid immich-server immich_server)" ]; }; then
        flow_err PORT_BUSY "Cổng $FS_PORT đang có dịch vụ khác dùng. Để chọn cổng khác, hãy cài trong terminal: sudo izz-immich." "Another service uses port $FS_PORT. To choose another port, install from the terminal: sudo izz-immich."; return 1
    fi
    # Images already downloaded by an earlier run no longer need their space.
    case "$stage" in starting|verifying|finish) need=2 ;; esac
    flow_need_space / "$need" "ổ hệ thống" "the system disk" || return 1

    if [ "$FS_DISK" != system ]; then
        flow_disk_check "$FS_DISK" || return 1
        data="$FD_DISKS"
    fi
    if [ "$FS_BACKUP" != later ]; then
        flow_disk_check "$FS_BACKUP" || { FLOW_VI="Ổ sao lưu: $FLOW_VI"; FLOW_EN="Backup disk: $FLOW_EN"; return 1; }
        for d in $FD_DISKS; do
            grep -qx "$d" <<< "$data" && { flow_err DISK_HAS_DATA "Ổ chứa ảnh và ổ sao lưu phải là hai ổ khác nhau." "The photo disk and the backup disk must be two different disks."; return 1; }
        done
    fi
    return 0
}

flow_gpu_waiting() { [ "$GPU_TYPE" = NVIDIA ] && [ "$GPU_READY" != true ]; }

api_plan_immich_setup() {
    local min=20
    flow_setup_args && flow_setup_check || { api_refuse "$FLOW_CODE" "$FLOW_VI" "$FLOW_EN"; return 1; }
    [ -n "$(state_get SETUP_STAGE)" ] && flow_change "Tiếp tục lần cài đang dở. Phần đã xong được giữ lại." "Continue the unfinished setup. What is already done is kept."
    if [ "$(state_get SETUP_STAGE)" != finish ]; then
    chk_docker_ok || flow_change "Cài Docker từ kho chính thức của Docker." "Install Docker from Docker's official repository."
    if [ "$FS_DISK" = system ]; then
        flow_change "Lưu ảnh trên ổ hệ thống: $FS_LIB." "Keep the photos on the system disk: $FS_LIB."
    else
        flow_disk_check "$FS_DISK" || { api_refuse "$FLOW_CODE" "$FLOW_VI" "$FLOW_EN"; return 1; }
        flow_change "Gắn ổ $(flow_disk_text) vào $FLOW_DATA_MOUNT và lưu ảnh trong đó. Không định dạng, không xoá gì trên ổ." "Mount the disk $(flow_disk_text) at $FLOW_DATA_MOUNT and keep the photos there. It is not formatted and nothing on it is deleted."
        disk_is_external "$(head -1 <<< "$FD_DISKS")" && flow_warn "Đây là ổ cắm ngoài. Rút ổ khi máy đang chạy thì Immich dừng." "This is an external disk. Immich stops if it is unplugged while running."
    fi
    flow_change "Tải và khởi động Immich, chỉ mở trong chính máy này (127.0.0.1:$FS_PORT)." "Download and start Immich, reachable only from this machine (127.0.0.1:$FS_PORT)."
    if flow_gpu_waiting; then
        min=35
        flow_change "Cài driver NVIDIA." "Install the NVIDIA driver."
        flow_warn "Máy cần khởi động lại một lần giữa chừng. Sau đó bấm cài tiếp." "The machine needs one restart partway through. Then continue the setup."
    fi
    fi
    if [ "$FS_BACKUP" = later ]; then
        flow_warn "Chưa có sao lưu. Ổ hỏng là mất ảnh. Hãy bật sao lưu ngay khi có ổ thứ hai." "There is no backup. If the disk fails, the photos are lost. Turn backup on as soon as you have a second disk."
    else
        flow_disk_check "$FS_BACKUP" || { api_refuse "$FLOW_CODE" "$FLOW_VI" "$FLOW_EN"; return 1; }
        flow_change "Sao lưu mỗi đêm lúc 03:17 vào ổ $(flow_disk_text)." "Back up every night at 03:17 to the disk $(flow_disk_text)."
    fi
    [ "$FS_REMOTE" = tailscale ] && flow_change "Cài Tailscale và đưa bạn liên kết để đăng nhập." "Install Tailscale and give you the sign-in link."
    api_plan_json immich.setup "Cài Immich" "Install Immich" "$(flow_list "${FLOW_CHANGES[@]}")" "$(flow_list ${FLOW_WARNINGS[@]+"${FLOW_WARNINGS[@]}"})" "$min"
}

api_run_immich_setup() {
    local ok rest_vi="" rest_en="" failed=false finish=false
    # Immich itself was verified by an earlier run; only backup or Tailscale is
    # open. Then its configuration and containers are left alone.
    [ "$(state_get SETUP_STAGE)" = finish ] && finish=true
    ok=true; flow_setup_args || ok=false
    local -a s=(check "Kiểm tra máy" "Check the machine" "Đủ chỗ trống, đúng ổ, cổng không bị dịch vụ khác dùng" "Enough space, the right disks, no other service on the port")
    if [ "$finish" != true ]; then
    s+=(docker "Chuẩn bị Docker" "Prepare Docker" "Docker và compose trả lời" "Docker and compose answer")
    [ "$ok" = true ] && [ "$FS_DISK" != system ] && s+=(disk "Gắn ổ chứa ảnh" "Mount the photo disk" "Đúng ổ và ghi được" "The right disk, writable")
    s+=(config "Viết cấu hình" "Write the configuration" "Docker compose đọc được, phiên bản đã ghim" "Docker compose accepts it, the version is pinned")
    [ "$GPU_TYPE" != NONE ] && s+=(gpu "Bật card đồ hoạ" "Enable the graphics card" "Docker dùng được card, nếu không thì chạy bằng CPU" "Docker can use the card, otherwise the CPU is used")
    s+=(pull "Tải Immich" "Download Immich" "Đủ mọi thành phần" "All parts are present"
        start "Khởi động" "Start" "Docker nhận lệnh khởi động" "Docker accepted the start"
        verify "Đo lại" "Measure again" "Trả lời, đúng phiên bản, đúng ổ, chỉ mở trong máy" "It answers, right version, right disk, local only")
    fi
    [ "$ok" = true ] && [ "$FS_BACKUP" != later ] && s+=(backup "Bật sao lưu hằng đêm" "Turn on nightly backup" "Ổ, file và lịch đều đúng" "Disk, script and schedule are right")
    [ "$ok" = true ] && [ "$FS_REMOTE" = tailscale ] && s+=(tailscale "Kết nối Tailscale" "Connect Tailscale" "Máy đã có địa chỉ Tailscale" "The machine has a Tailscale address")
    ev_steps "${s[@]}"

    flow_begin check
    if [ "$ok" != true ]; then flow_stop failed "Chưa cài được" "Setup did not start" "Chưa thay đổi gì." "Nothing was changed."; return 1; fi
    if [ "$finish" = true ]; then api_locked flow_setup_finish || return $?; else api_locked flow_setup_run || return $?; fi

    # Immich is installed and verified from here on. What follows has its own
    # action too, so a failure is named and does not undo the installation.
    if [ "$FS_BACKUP" != later ]; then
        flow_begin backup
        FLOW_QUIET_STEPS=true; flow_err BUSY "Đang có việc khác chạy." "Another operation is running."; run_locked flow_backup_apply "$FS_BACKUP"; ok=$?; FLOW_QUIET_STEPS=false
        if [ "$ok" -eq 0 ]; then flow_done; rest_vi+=" Sao lưu chạy lúc 03:17 mỗi đêm."; rest_en+=" Backup runs at 03:17 every night."
        else ev_step backup fail; FLOW_STEP=""; failed=true; rest_vi+=" Chưa bật được sao lưu: $FLOW_VI (mã $FLOW_CODE)"; rest_en+=" Backup is not on: $FLOW_EN (code $FLOW_CODE)"; fi
    fi
    if [ "$FS_REMOTE" = tailscale ]; then
        flow_begin tailscale
        if flow_setup_remote; then flow_done; rest_vi+=" Tailscale đã kết nối; bật địa chỉ từ xa sau khi tạo tài khoản."; rest_en+=" Tailscale is connected; turn on the remote address after creating the account."
        else ev_step tailscale fail; FLOW_STEP=""; failed=true; rest_vi+=" Chưa kết nối được Tailscale: $FLOW_VI (mã $FLOW_CODE)"; rest_en+=" Tailscale is not connected: $FLOW_EN (code $FLOW_CODE)"; fi
    fi
    if [ "$failed" != true ] && ! flow_setup_clear; then
        failed=true; rest_vi+=" Chưa ghi được là đã xong."; rest_en+=" Completion could not be recorded."
    fi
    if [ "$failed" = true ]; then
        ev_result verify_failed "Immich đã chạy, nhưng còn việc chưa xong" "Immich runs, but something is unfinished" "Immich đã cài và trả lời đúng.${rest_vi}${FLOW_NOTES_VI} Chạy cài đặt lần nữa để làm nốt phần này." "Immich is installed and answers.${rest_en}${FLOW_NOTES_EN} Run the setup again to finish this part."
        return 1
    fi
    ev_result succeeded "Đã cài xong Immich" "Immich is installed" \
        "Đã đo lại: Immich trả lời và chỉ mở trong chính máy này. Việc tiếp theo: tạo tài khoản quản trị đầu tiên.${rest_vi}${FLOW_NOTES_VI}" \
        "Measured again: Immich answers and is reachable only from this machine. Next: create the first administrator account.${rest_en}${FLOW_NOTES_EN}"
}

flow_setup_run() {   # holds the operation lock; returns 0 only when Immich is verified
    local rc f_vi="Chưa cài xong" f_en="Setup is not finished"
    local again_vi="Phần đã làm được giữ lại; chạy cài đặt lần nữa sẽ làm tiếp." again_en="What is done is kept; running the setup again continues from here."
    local s_vi="Chưa thay đổi gì." s_en="Nothing was changed."

    [ -n "$(state_get SETUP_STAGE)" ] && { s_vi="$again_vi"; s_en="$again_en"; }
    flow_setup_check || { flow_stop failed "Chưa cài được" "Setup did not start" "$s_vi" "$s_en"; return 1; }
    case "$(state_get SETUP_STAGE)" in
        starting|verifying) ;;      # everything was downloaded: also works offline
        *) preflight_setup >>"$LOG_FILE" 2>&1 || {
               flow_err PREFLIGHT "Máy chưa đủ điều kiện: thiếu công cụ, thiếu chỗ trống hoặc không vào được github.com." "The machine is not ready: tools or space are missing, or github.com cannot be reached."
               flow_stop failed "Chưa cài được" "Setup did not start" "$s_vi" "$s_en"; return 1; } ;;
    esac
    [ -n "$(state_get SETUP_STAGE)" ] || state_set SETUP_STAGE checking \
        || { flow_err STATE_WRITE "Không ghi được trạng thái cài đặt." "The setup state could not be written."; flow_stop failed "Chưa cài được" "Setup did not start" "$s_vi" "$s_en"; return 1; }
    state_write_pairs SETUP_DISK "$FS_DISK" SETUP_BACKUP "$FS_BACKUP" SETUP_REMOTE "$FS_REMOTE" \
        || { flow_err STATE_WRITE "Không ghi được trạng thái cài đặt." "The setup state could not be written."; flow_stop failed "Chưa cài được" "Setup did not start" "$s_vi" "$s_en"; return 1; }
    APP_DIR="$FS_DIR"
    flow_done

    flow_begin docker
    flow_setup_docker || { flow_stop failed "$f_vi" "$f_en" "$again_vi" "$again_en"; return 1; }
    flow_done

    if [ "$FS_DISK" != system ]; then
        flow_begin disk
        flow_setup_disk || { flow_stop failed "$f_vi" "$f_en" "$again_vi" "$again_en"; return 1; }
        flow_done
    fi

    flow_begin config
    flow_setup_config || { flow_stop failed "$f_vi" "$f_en" "$again_vi" "$again_en"; return 1; }
    flow_done

    if [ "$GPU_TYPE" != NONE ]; then
        flow_begin gpu
        flow_setup_gpu; rc=$?
        case "$rc" in
            0) flow_done ;;
            3) FLOW_STEP=""
               ev_result needs_reboot "Cần khởi động lại máy" "A restart is needed" \
                   "Driver NVIDIA đã cài và có hiệu lực sau khi khởi động lại. Sau đó chạy cài đặt lần nữa, công cụ sẽ làm tiếp." \
                   "The NVIDIA driver is installed and takes effect after a restart. Then run the setup again; it continues from here."
               return 3 ;;
            1) flow_done; ev_log "$FLOW_CODE"        # Immich works without it: go on, but say so
               flow_note "Chưa dùng được card đồ hoạ nên Immich chạy bằng CPU: $FLOW_VI (mã $FLOW_CODE)" "The graphics card is not in use, Immich runs on the CPU: $FLOW_EN (code $FLOW_CODE)" ;;
            *) flow_stop failed "$f_vi" "$f_en" "$again_vi" "$again_en"; return 1 ;;
        esac
    fi

    flow_begin pull
    if ! flow_images_present "$FS_DIR"; then
        flow_tick_start "$WORK_DIR/pull.log" pull
        pull_guarded "$FS_DIR"; rc=$?
        flow_tick_stop
        if [ "$rc" -ne 0 ] || ! flow_images_present "$FS_DIR"; then
            flow_err PULL_FAILED "Tải Immich không xong." "Immich could not be downloaded completely."
            flow_stop failed "$f_vi" "$f_en" "$again_vi" "$again_en"; return 1
        fi
    fi
    flow_done

    flow_begin start
    flow_setup_start || { flow_stop failed "$f_vi" "$f_en" "$again_vi" "$again_en"; return 1; }
    flow_done

    flow_begin verify
    if ! flow_setup_verify; then
        flow_stop verify_failed "Đã khởi động nhưng chưa xác minh được" "Started, but not verified" "$again_vi" "$again_en"; return 1
    fi
    flow_done
}

flow_setup_clear() {
    state_write_pairs SETUP_STAGE "" SETUP_DISK "" SETUP_BACKUP "" SETUP_REMOTE "" SETUP_LIB "" SETUP_BOOT_ID "" SETUP_DB_SEEN ""
}
flow_setup_finish() {
    APP_DIR="$FS_DIR"
    if ! flow_setup_check; then
        flow_stop failed "Chưa làm nốt được" "The setup was not finished" "Immich không bị thay đổi." "Immich was not changed."; return 1
    fi
    if ! immich_service_state "$FS_DIR" || ! immich_http_ok "http://127.0.0.1:$FS_PORT" 5; then
        flow_err NOT_HEALTHY "Immich đang không trả lời. Hãy chạy Sửa lỗi trước." "Immich does not answer. Run Repair first."
        flow_stop failed "Chưa làm nốt được" "The setup was not finished"; return 1
    fi
    state_write_pairs SETUP_BACKUP "$FS_BACKUP" SETUP_REMOTE "$FS_REMOTE" || log "could not record the choices"
    flow_done
}

flow_setup_docker() {
    if ! chk_docker_ok && command -v docker >/dev/null 2>&1; then ensure_docker_running >>"$LOG_FILE" 2>&1 || log "docker did not start"; fi
    if ! chk_docker_ok; then
        # Empty SUDO_USER: joining the docker group equals root and is asked
        # only in the terminal.
        # shellcheck disable=SC2034
        local SUDO_USER=""
        install_docker_ce >>"$LOG_FILE" 2>&1 || log "install_docker_ce reported an error"
        chk_docker_ok || { flow_err DOCKER_INSTALL "Không cài được Docker." "Docker could not be installed."; return 1; }
    fi
    if ! systemctl is-enabled --quiet docker 2>/dev/null; then
        systemctl enable docker >>"$LOG_FILE" 2>&1
        systemctl is-enabled --quiet docker 2>/dev/null || flow_note "Docker chưa được đặt tự chạy khi bật máy." "Docker is not set to start with the machine."
    fi
    return 0
}

flow_setup_disk() {
    flow_disk_check "$FS_DISK" || return 1
    # Before docker.service: with nofail alone systemd may start Docker while
    # the disk is still being mounted.
    flow_mount_disk "$FS_DISK" "$FLOW_DATA_MOUNT" "$FD_FSTYPE" "defaults,nofail,nosuid,nodev,x-systemd.device-timeout=30s,x-systemd.before=docker.service" "$(state_get DATA_UUID)" data || return 1
    flow_need_space "$FLOW_DATA_MOUNT" "$FLOW_NEED_GB" "ổ chứa ảnh" "the photo disk" || { flow_mount_undo; return 1; }
    state_write_pairs DATA_UUID "$FS_DISK" DATA_MOUNT "$FLOW_DATA_MOUNT" \
        || { flow_err STATE_WRITE "Không ghi nhớ được ổ chứa ảnh." "The photo disk could not be saved."; flow_mount_undo; return 1; }
}

# The configuration of an earlier run of THIS setup, complete and unchanged.
flow_config_ok() {
    local e="$FS_DIR/.env" c="$FS_DIR/docker-compose.yml"
    [ -s "$e" ] && [ -s "$c" ] || return 1
    [ "$(env_get UPLOAD_LOCATION "$e")" = "$FS_LIB" ] && [ "$(env_get DB_DATA_LOCATION "$e")" = "$FS_DB" ] || return 1
    is_exact_immich_version "$(env_get IMMICH_VERSION "$e")" || return 1
    [ -n "$(env_get DB_PASSWORD "$e")" ] && [ "$(env_get DB_PASSWORD "$e")" != postgres ] || return 1
    grep -qF "'127.0.0.1:${FS_PORT}:2283'" "$c" || return 1
    (cd "$FS_DIR" && docker compose config >/dev/null 2>&1)
}

flow_setup_config() {
    local ver base tc="$WORK_DIR/compose.dl" te="$WORK_DIR/env.dl" pw keep
    # The photo folder must be new, or made by an earlier run of this setup.
    if [ "$(state_get SETUP_LIB)" != "$FS_LIB" ]; then
        if [ -e "$FS_LIB" ] && { [ ! -d "$FS_LIB" ] || [ -n "$(ls -A "$FS_LIB" 2>/dev/null)" ]; }; then
            flow_err LIBRARY_NOT_EMPTY "Ổ này đã có một thư viện Immich cũ ở $FS_LIB. Cài mới sẽ không thấy các ảnh đó. Hãy khôi phục trong terminal: sudo izz-immich." "This disk already has an older Immich library in $FS_LIB. A new installation would not show those photos. Restore it in the terminal: sudo izz-immich."; return 1
        fi
        state_set SETUP_LIB "$FS_LIB" || { flow_err STATE_WRITE "Không ghi được trạng thái cài đặt." "The setup state could not be written."; return 1; }
    fi
    if flow_config_ok; then
        [ -d "$FS_LIB" ] && { log "setup: configuration of the earlier run is kept"; return 0; }
    elif flow_db_has_cluster "$FS_DB" || [ "$(state_get SETUP_DB_SEEN)" = 1 ]; then
        # The database password exists only in .env: never replace it now.
        flow_err CONFIG_CHANGED "Database đã được tạo nhưng cấu hình trong $FS_DIR không còn đúng. Công cụ không ghi đè để khỏi mất mật khẩu database." "The database exists but the configuration in $FS_DIR is no longer right. It is not overwritten, so that the database password is not lost."; return 1
    else
        ver=$(immich_install_version)
        is_stable_immich_version "$ver" || { flow_err BAD_VERSION "Không xác định được phiên bản Immich để cài." "The Immich version to install could not be determined."; return 1; }
        base="https://github.com/immich-app/immich/releases/download/${ver}"
        if ! { curl -fsSL --connect-timeout 15 --max-time 120 -o "$tc" "$base/docker-compose.yml" && [ -s "$tc" ] \
               && curl -fsSL --connect-timeout 15 --max-time 120 -o "$te" "$base/example.env" && [ -s "$te" ]; }; then
            flow_err DOWNLOAD_FAILED "Không tải được cấu hình của Immich $ver từ GitHub." "The configuration of Immich $ver could not be downloaded from GitHub."; return 1
        fi
        pw=$(openssl rand -hex 16) || pw=""
        [[ "$pw" =~ ^[0-9a-f]{32}$ ]] || { flow_err PASSWORD "Không tạo được mật khẩu cho database." "No database password could be generated."; return 1; }
        # Loopback until an administrator exists: whoever opens a fresh Immich
        # first becomes its administrator.
        if ! { env_set IMMICH_VERSION "$ver" "$te" && env_set UPLOAD_LOCATION "$FS_LIB" "$te" && env_set DB_DATA_LOCATION "$FS_DB" "$te" \
               && env_set DB_PASSWORD "$pw" "$te" && apply_port_binding "$tc" "$FS_PORT" "127.0.0.1:"; }; then
            flow_err CONFIG_EDIT "Không đặt được thư mục, mật khẩu hoặc cổng trong cấu hình tải về." "Folders, password or port could not be set in the downloaded configuration."; return 1
        fi
        if [ -e "$FS_DIR/.env" ] || [ -e "$FS_DIR/docker-compose.yml" ]; then
            keep="${STATE_DIR}/config-backups/$(date +%Y%m%d-%H%M%S)-setup"
            mkdir -p "$keep" && find "$FS_DIR" -maxdepth 1 -type f -exec cp -p -t "$keep" {} + \
                || { flow_err STATE_WRITE "Không lưu được cấu hình cũ." "The old configuration could not be saved."; return 1; }
        fi
        # .env last: its presence is what "installed" means everywhere else.
        if ! { mkdir -p "$FS_DIR" && chmod 700 "$FS_DIR" \
               && install -m 600 "$tc" "$FS_DIR/.compose.new" && mv -f "$FS_DIR/.compose.new" "$FS_DIR/docker-compose.yml" \
               && install -m 600 "$te" "$FS_DIR/.env.new" && mv -f "$FS_DIR/.env.new" "$FS_DIR/.env"; }; then
            flow_err CONFIG_WRITE "Không ghi được cấu hình vào $FS_DIR." "The configuration could not be written to $FS_DIR."; return 1
        fi
        flow_config_ok || { flow_err COMPOSE_INVALID "Docker compose không đọc được cấu hình vừa viết." "Docker compose does not accept the new configuration."; return 1; }
        state_set SETUP_STAGE config || { flow_err STATE_WRITE "Không ghi được trạng thái cài đặt." "The setup state could not be written."; return 1; }
    fi
    if [ "$FS_DISK" != system ]; then flow_mount_ok "$FS_DISK" "$FLOW_DATA_MOUNT" || return 1; fi
    mkdir -p "$FS_LIB" && [ -d "$FS_LIB" ] || { flow_err MKDIR "Không tạo được thư mục ảnh $FS_LIB." "The photo folder $FS_LIB could not be created."; return 1; }
}

# 0 in use, 1 not in use (Immich can run without), 2 stop, 3 restart needed
flow_setup_gpu() {
    local boot; boot=$(cat "$FLOW_BOOT_ID_FILE" 2>/dev/null) || boot=""
    if flow_gpu_waiting; then
        if [ "$(state_get SETUP_STAGE)" = reboot ]; then
            [ -n "$boot" ] && [ "$(state_get SETUP_BOOT_ID)" = "$boot" ] && return 3
            state_set SETUP_STAGE config || { flow_err STATE_WRITE "Không ghi được trạng thái cài đặt." "The setup state could not be written."; return 2; }
            flow_err GPU_DRIVER "Đã khởi động lại nhưng driver NVIDIA vẫn chưa chạy. Có thể do Secure Boot." "The machine was restarted but the NVIDIA driver still does not run. Secure Boot may be the reason."; return 1
        fi
        export DEBIAN_FRONTEND=noninteractive      # a package question would wait for ever
        if ! command -v ubuntu-drivers >/dev/null 2>&1; then apt_install ubuntu-drivers-common >>"$LOG_FILE" 2>&1 || log "ubuntu-drivers-common not installed"; fi
        if ! install_nvidia_stack >>"$LOG_FILE" 2>&1; then
            ensure_docker_running >>"$LOG_FILE" 2>&1 || { flow_err DOCKER_DOWN "Docker không chạy lại sau khi cài driver." "Docker did not start again after the driver installation."; return 2; }
            flow_err GPU_DRIVER "Không cài được driver NVIDIA." "The NVIDIA driver could not be installed."; return 1
        fi
        if quick 20 nvidia-smi >/dev/null 2>&1 && ! cmd_has '^nouveau ' lsmod; then
            GPU_READY=true
        else
            # MODE=adopt: if the user resumes in the terminal menu instead, it
            # keeps our configuration rather than writing a default one.
            if ! { state_write_pairs SETUP_STAGE reboot SETUP_BOOT_ID "$boot" && set_pending setup "APP_DIR=$FS_DIR" "PORT=$FS_PORT" "MODE=adopt"; }; then
                flow_err STATE_WRITE "Không ghi được trạng thái cài đặt. Đừng khởi động lại lúc này." "The setup state could not be written. Do not restart now."; return 2
            fi
            return 3
        fi
    fi
    ensure_docker_running >>"$LOG_FILE" 2>&1 || { flow_err DOCKER_DOWN "Docker không chạy." "Docker is not running."; return 2; }
    [ "$GPU_READY" = true ] || { flow_err GPU_UNAVAILABLE "Không thấy thiết bị đồ hoạ (/dev/dri)." "No graphics device (/dev/dri) was found."; return 1; }
    # A device Docker cannot reach would stop the containers from starting.
    if [ "$GPU_TYPE" = NVIDIA ] && ! verify_nvidia >>"$LOG_FILE" 2>&1; then
        flow_err GPU_DOCKER "Docker chưa dùng được card NVIDIA." "Docker cannot use the NVIDIA card yet."; return 1
    fi
    if ! apply_hwaccel "$FS_DIR" >>"$LOG_FILE" 2>&1 || ! grep -qxF "$HWACCEL_FILE" <<< "$(compose_files "$FS_DIR/.env")"; then
        flow_err GPU_CONFIG "Không bật được tăng tốc trong cấu hình." "Acceleration could not be enabled in the configuration."; return 1
    fi
}

flow_setup_start() {
    flow_data_mounts_ok || return 1
    if flow_db_has_cluster "$FS_DB"; then
        refuse_unsafe_db_start "$FS_DIR" || { flow_err DB_NOT_SAFE "Database không ở trạng thái an toàn để khởi động." "The database is not in a safe state to start."; return 1; }
    elif [ "$(state_get SETUP_DB_SEEN)" = 1 ]; then
        flow_err DB_MISSING "Database của lần chạy trước không còn ở $FS_DB. Dừng để không tạo database trống." "The database of the earlier run is no longer in $FS_DB. Stopped so that no empty one is created."; return 1
    else
        # A new database: backups made before this moment are never expired.
        backup_keep_older_sets || { flow_err STATE_WRITE "Không ghi được dấu giữ các bộ sao lưu cũ." "The mark that keeps older backups could not be written."; return 1; }
    fi
    state_set SETUP_STAGE starting || { flow_err STATE_WRITE "Không ghi được trạng thái cài đặt." "The setup state could not be written."; return 1; }
    (cd "$FS_DIR" && docker compose up -d) >>"$LOG_FILE" 2>&1 || { flow_err START_FAILED "Docker báo lỗi khi khởi động Immich." "Docker reported an error while starting Immich."; return 1; }
    firewall_sync_after_compose || flow_note "Tường lửa chưa nhận mạng Docker mới." "The firewall has not picked up the new Docker network."
    return 0
}

flow_setup_verify() {
    local rc want got src
    state_set SETUP_STAGE verifying || log "could not record stage verifying"
    flow_wait_immich "$FS_DIR" "$FS_PORT"; rc=$?
    if flow_db_has_cluster "$FS_DB"; then state_set SETUP_DB_SEEN 1 || log "could not record SETUP_DB_SEEN"; fi
    [ "$rc" -eq 0 ] || { flow_wait_reason "$rc"; return 1; }

    want=$(env_get IMMICH_VERSION "$FS_DIR/.env"); got=$(get_running_version "$FS_DIR" 2>/dev/null) || got=""
    [ "$got" = "$want" ] || { flow_err VERSION_MISMATCH "Bản đang chạy là ${got:-không rõ}, không phải $want." "The running version is ${got:-unknown}, not $want."; return 1; }
    # What Docker really uses, not what the configuration says.
    src=$(docker inspect "$(svc_cid_all immich-server immich_server)" --format '{{range .Mounts}}{{println .Source}}{{end}}' 2>/dev/null) || src=""
    grep -qxF "$FS_LIB" <<< "$src" || { flow_err LIBRARY_MISMATCH "Immich không dùng thư mục ảnh $FS_LIB." "Immich does not use the photo folder $FS_LIB."; return 1; }
    flow_db_has_cluster "$FS_DB" || { flow_err DB_MISSING "Không thấy database trong $FS_DB." "There is no database in $FS_DB."; return 1; }
    if [ "$FS_DISK" != system ]; then flow_mount_ok "$FS_DISK" "$FLOW_DATA_MOUNT" || return 1; fi
    if port_is_lan_open "$FS_PORT"; then
        flow_err LAN_EXPOSED "Cổng $FS_PORT đang mở ra mạng trong nhà trong khi chưa có tài khoản quản trị." "Port $FS_PORT is open to the local network while there is no administrator yet."; return 1
    fi
    port_is_loopback_only "$FS_PORT" || flow_note "Không đo được cổng $FS_PORT; cấu hình đặt chỉ mở trong máy." "Port $FS_PORT could not be measured; the configuration is local only."

    if [ "$(state_get PENDING_WORKFLOW)" = setup ]; then clear_pending || { flow_err STATE_WRITE "Không ghi được trạng thái." "The state could not be written."; return 1; }; fi
    state_write_pairs APP_DIR "$FS_DIR" IMMICH_PORT "$FS_PORT" SETUP_STAGE finish \
        || { flow_err STATE_WRITE "Immich đã chạy nhưng không ghi được trạng thái. Ổ hệ thống có thể đã đầy." "Immich runs, but the state could not be saved. The system disk may be full."; return 1; }
    ev_measure "Phiên bản Immich" "Immich version" "" "$got"
}

# ---- Tailscale, as part of the first installation ----------------------------
flow_install_tailscale() {   # official apt repository; same pattern as install_docker_ce
    local key="$WORK_DIR/tailscale.gpg" list="$WORK_DIR/tailscale.list"
    apt_mutation_allowed || return 1
    curl -fsSL --connect-timeout 15 --max-time 120 -o "$key" https://pkgs.tailscale.com/stable/ubuntu/noble.noarmor.gpg && [ -s "$key" ] || return 1
    printf 'deb [signed-by=/usr/share/keyrings/tailscale-archive-keyring.gpg] https://pkgs.tailscale.com/stable/ubuntu noble main\n' > "$list"
    install -m 0755 -d /usr/share/keyrings && install -m 644 "$key" /usr/share/keyrings/tailscale-archive-keyring.gpg \
        && install -m 644 "$list" /etc/apt/sources.list.d/tailscale.list && apt_get update && apt_install tailscale
}
# Runs another action inside this one: its links and log lines pass through, its
# own steps and result do not (a run has one of each).
flow_nested() {   # flow_nested <function>
    ( exec 4>&1 1>>"$LOG_FILE"; API_OUT=4; API_RESULT_SENT=false; "$1" ) | while IFS= read -r l; do
        case "$l" in
            *'"type":"link"'*|*'"type":"log"'*) api_emit "$l" ;;
            *) log "nested $1: $l" ;;
        esac
    done
    return "${PIPESTATUS[0]}"
}
flow_ts_connected() { local ip; ip=$(quick 5 tailscale ip -4 2>/dev/null) || return 1; [[ "$ip" =~ ^100\. ]]; }
flow_setup_remote() {
    if ! command -v tailscale >/dev/null 2>&1; then
        flow_install_tailscale >>"$LOG_FILE" 2>&1 || log "Tailscale installation reported an error"
        command -v tailscale >/dev/null 2>&1 || { flow_err TAILSCALE_INSTALL "Không cài được Tailscale." "Tailscale could not be installed."; return 1; }
    fi
    flow_ts_connected && return 0
    declare -F api_run_tailscale_up >/dev/null || { flow_err NOT_IMPLEMENTED "Bản này chưa đăng nhập Tailscale được từ đây." "This release cannot sign in to Tailscale from here."; return 1; }
    flow_nested api_run_tailscale_up || log "tailscale.up reported an error"
    flow_ts_connected || { flow_err TAILSCALE_SIGN_IN "Chưa đăng nhập Tailscale." "Tailscale is not signed in."; return 1; }
}
