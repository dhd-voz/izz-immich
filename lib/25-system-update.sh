# shellcheck shell=bash
# =============================================================================
#  SYSTEM UPDATES — system.update what=ubuntu|docker|tailscale
#  (docs/CONTRACT.md, section 3; helpers act_* come from lib/20-actions.sh)
#
#  What it never does: remove a package, move to a new Ubuntu release, replace a
#  configuration file the owner edited, restart the machine.
#
#  apt saying "0" is no proof. The result counts only after a new simulation
#  finds none of the wanted packages waiting, dpkg has nothing half-installed,
#  and Docker, Immich and Tailscale run again if they ran before.
# =============================================================================
api_register system.update high

SYSUP_DOCKER=(docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin docker.io)
SYSUP_MIN_MB=3072              # free on /
SYSUP_BOOT_MB=300              # free on a /boot of its own, for one more kernel
SYSUP_BACKUP_HOURS=48
SYSUP_TRIES=24                 # looks of 5 s until Docker or Tailscale is back
# --no-remove: "install" may otherwise remove whatever stands in its way.
# confdef + confold: an edited configuration file stays, without a question.
SYSUP_OPTS=(-y --no-remove -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)

SYSUP_WHAT=""
SYSUP_CMD=()                   # the apt-get command that does it
SYSUP_LIST=""                  # its "Inst" lines
SYSUP_WAITING=0                # everything that waits on this machine

# ---- Looking ------------------------------------------------------------------
# Same question as sec_apt_sim, but never from its cache and without a lock.
sysup_sim() {
    local n=120; [ -z "$ACT_DEADLINE" ] || n=20
    LC_ALL=C timeout "$(act_left "$n")" apt-get -s -o Debug::NoLocking=true "$@" 2>>"$LOG_FILE"
}
sysup_names() { awk '$1 == "Inst" { print $2 }' <<< "$1" | sort -u; }
sysup_count() { count_matches . <<< "$1"; }
# sysup_version <package>: the new version when it is on the list, else nothing.
sysup_version() { awk -v p="$1" '$1 == "Inst" && $2 == p { for (i = 3; i <= NF; i++) if ($i ~ /^\(/) { print substr($i, 2); exit } }' <<< "$SYSUP_LIST"; }
sysup_short() { local v="${1#*:}"; printf '%s' "${v%%[-~+]*}"; }     # 5:29.10.2-1~ubuntu -> 29.10.2
sysup_kernel() { awk '$1 == "Inst" && $2 ~ /^linux-image-/ { sub(/^linux-image-/, "", $2); print $2 }' <<< "$SYSUP_LIST" | sort -V | tail -1; }
# Ubuntu's own containerd and runc sit below docker.io: replacing them stops
# containers as well, so they count here although they are not in SYSUP_DOCKER.
sysup_has_docker() { grep -qE '^Inst (docker-ce|docker-ce-cli|containerd\.io|docker-buildx-plugin|docker-compose-plugin|docker\.io|containerd|runc) ' <<< "$SYSUP_LIST"; }
sysup_has_tailscale() { [ -n "$(sysup_version tailscale)" ]; }

