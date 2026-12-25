# shellcheck shell=bash
# =============================================================================
#  SECURITY CHECK (plan M9) — read-only, defensive, on the owner's own machine.
#
#    sec_patch_json       JSON list of Issues: PATCHES_PENDING, REBOOT_REQUIRED
#    sec_signs_json       JSON list of Issues: SIGNS_OF_INTRUSION
#    sec_verdict <json>   normal | review | suspicious
#    sec_report           the same, for a terminal
#    sec_baseline_save    remember how the machine looks now ("force" to override)
#    sec_own_begin/end    keep what this tool itself installs in between out of the alarms
#
#  A check that cannot measure adds a *_UNKNOWN issue. Nothing here ever says
#  the machine is clean: a compromised root can hide from every one of these.
# =============================================================================
SEC_REPORT_SECS=150               # the whole report
SEC_ROOT=""                       # prefix for /etc, /proc, ... (tests only)
# Minimum safe versions, from the security review of 2026-12-23. They go out of
# date: after SEC_FLOOR_EXPIRES "above the floor" no longer means "patched".
SEC_FLOOR_AS_OF="2026-12-23"
SEC_FLOOR_EXPIRES="2027-03-23"
SEC_FLOOR_DOCKER="29.10.2"
SEC_FLOOR_TAILSCALE="1.104.4"

sec_to() { timeout 8 "$@"; }      # a hung daemon must not hang the collector