# Sets SYSUP_CMD, SYSUP_LIST and SYSUP_WAITING, or says why not.
sysup_look() {
    local all p; local -a pk=()
    SYSUP_CMD=(); SYSUP_LIST=""; SYSUP_WAITING=0
    all=$(sysup_sim upgrade --with-new-pkgs) || { sysup_no_answer; return 1; }
    SYSUP_WAITING=$(sysup_count "$(sysup_names "$all")")
    if [ "$SYSUP_WHAT" = ubuntu ]; then SYSUP_CMD=(upgrade --with-new-pkgs)
    else
        SYSUP_LIST="$all"
        for p in $([ "$SYSUP_WHAT" = docker ] && printf '%s\n' "${SYSUP_DOCKER[@]}" || echo tailscale); do
            [ -n "$(sysup_version "$p")" ] && pkg_installed "$p" && pk+=("$p")
        done
        SYSUP_LIST=""
        [ ${#pk[@]} -gt 0 ] || { sysup_nothing; return 1; }
        SYSUP_CMD=(install --only-upgrade "${pk[@]}")
        all=$(sysup_sim "${SYSUP_CMD[@]}") || { sysup_no_answer; return 1; }
    fi
    if grep -q '^Remv ' <<< "$all"; then
        act_no WOULD_REMOVE "Bản cập nhật này đòi gỡ gói khác, nên công cụ không tự làm. Hãy xem trong terminal: sudo apt upgrade" \
                            "This update wants to remove other packages, so it is not done here. Look at it in a terminal: sudo apt upgrade"; return 1
    fi
    SYSUP_LIST=$(grep '^Inst ' <<< "$all") || { sysup_nothing; return 1; }
}
sysup_no_answer() { act_no APT_NO_ANSWER "apt không trả lời hoặc báo lỗi, nên chưa cài gì. Xem lỗi trong terminal: sudo apt update" \
                                         "apt gave no answer or an error, so nothing was installed. See the error in a terminal: sudo apt update"; }
sysup_nothing() { act_no NOTHING_TO_UPDATE "Không có bản cập nhật nào chờ cài" "No update is waiting"; }

sysup_audit() {   # empty output = no package is half-installed
    timeout "$(act_left 30)" dpkg --audit 2>&1 || echo "dpkg --audit: error"
}
sysup_apt_busy() { fuser /var/lib/dpkg/lock-frontend /var/lib/dpkg/lock >/dev/null 2>&1; }

# sysup_room <path> <MB> "name vi" "name en"
sysup_room() {
    local l; l=$(df -BM --output=avail,target "$1" 2>/dev/null | tail -1)
    [[ "$l" =~ ^[[:space:]]*([0-9]+)M?[[:space:]]+(/.*)$ ]] \
        || { act_no DISK_UNKNOWN "Không đo được chỗ trống của $3, nên không cài" "The free space of $4 cannot be measured, so nothing was installed"; return 1; }
    # A /boot that is a plain folder was already measured as part of "/".
    [ "${BASH_REMATCH[2]}" = "$1" ] || return 0
    [ "${BASH_REMATCH[1]}" -ge "$2" ] && return 0
    if [ "$1" = /boot ]; then
        act_no BOOT_FULL "Phân vùng /boot còn ${BASH_REMATCH[1]} MB, cần $2 MB cho nhân Linux mới. Gỡ nhân cũ trong terminal: sudo apt autoremove --purge" \
                         "/boot has ${BASH_REMATCH[1]} MB left, a new kernel needs $2 MB. Remove old kernels in a terminal: sudo apt autoremove --purge"
    else act_no DISK_FULL "Ổ hệ thống còn $(act_gb "${BASH_REMATCH[1]}") GB, cần ít nhất $(act_gb "$2") GB. Hãy dọn ổ trước." \
                          "The system disk has $(act_gb "${BASH_REMATCH[1]}") GB left, at least $(act_gb "$2") GB is needed. Free some space first."; fi
}

# Certain that there is no Immich here: also not on a disk that is missing now.
sysup_no_immich() {
    [ ! -f "$APP_DIR/.env" ] && [ -z "$(state_get APP_DIR)" ] && restore_expected_mount_ok "$APP_DIR" >>"$LOG_FILE" 2>&1
}

# A half-done restore or database move must be finished first: a restart of
# Docker in the middle of it would start the wrong database.
sysup_nothing_open() {
    if restore_interrupted; then act_no_data restore; return 1; fi
    [ "$(state_get UPDATE_IN_PROGRESS)" != 1 ] \
        || { act_no UPDATE_UNVERIFIED "Lần cập nhật Immich trước chưa được xác minh. Hãy xử lý việc đó trước." "The last Immich update is not verified. Take care of that first."; return 1; }
    [ "$(state_get PG19_IN_PROGRESS)" != 1 ] \
        || { act_no PG19_UNFINISHED "Lần nâng database lên PostgreSQL 19 chưa xong. Mở terminal, chạy: sudo izz-immich, rồi chọn Cập nhật Immich." \
                                    "The move of the database to PostgreSQL 19 is unfinished. In a terminal run: sudo izz-immich, then choose Update Immich."; return 1; }
}

sysup_pre() {
    local bad
    act_args_only what || return 1
    SYSUP_WHAT="${API_ARG[what]:-}"
    case "$SYSUP_WHAT" in ubuntu|docker|tailscale) ;; *) act_no BAD_ARGUMENT "Chưa chọn đúng phần cần cập nhật" "Choose ubuntu, docker or tailscale"; return 1 ;; esac
    [ "$PLATFORM_CAN_MUTATE" = true ] || { act_no NOT_SUPPORTED "Chỉ cài bản cập nhật trên Ubuntu 24.04" "Updates are installed on Ubuntu 24.04 only"; return 1; }
    sysup_nothing_open || return 1
    # While another apt works, packages are half-installed for a good reason.
    if sysup_apt_busy; then act_no APT_BUSY "Máy đang cài gói khác, thường là Ubuntu tự vá. Hãy thử lại sau ít phút." "Other packages are being installed, usually by Ubuntu itself. Try again in a few minutes."; return 1; fi
    bad=$(sysup_audit)
    if [ -n "$bad" ]; then
        log "dpkg --audit: $bad"
        act_no DPKG_BROKEN "Có gói đang cài dở từ trước. Mở terminal, chạy: sudo dpkg --configure -a, rồi thử lại." \
                           "Some packages were left half-installed. In a terminal run: sudo dpkg --configure -a, then try again."; return 1
    fi
    sysup_look && sysup_room / "$SYSUP_MIN_MB" "ổ hệ thống" "the system disk" || return 1
    if [ -n "$(sysup_kernel)" ] && [ -d /boot ]; then sysup_room /boot "$SYSUP_BOOT_MB" "/boot" "/boot" || return 1; fi
    # Docker restarts with its packages, and that starts the database.
    if sysup_has_docker && ! sysup_no_immich; then act_pre_data || return 1; fi
}

# ---- Plan -----------------------------------------------------------------------
sysup_last_backup() {   # epoch of the last good backup; empty = none seen
    local uuid u d m
    uuid=$(state_get BACKUP_UUID)
    [ -n "$uuid" ] && [ "$(timeout "$(act_left 5)" findmnt -no UUID "$BACKUP_MOUNT" 2>/dev/null)" = "$uuid" ] || return 0
    u=$(backup_status_get uuid)
    if [ "$(backup_status_get result)" = ok ] && [ "${u:-$uuid}" = "$uuid" ]; then to_int "$(backup_status_get time)"; return 0; fi
    while IFS= read -r d; do
        m="$BACKUP_MOUNT/sets/$d/manifest"
        if [[ "$d" =~ ^([0-9]{8})-([0-9]{2})([0-9]{2})([0-9]{2})$ ]] && [ "$(grep -cxE '(db|library|config)=ok' "$m" 2>/dev/null)" = 3 ]; then
            date -d "${BASH_REMATCH[1]} ${BASH_REMATCH[2]}:${BASH_REMATCH[3]}:${BASH_REMATCH[4]}" +%s 2>/dev/null; return 0
        fi
    done < <(ls -1r "$BACKUP_MOUNT/sets" 2>/dev/null)
}

SYSUP_TITLE=()                 # Vietnamese, English
sysup_title() {
    case "$1" in
        ubuntu)    SYSUP_TITLE=("Cài bản vá Ubuntu" "Install Ubuntu updates") ;;
        docker)    SYSUP_TITLE=("Cập nhật Docker" "Update Docker") ;;
        tailscale) SYSUP_TITLE=("Cập nhật Tailscale" "Update Tailscale") ;;
    esac
}
api_plan_system_update() {
    act_plan_limits
    sysup_pre || { act_refuse; return 1; }
    local n sec k p v at min=5; local -a c=() w=()
    n=$(sysup_count "$(sysup_names "$SYSUP_LIST")"); sec=$(count_matches '^Inst .*-security' <<< "$SYSUP_LIST")
    c+=("Cài $n gói, trong đó $sec gói vá bảo mật" "Install $n packages, $sec of them security fixes")
    k=$(sysup_kernel); [ -z "$k" ] || c+=("Có nhân Linux mới: $k" "Includes a new Linux kernel: $k")
    if sysup_has_docker; then
        v=""; for p in docker-ce docker.io; do [ -n "$v" ] || v=$(sysup_short "$(sysup_version "$p")"); done
        c+=("Có cập nhật Docker${v:+ lên $v}" "Includes Docker${v:+ $v}")
        if sysup_no_immich; then w+=("Docker sẽ khởi động lại, các container tạm ngừng khoảng một phút" "Docker restarts, so containers stop for about a minute")
        else w+=("Docker sẽ khởi động lại, Immich tạm ngừng khoảng một phút" "Docker restarts, so Immich is offline for about a minute"); fi
    fi
    if sysup_has_tailscale; then
        v=$(sysup_short "$(sysup_version tailscale)"); c+=("Có cập nhật Tailscale lên $v" "Includes Tailscale $v")
        w+=("Kết nối qua Tailscale sẽ ngắt vài giây. Nếu trang này mở qua Tailscale, việc vẫn chạy tiếp trên máy chủ." "Tailscale connections drop for a few seconds. If you opened this page through Tailscale, the work goes on at the server.")
    fi
    c+=("Giữ nguyên tệp cấu hình bạn đã sửa" "Configuration files you edited are kept" \
        "Không gỡ gói nào, không nâng lên phiên bản Ubuntu khác" "Remove nothing, and stay on this Ubuntu release" \
        "Không đụng tới ảnh và bản sao lưu" "Photos and backups are not touched")
    w+=("Có thể cần khởi động lại máy sau khi cài. Công cụ không tự khởi động lại." "The machine may need a restart afterwards. That is never done by itself.")
    if ! sysup_no_immich; then
        at=$(sysup_last_backup)
        if [ "$(to_int "$at")" -eq 0 ]; then w+=("Chưa thấy bản sao lưu tốt nào. Nên sao lưu trước." "No good backup was found. It is better to back up first.")
        elif [ $(($(date +%s) - at)) -gt $((SYSUP_BACKUP_HOURS * 3600)) ]; then
            w+=("Bản sao lưu tốt gần nhất từ $(act_when "$at"), đã quá $SYSUP_BACKUP_HOURS giờ. Nên sao lưu trước." "The last good backup is from $(act_when "$at"), more than $SYSUP_BACKUP_HOURS hours ago. It is better to back up first."); fi
    fi
    [ "$SYSUP_WHAT" != ubuntu ] || min=10
    sysup_title "$SYSUP_WHAT"
    api_plan_json system.update "${SYSUP_TITLE[@]}" "$(act_arr "${c[@]}")" "$(act_arr "${w[@]}")" "$min"
}