sec_lt() { [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -1)" = "$1" ]; }

sec_item() {   # sec_item "label vi" "label en" value
    printf '{"label":%s,"value":%s}' "$(j_t "$1" "$2")" "$(j_str "$3")"
}
sec_join() { local IFS=,; printf '%s' "$*"; }

# sec_issue code severity security title_vi title_en summary_vi summary_en why_vi why_en guide_vi guide_en command evidence_json
sec_issue() {
    printf '{"code":%s,"severity":%s,"part":"system","title":%s,"summary":%s,"why":%s,"evidence":[%s],"blocked_by":[],"action":null,"guide":{"text":%s,"command":%s},"security":%s,"tech":""}' \
        "$(j_str "$1")" "$(j_str "$2")" "$(j_t "$4" "$5")" "$(j_t "$6" "$7")" "$(j_t "$8" "$9")" \
        "${13}" "$(j_t "${10}" "${11}")" "$(j_str "${12}")" "$3"
}

# ---- Patches -----------------------------------------------------------------
# Simulated upgrade, no lock and no network. Cached: it takes seconds and the
# collector asks every 30 s.
sec_apt_sim() {
    local dir="$SEC_ROOT/run/izz-immich" cache out
    cache="$dir/apt-sim"
    if [ -f "$cache" ] && [ -n "$(find "$cache" -mmin -60 2>/dev/null)" ] \
       && ! [ "$SEC_ROOT/var/lib/dpkg/status" -nt "$cache" ] \
       && ! [ "$SEC_ROOT/var/lib/apt/periodic/update-success-stamp" -nt "$cache" ]; then
        cat "$cache"; return 0
    fi
    out=$(LC_ALL=C sec_to apt-get -s -o Debug::NoLocking=true upgrade --with-new-pkgs 2>/dev/null) || return 1
    [ -d "$dir" ] && printf '%s\n' "$out" > "$cache" 2>/dev/null
    printf '%s\n' "$out"
}

sec_apt_lists_fresh() {
    local f="$SEC_ROOT/var/lib/apt/periodic/update-success-stamp"
    [ -e "$f" ] || f="$SEC_ROOT/var/lib/apt/lists"
    [ -e "$f" ] && [ -n "$(find "$f" -maxdepth 0 -mtime -7 2>/dev/null)" ]
}

sec_patch_json() {
    local -a ev=() unk=() out=()
    local v sim n=0 nsec=0 security=false

    if command -v docker >/dev/null 2>&1; then
        # Ubuntu's own docker.io backports fixes without raising the version.
        if [ "$(dpkg-query -W -f='${Status}' docker.io 2>/dev/null)" = "install ok installed" ]; then
            unk+=("$(sec_item 'Docker của Ubuntu (docker.io): không so được phiên bản' 'Ubuntu docker.io: version cannot be compared' docker.io)")
        else
            v=$(sec_to docker version --format '{{.Server.Version}}' 2>/dev/null) || v=""
            v="${v%%[-+~]*}"
            if ! [[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
                unk+=("$(sec_item 'Không đọc được phiên bản Docker' 'Could not read the Docker version' docker)")
            elif sec_lt "$v" "$SEC_FLOOR_DOCKER"; then
                ev+=("$(sec_item "Docker (cần từ $SEC_FLOOR_DOCKER)" "Docker (needs $SEC_FLOOR_DOCKER or later)" "$v")"); security=true
            fi
        fi
    fi
    if command -v tailscale >/dev/null 2>&1; then
        v=$(sec_to tailscale version 2>/dev/null | head -1) || v=""
        v="${v%%[-+~]*}"
        if ! [[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
            unk+=("$(sec_item 'Không đọc được phiên bản Tailscale' 'Could not read the Tailscale version' tailscale)")
        elif sec_lt "$v" "$SEC_FLOOR_TAILSCALE"; then
            ev+=("$(sec_item "Tailscale (cần từ $SEC_FLOOR_TAILSCALE)" "Tailscale (needs $SEC_FLOOR_TAILSCALE or later)" "$v")"); security=true
        fi
    fi
    if [[ "$(date +%F)" > "$SEC_FLOOR_EXPIRES" ]]; then
        unk+=("$(sec_item 'Bảng phiên bản tối thiểu đã quá hạn, hãy cập nhật izz-immich' 'The minimum-version table has expired, update izz-immich' "$SEC_FLOOR_AS_OF")")
    fi

    if ! command -v apt-get >/dev/null 2>&1 || ! sim=$(sec_apt_sim); then
        unk+=("$(sec_item 'Không hỏi được apt' 'apt did not answer' apt-get)")
    else
        n=$(grep -c '^Inst ' <<< "$sim")
        nsec=$(grep -c '^Inst .*-security' <<< "$sim")
        if [ "$n" -gt 0 ]; then
            ev+=("$(sec_item 'Gói Ubuntu chờ vá' 'Ubuntu packages waiting' "$n")")
            ev+=("$(sec_item 'Trong đó là vá bảo mật' 'Of these, security fixes' "$nsec")")
            [ "$nsec" -gt 0 ] && security=true
        fi
        sec_apt_lists_fresh \
            || unk+=("$(sec_item 'Danh sách gói cũ hơn 7 ngày (chạy: sudo apt update)' 'Package lists are older than 7 days (run: sudo apt update)' apt)")
    fi

    if [ "${#ev[@]}" -gt 0 ]; then
        out+=("$(sec_issue PATCHES_PENDING warning "$security" \
            'Có bản vá chưa cài' 'Updates are waiting' \
            'Một số phần mềm trên máy đang cũ.' 'Some software on this machine is out of date.' \
            'Lỗi đã công bố có thể bị lợi dụng.' 'Published flaws can be exploited.' \
            'Sao lưu trước, rồi chạy lệnh trong terminal.' 'Back up first, then run the command in a terminal.' \
            'sudo apt update && sudo apt upgrade' "$(sec_join "${ev[@]}")")")
    fi
    if [ "${#unk[@]}" -gt 0 ]; then
        out+=("$(sec_issue PATCHES_PENDING_UNKNOWN info false \
            'Không rõ đã vá đủ chưa' 'Patch level unknown' \
            'Có mục không kiểm được.' 'Some checks could not run.' \
            'Không kiểm được thì không thể nói là ổn.' 'If something was not checked, it cannot be reported as fine.' \
            'Xem từng mục bên dưới.' 'See the items below.' 'sudo apt update' "$(sec_join "${unk[@]}")")")
    fi

    sec_reboot_issue out
    printf '[%s]\n' "$(sec_join ${out[@]+"${out[@]}"})"
}

# Two independent measurements: Ubuntu's flag file (needs a helper package to
# be written) and the newest installed kernel against the running one.
sec_reboot_issue() {
    local -n _out="$1"
    local why="" running newest="" f
    if [ -e "$SEC_ROOT/run/reboot-required" ] || [ -e "$SEC_ROOT/var/run/reboot-required" ]; then why="reboot-required"; fi
    running=$(uname -r)
    for f in "$SEC_ROOT"/boot/vmlinuz-*; do
        [ -e "$f" ] && newest=$(printf '%s\n%s\n' "$newest" "${f##*/vmlinuz-}" | sort -V | tail -1)
    done
    [ -n "$newest" ] && sec_lt "$running" "$newest" && why="kernel $running -> $newest"
    if [ -n "$why" ]; then
        _out+=("$(sec_issue REBOOT_REQUIRED warning true \
            'Cần khởi động lại máy' 'Restart needed' \
            'Bản vá đã cài nhưng chưa chạy.' 'An update is installed but not running yet.' \
            'Phần cũ vẫn chạy cho tới khi khởi động lại.' 'The old code keeps running until a restart.' \
            'Khởi động lại khi không có việc gì đang chạy.' 'Restart when nothing else is running.' \
            'sudo reboot' "$(sec_item 'Lý do' 'Reason' "$why")")")
    elif [ -z "$newest" ]; then
        _out+=("$(sec_issue REBOOT_REQUIRED_UNKNOWN info false \
            'Không rõ có cần khởi động lại không' 'Unknown whether a restart is needed' \
            'Không thấy danh sách nhân đã cài.' 'The installed kernels could not be listed.' \
            'Không đo được.' 'It could not be measured.' 'Không cần làm gì ngay.' 'Nothing to do right now.' '' \
            "$(sec_item 'Nhân đang chạy' 'Running kernel' "$running")")")
    fi
}

# ---- Things compared with the baseline ----------------------------------------
# Each collector prints "kind<TAB>name<TAB>fingerprint" and returns 1 when it
# could not look, so "nothing found" and "could not look" stay different.
sec_homes() {
    awk -F: '$6 ~ /^\// && $6 != "/" && $6 != "/nonexistent" {print $6}' "$SEC_ROOT/etc/passwd" 2>/dev/null | sort -u
}
# These files belong to other accounts, who may put anything there. A pipe never
# ends and a sparse file has terabytes: both would stop the measurements for ever.
SEC_FILE_MAX=1048576
SEC_PART_SECS=25                  # for all key files, or all jobs, together
# The text of a small ordinary file; 1 = not readable, 3 = not such a file.
# The program that opens it runs under timeout: it may turn into a pipe meanwhile.
sec_read() {
    [ -f "$1" ] && [ "$(stat -Lc %s -- "$1" 2>/dev/null || echo 0)" -le "$SEC_FILE_MAX" ] || return 3
    timeout -k 1 5 head -c "$((SEC_FILE_MAX + 1))" -- "$1" 2>/dev/null
}
sec_file_line() {   # sec_file_line <kind> <file>
    local sum name kind="$1" rc
    # A name with a line break could write a line of its own.
    name="${2#"$SEC_ROOT"}"; name="${name//[$'\t\r\n']/?}"
    if [ -L "$2" ]; then sum="-> $(readlink -- "$2")"; sum="${sum//[$'\t\r\n']/?}"
    else
        sum=$(set -o pipefail; sec_read "$2" | sha256sum); rc=$?; sum="${sum%% *}"
        case "$rc" in
            0) ;;
            3) kind=odd; sum=- ;;       # never part of a baseline, so it is always shown
            *) return 1 ;;
        esac
    fi
    printf '%s\t%s\t%s\n' "$kind" "$name" "$sum"
}
sec_collect_keys() {
    local h f rc=0
    [ -r "$SEC_ROOT/etc/passwd" ] || return 1
    while IFS= read -r h; do
        for f in "$SEC_ROOT$h/.ssh/authorized_keys" "$SEC_ROOT$h/.ssh/authorized_keys2"; do
            [ -e "$f" ] || [ -L "$f" ] || continue
            sec_file_line key "$f" || rc=1
        done
    done < <(sec_homes)
    return "$rc"
}
sec_collect_auto() {
    local d f h rc=0
    local -a dirs=()
    [ -d "$SEC_ROOT/etc/systemd/system" ] || return 1
    for d in /etc/systemd/system /usr/local/lib/systemd/system /etc/cron.d /etc/cron.hourly /etc/cron.daily \
             /etc/cron.weekly /etc/cron.monthly /var/spool/cron/crontabs; do
        [ -d "$SEC_ROOT$d" ] && dirs+=("$SEC_ROOT$d")
    done
    while IFS= read -r h; do
        [ -d "$SEC_ROOT$h/.config/systemd/user" ] && dirs+=("$SEC_ROOT$h/.config/systemd/user")
    done < <(sec_homes)
    [ -f "$SEC_ROOT/etc/crontab" ] && { sec_file_line auto "$SEC_ROOT/etc/crontab" || rc=1; }
    # snapd adds and removes snap-<name>-<revision>.mount with every refresh. A
    # mount unit cannot run a program, so these names would only be false alarms.
    while IFS= read -r -d '' f; do
        sec_file_line auto "$f" || rc=1
    done < <(find "${dirs[@]}" \( -type f -o -type l \) ! -name 'snap-*.mount' -print0 2>/dev/null)
    return "$rc"
}
# Ports reachable from outside. Loopback and Tailscale's own addresses (which it
# picks at random) are left out. So are UDP ports that programs open as clients
# or to look around at home (a browser does it all day); the rest by program only.
sec_collect_ports() {
    local raw proto state rq sq addr peer users host port prog
    raw=$(sec_to ss -Htulnp 2>/dev/null) || return 1
    while read -r proto state rq sq addr peer users; do
        [ -n "$addr" ] || continue
        host="${addr%:*}"; port="${addr##*:}"
        [[ "$host" =~ ^(127\.|\[::1\]|\[::ffff:127\.|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.|\[fd7a:115c:a1e0) ]] && continue
        prog="?"; [[ "$users" =~ \(\(\"([^\"]+)\" ]] && prog="${BASH_REMATCH[1]}"
        if [ "$proto" = udp ]; then
            case "$port" in 68|546|1900|5353|5355) continue ;; esac
            [[ "$port" =~ ^[0-9]+$ ]] && [ "$port" -ge 32768 ] && continue
            port="*"
        fi
        printf 'port\t%s %s %s\t-\n' "$proto" "$port" "$prog"
    done <<< "$raw" | sort -u
}

sec_baseline_file() { printf '%s/security-baseline' "$STATE_DIR"; }

sec_baseline_save() {
    local force="${1:-}" tmp f body part
    f=$(sec_baseline_file)
    echo "$(t 'LƯU Ý: mốc lập trên máy đang bị nghi ngờ là vô giá trị. Chỉ lập mốc ngay sau khi cài sạch, và giữ một bản ngoài máy.' \
              'NOTE: a baseline taken on a suspect machine is worthless. Take it right after a clean install and keep a copy elsewhere.')"
    sec_scan_now
    if [ "${#SEC_CRIT[@]}" -gt 0 ] && [ "$force" != force ]; then
        say_bad "$(t 'Máy đang có dấu hiệu đáng ngờ. KHÔNG lưu mốc.' 'The machine shows suspicious signs. Baseline NOT saved.')"
        return 1
    fi
    body=""
    for part in keys auto ports; do
        part=$(api_limit "$SEC_PART_SECS" "sec_collect_$part") || { say_bad "$(t 'Không đọc đủ thông tin. KHÔNG lưu mốc.' 'Could not read everything. Baseline NOT saved.')"; return 1; }
        body+="$(grep -v $'^odd\t' <<< "$part")"$'\n'
    done
    tmp=$(mktemp "$f.XXXXXX") || return 1
    if ! { printf '# izz-immich security baseline %s\n%s' "$(date '+%F %T')" "$body" > "$tmp" \
           && chmod 600 "$tmp" && mv -f "$tmp" "$f" && grep -q '^# izz-immich security baseline' "$f"; }; then
        rm -f "$tmp"; say_bad "$(t 'Không ghi được mốc' 'Could not write the baseline')"; return 1
    fi
    sec_forget_result
    say_ok "$(t "Đã lưu mốc: $f" "Baseline saved: $f")"
}

# ---- What this tool installs itself ---------------------------------------------
# Turning on backup or Tailscale from the page adds services. Without this the
# page would then warn about its own work. Only these fixed names, and only when
# they were as expected BEFORE the work: a unit of ours that somebody else
# changed keeps its warning.
SEC_OWN_UNIT='(izz-immich-(web|web-taken|helper|collector|backup|telegram|firewall-sync|job@|plan@)|izz-rollback|docker|containerd|tailscaled|smartmontools|smartd)\.(service|socket|timer)'
sec_own_lines() {   # today's lines of our own files and of the port of Immich
    local port; port=$(get_current_port "${APP_DIR:-$(state_get APP_DIR)}" 2>/dev/null) || port=""
    { api_limit "$SEC_PART_SECS" sec_collect_auto && api_limit "$SEC_PART_SECS" sec_collect_ports; } \
        | grep -E $'^(auto\t/etc/systemd/system/([a-z.-]+\\.(wants|requires)/)?'"$SEC_OWN_UNIT"$'(\\.d/izz-immich(-dns)?\\.conf)?\t|port\ttcp '"${port:-0}"$' docker-proxy\t)'
    [ "${PIPESTATUS[0]}" = 0 ]
}
sec_own_names() { cut -f1,2 | sort -u; }
SEC_OWN_SKIP=""; SEC_OWN_READY=false
sec_own_begin() {
    local now f; f=$(sec_baseline_file)
    SEC_OWN_READY=false
    [ -r "$f" ] && now=$(sec_own_lines) || return 0
    SEC_OWN_SKIP=$(grep -Fxv -f "$f" <<< "$now" | sec_own_names)
    SEC_OWN_READY=true
}
sec_own_end() {
    local now f tmp names; f=$(sec_baseline_file)
    [ "$SEC_OWN_READY" = true ] && [ -r "$f" ] || return 0
    now=$(sec_own_lines) || return 0
    now=$(grep -Fxv -f "$f" <<< "$now" | grep .) || return 0        # nothing new
    names=$(sec_own_names <<< "$now" | grep -Fxv -f <(printf '%s\n' "$SEC_OWN_SKIP" | grep .)) || return 0
    tmp=$(mktemp "$f.XXXXXX") || return 1
    if awk -F'\t' 'FILENAME == ARGV[1] { own[$1 FS $2]; next }
                    FILENAME == ARGV[2] { if (!(($1 FS $2) in own)) print; next }
                    ($1 FS $2) in own' <(echo "$names") "$f" <(echo "$now") > "$tmp" \
       && chmod 600 "$tmp" && grep -q '^# izz-immich security baseline' "$tmp" && mv -f "$tmp" "$f"; then
        log "security baseline: recorded our own changes: $(cut -f2 <<< "$names" | tr '\n' ' ')"
        sec_forget_result; return 0
    fi
    rm -f -- "$tmp"; return 1
}
# The last result is kept for minutes; after a change here it is out of date.
sec_forget_result() { [ -z "${ISS_RUN_DIR:-}" ] || rm -f -- "$ISS_RUN_DIR/packages"; }

# ---- Signs --------------------------------------------------------------------
sec_crit() { SEC_CRIT+=("$(sec_item "$1" "$2" "$3")"); }
sec_warn() { SEC_WARN+=("$(sec_item "$1" "$2" "$3")"); }
sec_unk()  { SEC_UNK+=("$(sec_item "$1" "$2" "$3")"); }

# After an update, services such as dbus go on with the old file until the next
# restart of the machine; REBOOT_REQUIRED tells about that. So a deleted program
# is no sign when a package has put a new one, which only root can change, in
# the same place.
sec_updated() {
    local f="$SEC_ROOT$1"
    [[ "$1" == /usr/* ]] && [ -f "$f" ] && [ ! -L "$f" ] && [ -z "$(find "$f" \( ! -uid 0 -o -perm /022 \) 2>/dev/null)" ] || return 1
    sec_to dpkg-query -S "$1" >/dev/null 2>&1 || sec_to dpkg-query -S "${1#/usr}" >/dev/null 2>&1
}

# Signs that need no baseline.
sec_scan_now() {
    SEC_CRIT=(); SEC_WARN=(); SEC_UNK=()
    local u line pid exe seen=0 ids name img priv mounts raw proto state rq sq addr peer users

    if [ -r "$SEC_ROOT/etc/passwd" ]; then
        while IFS= read -r u; do
            sec_crit 'Tài khoản khác có toàn quyền (UID 0)' 'Another account with full rights (UID 0)' "$u"
        done < <(awk -F: '$3 == 0 && $1 != "root" {print $1}' "$SEC_ROOT/etc/passwd")
    else sec_unk 'Không đọc được danh sách tài khoản' 'Could not read the account list' /etc/passwd; fi

    if [ -e "$SEC_ROOT/etc/ld.so.preload" ]; then
        if line=$(sec_read "$SEC_ROOT/etc/ld.so.preload"); then
            line=$(grep -vE '^[[:space:]]*(#|$)' <<< "$line" | tr '\n' ' ')
            [ -n "$line" ] && sec_crit 'Thư viện bị chèn vào mọi chương trình (ld.so.preload)' 'Library loaded into every program (ld.so.preload)' "$line"
        else sec_unk 'Không đọc được ld.so.preload' 'Could not read ld.so.preload' /etc/ld.so.preload; fi
    fi

    # Kernel threads have an empty link. Upgrades leave "(deleted)" programs
    # behind, so that alone is "look", while /tmp is "suspicious".
    while IFS=$'\t' read -r pid exe; do
        [ -n "$exe" ] || continue
        seen=$((seen + 1)); pid="${pid%/exe}"; pid="${pid##*/}"
        case "$exe" in
            /tmp/*|/var/tmp/*|/dev/shm/*) sec_crit 'Chương trình chạy từ thư mục tạm' 'Program running from a temporary folder' "pid $pid: $exe" ;;
            *" (deleted)") sec_updated "${exe% (deleted)}" || sec_warn 'Chương trình chạy từ tệp đã xoá' 'Program running from a deleted file' "pid $pid: $exe" ;;
        esac
    done < <(find "$SEC_ROOT/proc" -maxdepth 2 -name exe -path '*/[0-9]*/exe' -printf '%p\t%l\n' 2>/dev/null)
    [ "$seen" -gt 0 ] || sec_unk 'Không xem được các tiến trình' 'Could not inspect processes' /proc

    if raw=$(sec_to ss -Htulnp 2>/dev/null); then
        while read -r proto state rq sq addr peer users; do
            case "${addr##*:}" in 2375|2376) ;; *) [[ "$users" == *'"dockerd"'* ]] && [ "$proto" = tcp ] || continue ;; esac
            if [[ "$addr" =~ ^(127\.|\[::1\]) ]]; then sec_warn 'Docker API mở trên máy này' 'Docker API open on this machine' "$addr"
            else sec_crit 'Docker API mở ra mạng' 'Docker API exposed to the network' "$addr"; fi
        done <<< "$raw"
    else sec_unk 'Không xem được cổng đang nghe' 'Could not list listening ports' ss; fi

    command -v docker >/dev/null 2>&1 || return 0
    if ! ids=$(sec_to docker ps -q 2>/dev/null); then
        sec_unk 'Docker không trả lời nên chưa kiểm container' 'Docker did not answer, containers not checked' docker; return 0
    fi
    [ -n "$ids" ] || return 0
    # shellcheck disable=SC2086
    if ! raw=$(sec_to docker inspect --format '{{.Name}}|{{.Config.Image}}|{{.HostConfig.Privileged}}|{{range .Mounts}}{{.Source}},{{end}}' $ids 2>/dev/null); then
        sec_unk 'Không đọc được cấu hình container' 'Could not inspect containers' docker; return 0
    fi
    while IFS='|' read -r name img priv mounts; do
        [ -n "$name" ] || continue
        img="${img#docker.io/}"
        [[ "$img" =~ ^(ghcr\.io/immich-app/|(ghcr\.io/)?henrygd/beszel(-agent)?([:@]|$)|(ghcr\.io/)?fnsys/dockhand([:@]|$)) ]] && continue
        if [ "$priv" = true ]; then sec_crit 'Container đặc quyền lạ' 'Unknown privileged container' "$name ($img)"
        elif [[ ",$mounts" == *,/,* ]]; then sec_crit 'Container lạ gắn toàn bộ ổ hệ thống' 'Unknown container has access to the whole system disk' "$name ($img)"
        elif [[ "$mounts" == *docker.sock* ]]; then sec_warn 'Container lạ điều khiển được Docker' 'Unknown container can control Docker' "$name ($img)"; fi
    done <<< "$raw"
}

# Added or changed since the baseline.
sec_scan_baseline() {
    local f part now line kind name sum
    f=$(sec_baseline_file)
    if ! { [ -r "$f" ] && grep -q '^# izz-immich security baseline' "$f"; }; then
        sec_unk 'Chưa có mốc so sánh nên chưa biết gì mới' 'No baseline yet, so new items cannot be told apart' sec_baseline_save
        return
    fi
    for part in keys auto ports; do
        if ! now=$(api_limit "$SEC_PART_SECS" "sec_collect_$part"); then
            sec_unk 'Không so được với mốc' 'Could not compare with the baseline' "$part"; continue
        fi
        while IFS=$'\t' read -r kind name sum; do
            case "$kind" in
                key)  sec_warn 'Khoá SSH (authorized_keys) mới hoặc đã đổi' 'New or changed SSH keys (authorized_keys)' "$name" ;;
                auto) sec_warn 'Dịch vụ, hẹn giờ hoặc cron mới hoặc đã đổi' 'New or changed service, timer or cron job' "$name" ;;
                odd)  sec_warn 'Không phải tệp thường hoặc lớn quá 1 MB, nên không đọc' 'Not an ordinary file, or larger than 1 MB, so it was not read' "$name" ;;
                port) sec_warn 'Cổng nghe mới' 'New listening port' "$name" ;;
            esac
        done < <(grep -Fxv -f "$f" <<< "$now")
    done
}

sec_signs_json() {
    local -a out=() ev=()
    local sev=warning title_vi='Có thứ cần xem' title_en='Something to look at' cmd="sudo izz-immich web review"
    sec_scan_now
    sec_scan_baseline
    ev=(${SEC_CRIT[@]+"${SEC_CRIT[@]}"} ${SEC_WARN[@]+"${SEC_WARN[@]}"})
    if [ "${#ev[@]}" -gt 0 ]; then
        if [ "${#SEC_CRIT[@]}" -gt 0 ]; then sev=critical; cmd=""; title_vi='Có dấu hiệu đáng ngờ'; title_en='Suspicious signs'; fi
        out+=("$(sec_issue SIGNS_OF_INTRUSION "$sev" true "$title_vi" "$title_en" \
            "Thấy ${#ev[@]} mục khác thường." "${#ev[@]} unusual items found." \
            'Có thể do bạn tự làm, cũng có thể do người khác.' 'You may have made these changes, or someone else did.' \
            "Đừng xoá gì. Nếu không phải bạn làm: rút mạng, giữ nguyên máy, nhờ người hiểu kỹ thuật.${cmd:+ Nếu mọi mục đều do bạn làm, chạy lệnh này để công cụ ghi nhớ.}" \
            "Delete nothing. If this was not you: unplug the network, leave the machine as it is, and ask someone technical for help.${cmd:+ If every item is your own work, run this so that the tool remembers it.}" \
            "$cmd" "$(sec_join "${ev[@]:0:40}")")")
    fi
    if [ "${#SEC_UNK[@]}" -gt 0 ]; then
        cmd=""; [ -e "$(sec_baseline_file)" ] || cmd="sudo izz-immich web review"
        out+=("$(sec_issue SIGNS_OF_INTRUSION_UNKNOWN info false \
            'Chưa kiểm được đủ' 'Check incomplete' \
            'Có mục không kiểm được.' 'Some checks could not run.' \
            'Không kiểm được thì không thể nói là bình thường.' 'If something was not checked, it cannot be reported as normal.' \
            'Xem từng mục. Mốc so sánh chỉ lập trên máy bạn tin là sạch.' 'See each item. Only take a baseline on a machine you trust.' \
            "$cmd" "$(sec_join "${SEC_UNK[@]}")")")
    fi
    printf '[%s]\n' "$(sec_join ${out[@]+"${out[@]}"})"
}

# Reads only the fixed code/severity fields; quotes inside text are escaped, so
# file names cannot forge them.
sec_verdict() {
    case "$1" in
        *'"code":"SIGNS_OF_INTRUSION","severity":"critical"'*) echo suspicious ;;
        "[]") echo normal ;;
        *) echo review ;;
    esac
}