# ---- Run ------------------------------------------------------------------------
api_run_system_update() {
    ev_steps "${ACT_STEP_CHECK[@]}" \
        lists "Làm mới danh sách gói" "Refresh the package lists" "Nguồn gói trả lời, vẫn đủ điều kiện để cài" "The package sources answer, and it is still safe to go ahead" \
        download "Tải các gói" "Download the packages" "Đã tải đủ, chưa cài gì" "All packages are here, nothing is installed yet" \
        install "Cài các gói" "Install the packages" "apt báo đã cài xong" "apt reports that it has finished" \
        verify "Kiểm tra lại" "Check the result" "Không còn gói nào chờ hay cài dở, các dịch vụ chạy lại" "No package waits or is half-installed, the services run again"
    api_locked sysup_run
}

# sysup_apt <file> <apt-get arguments>. Programs that packages start must keep
# neither our locks nor the event stream open. No time limit on purpose: killing
# dpkg half-way does more harm than waiting. A question has no terminal to ask on.
sysup_apt() {
    local f="$1"; shift
    LC_ALL=C NEEDRESTART_SUSPEND=1 UCF_FORCE_CONFFOLD=1 apt_get "$@" > "$f" 2>&1 </dev/null 3>&- 7>&- 9>&-
}
# "Setting up" is the last thing dpkg says about a package.
sysup_ready() { grep -aoE '^Setting up [^ ]+' "$1" 2>/dev/null | sort -u | count_matches .; }
sysup_progress() { local n; n=$(sysup_ready "$1"); [ "$n" -le "$2" ] || n=$2; ev_progress install "$n" "$2" packages; }
sysup_tick_start() {   # like flow_tick_start; flow_tick_stop ends it
    local f="$1" total="$2"
    (
        exec 7>&- 9>&-
        last=""; seen=""
        while kill -0 "$$" 2>/dev/null; do
            line=$(tail -c 4000 "$f" 2>/dev/null | tr '\r' '\n' | sed '/^[[:space:]]*$/d' | tail -n 1 | iconv -c -f utf-8 -t utf-8 | cut -c1-200)
            if [ -n "$line" ] && [ "$line" != "$last" ]; then last="$line"; ev_log "$line"; fi
            n=$(sysup_ready "$f"); if [ "$n" != "$seen" ]; then seen="$n"; sysup_progress "$f" "$total"; fi
            sleep "$FLOW_POLL_SEC" 3>&-
        done
    ) &
    # shellcheck disable=SC2034  # read by flow_tick_stop
    FLOW_TICK_PID=$!
}

# After any change by apt the kept answers are wrong, also after a failed one.
sysup_forget() {
    rm -f -- "${SEC_ROOT:-}/run/izz-immich/apt-sim"
    if declare -F sec_forget_result >/dev/null; then sec_forget_result; fi
}