SEC_VERDICT=unknown               # what the last sec_report showed; unknown: it could not check
sec_report() {
    local j rc
    SEC_VERDICT=unknown
    j=$(api_limit "$SEC_REPORT_SECS" sec_signs_json); rc=$?
    if [ "$rc" -ne 0 ] || [[ "$j" != '['*']' ]]; then
        t 'Kết quả: KHÔNG RÕ. Phần kiểm tra không trả lời hoặc hết giờ.' 'Result: UNKNOWN. The check did not answer or ran out of time.'; echo ""
        return 1
    fi
    SEC_VERDICT=$(sec_verdict "$j")
    case "$SEC_VERDICT" in
        suspicious) t 'Kết quả: ĐÁNG NGỜ' 'Result: SUSPICIOUS' ;;
        review)     t 'Kết quả: CẦN XEM' 'Result: NEEDS A LOOK' ;;
        normal)     t 'Kết quả: bình thường trong các mục đã kiểm' 'Result: normal for the items checked' ;;
    esac
    echo ""
    t 'Kết quả này không chứng minh máy sạch: kẻ chiếm được quyền root có thể che giấu.' \
      'This does not prove the machine is clean: an intruder with root can hide.'
    echo ""
    python3 -I -c '
import json, sys
k = sys.argv[1]
for i in json.loads(sys.argv[2]):
    for e in i["evidence"]:
        print("  - %s: %s" % (e["label"][k], repr(e["value"])[1:-1]))
' "${LANG_UI:-vi}" "$j"
}