# What ran before must run again. Sets ACT_VI and ACT_EN when it does not.
SYSUP_RAN=""; SYSUP_PORT=""
sysup_note_running() {
    SYSUP_RAN=""; SYSUP_PORT=$(get_current_port "$APP_DIR" 2>/dev/null) || SYSUP_PORT=""
    if [ "$(act_docker_state)" = up ]; then
        SYSUP_RAN+=" docker"
        if [ -f "$APP_DIR/.env" ] && [ -n "$SYSUP_PORT" ] && act_immich_up "$SYSUP_PORT"; then SYSUP_RAN+=" immich"; fi
    fi
    if type -P tailscale >/dev/null && act_ts_online; then SYSUP_RAN+=" tailscale"; fi
    log "system.update: running before:${SYSUP_RAN:- nothing}"
}
sysup_until() { local i; for ((i = 0; i < SYSUP_TRIES; i++)); do "$@" && return 0; sleep 5; done; return 1; }
sysup_docker_up() { [ "$(act_docker_state)" = up ]; }
sysup_services() {
    local vi="" en=""
    if [[ "$SYSUP_RAN " == *" docker "* ]] && ! sysup_until sysup_docker_up; then
        vi+="Docker chưa chạy lại, nên Immich cũng dừng. Hãy bấm Khởi động Docker. "; en+="Docker is not running again, so Immich is stopped too. Press Start Docker. "
    elif [[ "$SYSUP_RAN " == *" immich "* ]]; then
        firewall_sync_after_compose >>"$LOG_FILE" 2>&1 || ev_log "$(t 'Chưa đồng bộ được tường lửa, sẽ tự thử lại' 'Firewall not synchronised yet, it will be retried')"
        if ! act_wait_immich "$SYSUP_PORT" 60 || ! act_settle "$SYSUP_PORT"; then
            act_why; vi+="Immich chưa chạy ổn lại. Hãy bấm Khởi động Immich. $ACT_VI "; en+="Immich is not working again yet. Press Start Immich. $ACT_EN "
        elif act_looks_empty "$SYSUP_PORT"; then
            vi+="Immich đang chạy với database trống. ĐỪNG tạo tài khoản mới. Mở terminal, chạy: sudo izz-immich. "
            en+="Immich is running on an empty database. Do NOT create an account. In a terminal run: sudo izz-immich. "
        fi
    fi
    if [[ "$SYSUP_RAN " == *" tailscale "* ]] && ! sysup_until act_ts_online; then
        vi+="Tailscale chưa kết nối lại. Hãy bấm Kết nối Tailscale. "; en+="Tailscale is not connected again. Press Connect Tailscale. "
    fi
    ACT_VI="${vi% }"; ACT_EN="${en% }"
    [ -z "$vi" ]
}

sysup_half() {   # what to do when dpkg has half-installed packages, else nothing
    [ -z "$(sysup_audit)" ] && return 1
    ACT_VI="Có gói cài dở. Mở terminal, chạy: sudo dpkg --configure -a, rồi bấm cập nhật lại."
    ACT_EN="Some packages are half-installed. In a terminal run: sudo dpkg --configure -a, then start the update again."
}

sysup_run() {
    local out="$WORK_DIR/apt.log" docker_said=no old_lists=no names total before after left vi="" en="" more_vi="" more_en=""
    ev_step check run
    apt_wait >>"$LOG_FILE" 2>&1
    sysup_pre || { act_stop check; return 1; }
    sysup_has_docker && docker_said=yes
    sysup_note_running
    ev_step check ok

    ev_step lists run
    if ! sysup_apt "$out" update; then
        act_tail_log "$out"
        act_fail lists failed "Không làm mới được danh sách gói" "The package lists could not be refreshed" \
            "Chưa cài gì. Xem các dòng cuối: thường do mất mạng hoặc một nguồn gói bị lỗi." "Nothing was installed. See the last lines: the network or one package source is the usual cause."
        return 1
    fi
    # apt-get update ends with 0 even when it had to keep an old list.
    if grep -qE '^W: (Some index files failed|Failed to fetch)' "$out"; then act_tail_log "$out" 3; old_lists=yes; fi
    sysup_forget
    sysup_pre || { act_stop lists; return 1; }
    # The plan has not said that Immich would stop: the owner decides again.
    if sysup_has_docker && [ "$docker_said" = no ]; then
        act_no LIST_CHANGED "Vừa có thêm bản cập nhật Docker, cài sẽ làm Immich tạm ngừng. Chưa cài gì. Hãy bấm lại để xem kế hoạch mới." \
                            "A Docker update has just appeared, and installing it stops Immich for a moment. Nothing was installed. Start again to see the new plan."
        act_stop lists; return 1
    fi
    names=$(sysup_names "$SYSUP_LIST"); total=$(sysup_count "$names"); before=$SYSUP_WAITING
    log "system.update $SYSUP_WHAT: $(tr '\n' ' ' <<< "$names")"
    ev_step lists ok

    ev_step download run
    # Asked again, apt names the address of every file it still lacks.
    if ! sysup_apt "$out" "${SYSUP_OPTS[@]}" --download-only "${SYSUP_CMD[@]}" \
       || ! left=$(LC_ALL=C timeout 120 apt-get -qq --print-uris "${SYSUP_OPTS[@]}" "${SYSUP_CMD[@]}" 2>>"$LOG_FILE") || grep -q "^'http" <<< "$left"; then
        act_tail_log "$out"
        act_fail download failed "Chưa tải đủ các gói" "The packages could not be downloaded" \
            "Chưa cài gì. Kiểm tra mạng và dung lượng ổ rồi thử lại." "Nothing was installed. Check the network and the free space, then try again."
        return 1
    fi
    ev_step download ok

    ev_step install run
    : > "$out"; sysup_tick_start "$out" "$total"
    sysup_apt "$out" "${SYSUP_OPTS[@]}" "${SYSUP_CMD[@]}"; left=$?
    flow_tick_stop
    sysup_progress "$out" "$total"; sysup_forget
    if [ "$left" -ne 0 ]; then
        act_tail_log "$out" 8
        if sysup_half; then vi="$ACT_VI"; en="$ACT_EN"
        else vi="Có thể mới cài được một phần. Xem các dòng cuối rồi thử lại."; en="Only some packages may be installed. See the last lines, then try again."; fi
        sysup_services || { vi+=" $ACT_VI"; en+=" $ACT_EN"; }
        act_fail install failed "Cài chưa xong" "The installation did not finish" "$vi" "$en"; return 1
    fi
    act_tail_log "$out" 2
    ev_step install ok

    ev_step verify run
    if sysup_half; then vi="$ACT_VI "; en="$ACT_EN "; fi
    if after=$(sysup_sim upgrade --with-new-pkgs); then
        after=$(sysup_names "$after"); left=$(grep -Fxf <(printf '%s\n' "$names") <<< "$after" | head -8 | paste -sd' ')
        ev_measure "Gói chờ cài" "Packages waiting" "$before" "$(sysup_count "$after")"
        [ -z "$left" ] || { vi+="Vẫn chờ cài: $left. Hãy thử lại. "; en+="Still waiting: $left. Try again. "; }
    else vi+="apt không trả lời nên chưa kiểm được. "; en+="apt gave no answer, so it could not be checked. "; fi
    sysup_services || { vi+="$ACT_VI"; en+="$ACT_EN"; }
    if [ -n "$vi" ]; then act_fail verify verify_failed "Đã cài nhưng kiểm tra chưa đạt" "Installed, but the check did not pass" "${vi% }" "${en% }"; return 1; fi
    ev_step verify ok

    vi="Đã cài $total gói."; en="$total packages were installed."
    case "$SYSUP_RAN " in
        *" immich "*) vi+=" Immich đang chạy."; en+=" Immich is running." ;;
        *" docker "*) vi+=" Docker đang chạy."; en+=" Docker is running." ;;
    esac
    [ "$old_lists" = no ] || { vi+=" Một nguồn gói không trả lời, có thể còn bản cập nhật chưa thấy."; en+=" One package source did not answer, so some updates may not be listed yet."; }
    sysup_reboot_needed && { more_vi=" Cần khởi động lại máy để bản vá có tác dụng. Khi không có việc gì đang chạy, chạy: sudo reboot"; more_en=" A restart is needed for the updates to take effect. When nothing else is running, run: sudo reboot"; }
    ev_result succeeded "Đã cập nhật xong" "The update is installed" "$vi$more_vi" "$en$more_en"
}
sysup_reboot_needed() {
    local -a found=()
    declare -F sec_reboot_issue >/dev/null || return 1
    sec_reboot_issue found
    [[ "${found[*]-}" == *'"code":"REBOOT_REQUIRED",'* ]]
}
