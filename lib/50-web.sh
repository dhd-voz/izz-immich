# shellcheck shell=bash
# =============================================================================
#  CONTROL PANEL — sudo izz-immich web <command>
#
#    install [--port N]   unpack, start, CHECK the page, print code + ssh line
#    pair                 new one-time code for a phone or computer
#    status               what is really running, 0 only if everything is fine
#    off | on             close / open the page (backup and alerts keep running);
#                         while off, the port shows only a notice and stays ours
#    tailscale [off]      https://<machine>.<tailnet>:10443
#    pin-reset            set or replace the 6-digit PIN
#    review               look at unusual signs, remember the machine as it is now
#    remove               take the page off this machine, keep its history
#
#  /opt/izz-immich/releases/<version>/{web,units}   one folder per release
#  /opt/izz-immich/current -> releases/<version>    switched atomically
#  /opt/izz-immich/web     -> current/web           the path used by the units
#
#  Nothing counts as done because a command returned 0: the page must answer,
#  from our own process, as izz-web, on loopback only. Otherwise the previous
#  release comes back.
#
#  Every rm below names its folder with ${VAR:?}: an empty variable must stop
#  the tool, never turn into a deletion somewhere else.
# =============================================================================
WEB_ROOT="/opt/izz-immich"
WEB_PORT_DEFAULT=8686
WEB_TS_PORT=10443
WEB_USER="izz-web"
WEB_RUN="/run/izz-immich"
WEB_DB_DIR="/var/lib/izz-immich-web"
WEB_JOBS_DIR="/var/lib/izz-immich-jobs"
WEB_HISTORY_DIR="/var/lib/izz-immich-history"
WEB_UNIT_DIR="/etc/systemd/system"
WEB_DROPIN="/etc/systemd/system/izz-immich-web.service.d/izz-immich.conf"
WEB_SOCKET="izz-immich-web.socket"      # systemd holds the port, also while the page restarts
WEB_TMPFILES="/etc/tmpfiles.d/izz-immich-web.conf"
WEB_LOCK="/run/izz-immich-web.lock"
WEB_PYTHON="/usr/bin/python3"
WEB_GATE_SECS=150            # the whole check of the machine before installing
WEB_WAIT_SEC=25              # how long a freshly started page may take to answer
WEB_SERVICES=(izz-immich-collector izz-immich-helper izz-immich-web)   # start order

# State of the change that is running now; read by web_rollback.
WEB_TXN=false; WEB_NEW=""; WEB_NEW_MADE=false; WEB_PREV=""; WEB_PREV_TOOL=""
WEB_WAS_ON=false; WEB_OLD_PORT=""; WEB_OLD_OFF=""; WEB_WHY=""

web_usage() {
    cat <<USAGE
izz-immich v${VERSION}: $(t 'trang điều khiển' 'control panel')

  sudo izz-immich web install     $(t 'cài hoặc cập nhật trang, in mã ghép thiết bị' 'install or update the page, print a pairing code')
  sudo izz-immich web pair        $(t 'tạo mã ghép mới' 'make a new pairing code')
  sudo izz-immich web status      $(t 'xem trang có đang chạy tốt không' 'see if the page works')
  sudo izz-immich web off | on    $(t 'tắt hoặc bật trang' 'turn the page off or on')
  sudo izz-immich web tailscale   $(t 'mở trang qua Tailscale (HTTPS)' 'publish the page through Tailscale (HTTPS)')
  sudo izz-immich web pin-reset   $(t 'đặt mã PIN, hoặc đặt lại khi quên' 'set the PIN, or replace a forgotten one')
  sudo izz-immich web review      $(t 'xem dấu hiệu bất thường, ghi nhớ máy hiện tại làm mốc' 'look at unusual signs, remember the machine as it is now')
  sudo izz-immich web remove      $(t 'gỡ trang khỏi máy, giữ lịch sử' 'remove the page, keep its history')

$(t "Cổng mặc định là ${WEB_PORT_DEFAULT}. Đổi cổng: web install --port 8687" "The default port is ${WEB_PORT_DEFAULT}. Another port: web install --port 8687")
USAGE
}

# ---- Entry ---------------------------------------------------------------------
web_main() {
    local verb="${1:-help}" rc
    [ $# -gt 0 ] && shift
    # For the messages that come before the saved choice can be read.
    LANG_UI=$(state_get LANG_UI); LANG_UI="${LANG_UI:-$(lang_default)}"
    case "$verb" in
        self-check) web_files_check; return $? ;;   # used by the build and before an update: no root, no traces
        help|-h|--help) web_usage; return 0 ;;
        install|upgrade|pair|status|off|on|tailscale|pin-reset|review|remove) ;;
        *) echo "❌ $(t 'Không có lệnh này' 'Unknown command'): web $verb"; web_usage; return 2 ;;
    esac
    [ "$EUID" -eq 0 ] || { echo "❌ $(t 'Cần quyền root' 'Root rights are needed'): sudo izz-immich web $verb"; return 1; }
    mkdir -p "$STATE_DIR" && chmod 700 "$STATE_DIR" || return 1
    touch "$LOG_FILE" && chmod 600 "$LOG_FILE" || return 1
    WORK_DIR=$(mktemp -d /tmp/izz-immich.XXXXXX) || return 1
    trap 'rm -rf -- "${WORK_DIR:?}"' EXIT
    # A dropped SSH line in the middle of a switch must not leave half a release.
    trap 'web_on_signal HUP' HUP; trap 'web_on_signal INT' INT; trap 'web_on_signal TERM' TERM
    # shellcheck source=/dev/null
    [ -r /etc/os-release ] && [ "$(. /etc/os-release && echo "${ID:-}${VERSION_ID:-}")" = "ubuntu24.04" ] && PLATFORM_CAN_MUTATE=true
    LANG_UI=$(state_get LANG_UI)
    if [ -z "$LANG_UI" ]; then
        LANG_UI=$(lang_default)
        [ "$verb" = install ] && web_has_tty && choose_language
    fi
    log "web $verb $*"
    case "$verb" in install|upgrade|off|on|tailscale) sec_own_begin ;; esac
    case "$verb" in
        status)          web_status ;;
        install|upgrade) web_locked web_install "$verb" "$@" ;;
        pair)            web_locked web_pair ;;
        pin-reset)       web_locked web_pin_reset ;;
        tailscale)       web_locked web_tailscale "$@" ;;
        off)             web_locked web_off ;;
        on)              web_locked web_on ;;
        review)          web_locked web_review ;;
        remove)          web_locked web_remove ;;
    esac
    rc=$?
    sec_own_end || log "security baseline: our own changes could not be recorded"
    return "$rc"
}

web_on_signal() {
    trap '' HUP INT TERM
    say_warn "$(t "Bị ngắt ($1)." "Interrupted ($1).")"
    [ "$WEB_TXN" = true ] && web_rollback
    exit 130
}

web_locked() {
    local rc
    exec 6>"$WEB_LOCK" || return 1
    if ! flock -n 6; then
        say_bad "$(t 'Một lệnh izz-immich web khác đang chạy. Hãy đợi nó xong.' 'Another izz-immich web command is running. Wait for it to finish.')"
        exec 6>&-; return 1
    fi
    "$@"; rc=$?
    exec 6>&-
    return "$rc"
}

web_has_tty() { { : < /dev/tty; } 2>/dev/null; }
web_port() { local p; p=$(state_get WEB_PORT); [[ "$p" =~ ^[0-9]+$ ]] && printf '%s' "$p" || printf '%s' "$WEB_PORT_DEFAULT"; }
web_current() { readlink -f "$WEB_ROOT/current" 2>/dev/null; }
web_installed() { [ -L "$WEB_ROOT/current" ] && [ -f "$WEB_ROOT/current/web/server.py" ]; }
web_is_off() { [ "$(state_get WEB_OFF)" = 1 ]; }
web_enabled() { ! web_is_off && systemctl is-enabled --quiet izz-immich-web.service 2>/dev/null; }
web_main_pid() { local p; p=$(systemctl show -p MainPID --value izz-immich-web.service 2>/dev/null); [[ "$p" =~ ^[0-9]+$ ]] && [ "$p" -gt 1 ] && printf '%s' "$p"; }
web_socket_unit() { [ -e "$WEB_UNIT_DIR/$WEB_SOCKET" ]; }      # releases before 4.0 have none
# Is it our own unit that has the port, and does it have this one?
web_socket_listens() { systemctl is-active --quiet "$WEB_SOCKET" 2>/dev/null && [ "$(systemctl show -p Listen --value "$WEB_SOCKET" 2>/dev/null)" = "127.0.0.1:$1 (Stream)" ]; }
# Never through a proxy: the question is what answers on THIS machine.
web_get() { curl -fsS --noproxy '*' --max-time 5 "http://127.0.0.1:$1$2" 2>/dev/null; }

web_job_running() {   # 0 a job is running, 1 none, 2 could not be measured
    local out
    out=$(systemctl list-units --plain --no-legend --state=active,activating 'izz-immich-job@*' 2>/dev/null) || return 2
    [ -n "$out" ]
}
web_need_no_job() {
    local rc
    web_job_running; rc=$?
    [ "$rc" = 1 ] && return 0
    if [ "$rc" = 0 ]; then say_bad "$(t 'Trang điều khiển đang chạy một việc. Hãy đợi việc đó xong.' 'The control panel is running a job. Wait for it to finish.')"
    else say_bad "$(t 'Không rõ có việc nào đang chạy không. Dừng lại.' 'Could not tell whether a job is running. Stopping.')"; fi
    return 1
}
web_need_installed() {
    web_installed && return 0
    say_info "$(t 'Chưa cài trang điều khiển. Cài: sudo izz-immich web install' 'The control panel is not installed. Install it: sudo izz-immich web install')"
    return 1
}

# ---- Embedded files --------------------------------------------------------------
# web_files_check [release dir]: the text inside this script, or files on disk.
web_files_check() {
    local h f got n=0
    if [ -z "${WEB_PAYLOAD_LIST:-}" ]; then
        echo "❌ $(t 'Đây là mã nguồn, chưa đóng gói. Chạy build/build.sh rồi dùng dist/izz-immich.sh.' 'This is the source tree, not a release. Run build/build.sh, then use dist/izz-immich.sh.')"
        return 1
    fi
    while read -r h f; do
        if [ -n "${1:-}" ]; then got=$(sha256sum < "$1/$f") || got=""
        else got=$(web_payload_cat "$f" | sha256sum); fi 2>/dev/null
        [ "${got%% *}" = "$h" ] || { echo "❌ $(t 'Tệp hỏng' 'Damaged file'): $f"; return 1; }
        n=$((n + 1))
    done <<< "$WEB_PAYLOAD_LIST"
    [ "$n" -gt 0 ] || return 1
    # Something extra next to our files would be importable by a root process.
    if [ -n "${1:-}" ]; then
        [ "$(cd "$1" && find . -name __pycache__ -prune -o ! -type d -printf '.\n' | wc -l)" = "$n" ] \
            || { echo "❌ $(t 'Có tệp lạ trong' 'Unexpected files in') $1"; return 1; }
    fi
    echo "OK $n files, $WEB_PAYLOAD_ID"
}

# Unpack into a fresh folder, check every hash, then give it its final name.
# A folder that is already right is reused; a wrong one is never repaired in
# place, because the running page may be using it.
web_unpack() {
    local base="$WEB_ROOT/releases/$VERSION" d n=1 tmp h f
    install -d -m 755 -o root -g root "$WEB_ROOT" "$WEB_ROOT/releases" || return 1
    d="$base"
    while [ -e "$d" ] || [ -L "$d" ]; do
        if [ ! -L "$d" ] && web_files_check "$d" >/dev/null; then WEB_NEW="$d"; WEB_NEW_MADE=false; return 0; fi
        n=$((n + 1)); d="$base-r$n"
    done
    tmp=$(mktemp -d "$WEB_ROOT/releases/.new.XXXXXX") || return 1
    while read -r h f; do
        install -d -m 755 "$tmp/$(dirname "$f")" && web_payload_cat "$f" > "$tmp/$f" && chmod 644 "$tmp/$f" \
            || { web_release_delete "$tmp"; say_bad "$(t 'Không ghi được tệp, có thể ổ đĩa đầy' 'Could not write files; the disk may be full')"; return 1; }
    done <<< "$WEB_PAYLOAD_LIST"
    chmod 755 "$tmp"
    web_files_check "$tmp" >>"$LOG_FILE" || { web_release_delete "$tmp"; say_bad "$(t 'Tệp giải ra không khớp mã kiểm' 'Unpacked files do not match their checksums')"; return 1; }
    sync -f "$tmp" 2>/dev/null || sync
    mv -T "$tmp" "$d" || { web_release_delete "$tmp"; return 1; }
    WEB_NEW="$d"; WEB_NEW_MADE=true
}
web_release_delete() {   # only ever a folder directly inside releases/
    local name="${1##*/}"
    [[ "$name" =~ ^[.0-9A-Za-z][0-9A-Za-z.-]+$ && "$name" != *..* ]] && [ "$1" = "$WEB_ROOT/releases/$name" ] && [ ! -L "$1" ] || return 1
    rm -rf -- "${WEB_ROOT:?}/releases/${name:?}"
    [ ! -e "$1" ]
}
web_prune_releases() {   # keep the running release and the one before it
    local d
    for d in "$WEB_ROOT"/releases/*/ "$WEB_ROOT"/releases/.new.*/; do
        d="${d%/}"
        [ -d "$d" ] && [ "$d" != "$WEB_NEW" ] && [ "$d" != "$WEB_PREV" ] || continue
        web_release_delete "$d" || log "could not delete $d"
    done
}

web_point() {   # web_point <release dir>
    local link="$WEB_ROOT/current"
    ln -sfn "releases/${1##*/}" "$link.new" && mv -Tf "$link.new" "$link" || return 1
    [ "$(readlink -f "$link")" = "$(readlink -f "$1")" ] || return 1
    if [ -e "$WEB_ROOT/web" ] && [ ! -L "$WEB_ROOT/web" ]; then
        mv -T "$WEB_ROOT/web" "$WEB_ROOT/web.before-$(date +%Y%m%d-%H%M%S)" || return 1
    fi
    ln -sfn current/web "$WEB_ROOT/web" || return 1
    [ -f "$WEB_ROOT/web/server.py" ]
}

# web_units_install <release dir> [release dir whose units are being replaced]
web_units_install() {
    local new="$1" old="${2:-}" f n
    for f in "$new"/units/*; do
        n="${f##*/}"
        case "$n" in izz-immich-*.service|izz-immich-*.socket|izz-immich-*.timer|izz-immich-*.path|izz-immich-*.slice|izz-immich-*.target) ;;
            *) log "not a unit, ignored: $n"; continue ;; esac
        install -m 644 -o root -g root "$f" "$WEB_UNIT_DIR/.$n.new" && mv -f "$WEB_UNIT_DIR/.$n.new" "$WEB_UNIT_DIR/$n" \
            && cmp -s "$f" "$WEB_UNIT_DIR/$n" || return 1
    done
    if [ -n "$old" ] && [ -d "$old/units" ]; then
        for f in "$old"/units/*; do
            n="${f##*/}"
            [ -e "$new/units/$n" ] || web_unit_drop "$n" || return 1
        done
    fi
    systemctl daemon-reload
}
web_unit_drop() {   # a unit name that came out of one of our own release folders
    local n="$1"
    [[ "$n" =~ ^izz-immich-[a-z@-]+\.[a-z]+$ ]] || return 0
    [ -e "$WEB_UNIT_DIR/$n" ] || return 0
    case "$n" in *@.*) ;; *) systemctl disable --now "$n" >>"$LOG_FILE" 2>&1 || log "disable $n failed" ;; esac
    rm -f -- "${WEB_UNIT_DIR:?}/${n:?}"
    [ ! -e "$WEB_UNIT_DIR/$n" ]
}

# ---- Preconditions ------------------------------------------------------------------
web_python_ok() { [ -x "$WEB_PYTHON" ] && "$WEB_PYTHON" -I -c 'import sys,json,sqlite3,hashlib,http.server; hashlib.scrypt; sys.exit(sys.version_info < (3, 12))' >/dev/null 2>&1; }
web_need_python() {
    web_python_ok && return 0
    say_info "$(t 'Cài python3' 'Installing python3')"
    { apt_get update -qq >>"$LOG_FILE" 2>&1 && apt_install python3; } || { say_bad "$(t 'Không cài được python3' 'Could not install python3')"; return 1; }
    web_python_ok || { say_bad "$(t 'Trang điều khiển cần Python 3.12 trở lên' 'The control panel needs Python 3.12 or newer')"; return 1; }
}

# For the health of the disks. The page works without it and then says that the health is not known.
web_want_smart() {
    command -v smartctl >/dev/null 2>&1 && return 0
    say_info "$(t 'Cài smartmontools để đọc sức khoẻ ổ đĩa' 'Installing smartmontools to read the health of the disks')"
    { apt_get update -qq >>"$LOG_FILE" 2>&1; apt_install --no-install-recommends smartmontools; }
    if command -v smartctl >/dev/null 2>&1; then
        # The collector asks the disks. A second program doing the same all the time is not needed.
        systemctl disable --now smartmontools.service >>"$LOG_FILE" 2>&1 || log "smartmontools.service could not be switched off"
        return 0
    fi
    say_warn "$(t 'Chưa cài được smartmontools. Trang vẫn chạy nhưng không biết ổ nào sắp hỏng. Thử lại: sudo izz-immich web install' 'Could not install smartmontools. The page works, but cannot tell when a disk is failing. Try again: sudo izz-immich web install')"
}

# Not the usual highest free number, which is 999 on a new Ubuntu: inside the
# containers PostgreSQL and Valkey run as 999, so that user of the host owns the
# files of the Immich database.
web_new_user() { useradd --system --user-group --no-create-home -K SYS_UID_MAX=899 -K SYS_GID_MAX=899 --home-dir /nonexistent --shell /usr/sbin/nologin "$1"; }

# izz-web must stay a user that can do nothing but serve the page.
web_need_user() {
    local e uid shell g
    if ! getent passwd "$WEB_USER" >/dev/null; then
        web_new_user "$WEB_USER" >>"$LOG_FILE" 2>&1 \
            || { say_bad "$(t "Không tạo được người dùng $WEB_USER" "Could not create the user $WEB_USER")"; return 1; }
    fi
    e=$(getent passwd "$WEB_USER") || return 1
    uid=$(cut -d: -f3 <<< "$e"); shell=$(cut -d: -f7 <<< "$e"); g=" $(id -nG "$WEB_USER") "
    [ "$uid" -gt 0 ] && [ "$uid" -lt 1000 ] && [[ "$shell" == */nologin || "$shell" == */false ]] \
        && [[ "$g" != *" docker "* && "$g" != *" sudo "* && "$g" != *" adm "* && "$g" != *" root "* && "$g" != *" lxd "* ]] \
        || { say_bad "$(t "Người dùng $WEB_USER có quyền quá rộng hoặc là người thật. Dừng lại." "The user $WEB_USER has too many rights or is a real person. Stopping.")"; log "$e groups:$g"; return 1; }
    getent group "$WEB_USER" >/dev/null
}

web_need_dirs() {
    install -d -m 755 -o root -g "$WEB_USER" "$WEB_RUN" || return 1      # same as RuntimeDirectory in the units
    install -d -m 750 -o root -g "$WEB_USER" "$WEB_JOBS_DIR" "$WEB_HISTORY_DIR" || return 1
    install -d -m 700 -o "$WEB_USER" -g "$WEB_USER" "$WEB_DB_DIR" || return 1
    # /run is empty after every boot.
    printf 'd %s 0755 root %s -\n' "$WEB_RUN" "$WEB_USER" > "$WEB_TMPFILES.new" && chmod 644 "$WEB_TMPFILES.new" && mv -f "$WEB_TMPFILES.new" "$WEB_TMPFILES"
}

# Who has the port? prints: free | ours | <program name>; 1 = could not measure
web_port_owner() {
    local out pid
    out=$(ss -Htlnp "sport = :$1" 2>/dev/null) || return 1
    [ -n "$out" ] || { printf free; return 0; }
    if pid=$(web_main_pid) && ! grep -qv "pid=$pid," <<< "$out"; then printf ours; return 0; fi
    # Between two runs of the page only systemd (1) has it, for us.
    if ! grep -qv '"systemd",pid=1,' <<< "$out" && web_socket_listens "$1"; then printf ours; return 0; fi
    out=$(grep -oE 'users:\(\("[^"]+"' <<< "$out" | head -1) || out=""
    out="${out#*\"}"; out="${out%\"}"
    printf '%s' "${out:-?}"
}
# To a browser every program that answers on this port is this page, for as long
# as one of its tabs stays open. If the port was not held for us, all devices have
# to pair again. The page does it at its next start; its folder belongs to
# izz-web, so root does not write there itself.
web_note_taken() {
    say_warn "$(t 'Cổng của trang đã có lúc không do trang giữ, chương trình khác có thể đã trả lời thay. Vì an toàn, mọi thiết bị phải ghép lại. Hãy đóng hết các cửa sổ đang mở trang này trước khi ghép.' 'For a while the port of the page was not held for it, and another program may have answered instead. To be safe, every device has to pair again. Close all open windows of this page before pairing.')"
    setpriv --reuid "$WEB_USER" --regid "$WEB_USER" --clear-groups "$WEB_PYTHON" -I "$WEB_ROOT/web/server.py" taken >>"$LOG_FILE" 2>&1 && return 0
    say_bad "$(t 'Không ghi lại được điều này. Hãy gỡ các thiết bị trên trang, mục Thiết bị đã ghép.' 'This could not be recorded. Remove the devices on the page, under Paired devices.')"
    return 1
}
# The page must know how to use another port before we offer one.
web_port_flexible() { [ -n "${WEB_PAYLOAD_LIST:-}" ] && web_payload_cat web/server.py | grep -c 'IZZ_WEB_PORT' >/dev/null; }
web_need_port() {
    local who
    [[ "$1" =~ ^[0-9]{4,5}$ ]] && [ "$1" -ge 1024 ] && [ "$1" -le 65535 ] || { say_bad "$(t 'Cổng phải từ 1024 tới 65535' 'The port must be between 1024 and 65535')"; return 1; }
    if [ "$1" != "$WEB_PORT_DEFAULT" ] && ! web_port_flexible; then
        say_bad "$(t "Bản này chỉ chạy được ở cổng $WEB_PORT_DEFAULT" "This version only works on port $WEB_PORT_DEFAULT")"; return 1
    fi
    who=$(web_port_owner "$1") || who=""
    # Our own port, and it is not ours: see web_note_taken.
    if [ "$1" = "$(web_port)" ] && web_installed && [ -n "$who" ] && [ "$who" != ours ] && ! web_socket_listens "$1"; then web_note_taken; fi
    [ -n "$who" ] || { say_bad "$(t "Không rõ cổng $1 có đang bận không. Dừng lại." "Could not tell whether port $1 is in use. Stopping.")"; return 1; }
    case "$who" in
        free|ours) return 0 ;;
        *) say_bad "$(t "Cổng $1 đang do chương trình khác dùng: $who" "Port $1 is used by another program: $who")"
           if web_port_flexible; then say_info "$(t "Chọn cổng khác, ví dụ: sudo izz-immich web install --port $(( $1 + 1 ))" "Choose another port, for example: sudo izz-immich web install --port $(( $1 + 1 ))")"
           else say_info "$(t 'Hãy đổi cổng hoặc tắt chương trình đó rồi chạy lại.' 'Move or stop that program, then run this again.')"; fi
           return 1 ;;
    esac
}

# A page with repair buttons has no place on a machine that may be controlled by
# somebody else. No check, or an unreadable answer, is never taken for "normal".
WEB_REVIEWED=false            # a person looked at the list and accepted it
web_sec_gate() {   # web_sec_gate [review]
    local json verdict detail no word do
    # One check, two questions: install the page, or remember the machine as it is.
    if [ "${1:-}" = review ]; then
        no=$(t 'Chưa ghi nhớ gì.' 'Nothing was recorded.'); word=$(t nho remember); do=$(t "Gõ 'nho' để ghi nhớ" "Type 'remember' to record them")
    else
        no=$(t 'Từ chối cài trang điều khiển.' 'The control panel is not installed.'); word=$(t cai install); do=$(t "Gõ 'cai' để cài" "Type 'install' to go on")
    fi
    WEB_REVIEWED=false
    if ! declare -F sec_signs_json >/dev/null || ! declare -F sec_verdict >/dev/null; then
        say_bad "$(t 'Không rõ: bản này thiếu phần kiểm tra dấu hiệu bất thường.' 'Unknown: this copy lacks the check for unusual signs.') $no"; return 1
    fi
    say_info "$(t 'Đang kiểm tra dấu hiệu bất thường trên máy' 'Checking the machine for unusual signs')"
    json=$(api_limit "$WEB_GATE_SECS" sec_signs_json 2>>"$LOG_FILE")
    if [ $? = 124 ]; then
        say_bad "$(t 'Không rõ: kiểm tra máy đã hết giờ mà chưa xong.' 'Unknown: the machine check ran out of time.') $no"; return 1
    fi
    detail=$("$WEB_PYTHON" -I -c '
import json, sys
def text(x):
    x = x.get(sys.argv[1]) or x.get("en") if isinstance(x, dict) else x
    return "".join(c for c in str(x or "") if c.isprintable())[:200]
d = json.load(sys.stdin)
assert isinstance(d, list)
for i in d:
    print("   " + text(i.get("title")))
    for e in i.get("evidence") or []:
        print("     - " + text(e.get("label")) + ": " + text(e.get("value")))
' "$LANG_UI" <<< "$json" 2>>"$LOG_FILE") || { say_bad "$(t 'Không rõ: phần kiểm tra máy không trả lời đúng.' 'Unknown: the machine check gave no usable answer.') $no"; return 1; }
    verdict=$(sec_verdict "$json") || verdict=""
    case "$verdict" in
        normal) say_info "$(t 'Không thấy dấu hiệu bất thường trong các mục đã kiểm. Điều này không chứng minh máy sạch.' 'No unusual signs in what was checked. This does not prove the machine is clean.')"; return 0 ;;
        review) say_warn "$(t 'Có điểm bạn nên xem trước:' 'Look at this first:')"; echo "$detail"
                if web_has_tty; then
                    plain_yes "  $(t 'Bạn nhận ra các mục này?' 'Do you recognise these items?') $do $(t '(Enter để dừng):' '(Enter to stop):')" "$word" \
                        && { log "web: accepted after review"; WEB_REVIEWED=true; return 0; }
                else say_info "$(t 'Cần một cửa sổ gõ được để trả lời. Dùng: ssh -t' 'A real terminal is needed to answer. Use: ssh -t')"; fi ;;
        *)      say_bad "$(t 'Máy có dấu hiệu đáng ngờ:' 'This machine shows suspicious signs:')"; echo "$detail"
                echo "$no $(t 'Hãy tìm hiểu từng mục ở trên trước.' 'Look into each item above first.')" ;;
    esac
    say_info "$(t 'Đã dừng. Không thay đổi gì.' 'Stopped. Nothing was changed.')"
    return 1
}

# The same list and question as while installing, for later: after a new SSH key
# or service of the owner's own.
web_review() {
    web_sec_gate review || return 1
    [ "$WEB_REVIEWED" = true ] || return 0        # nothing to accept
    sec_baseline_save
}

web_terms() {
    [ "$(state_get ACCEPTED_TERMS)" = "$TERMS_VERSION" ] && return 0
    web_has_tty || { say_bad "$(t 'Cần một cửa sổ gõ được để đọc và đồng ý điều khoản. Dùng: ssh -t' 'A real terminal is needed to read and accept the terms. Use: ssh -t')"; return 1; }
    ( first_run_notice )        # it ends the shell when declined
    [ "$(state_get ACCEPTED_TERMS)" = "$TERMS_VERSION" ]
}

# ---- Start and check ------------------------------------------------------------------
web_socket_open() {   # the port first. When it is already ours it is never let go
    web_socket_unit || return 0
    systemctl enable "$WEB_SOCKET" >>"$LOG_FILE" 2>&1 || { WEB_WHY="$WEB_SOCKET: $(t 'không bật được' 'could not be enabled')"; return 1; }
    web_socket_listens "$(web_port)" && return 0
    # systemd refuses to open the socket while the page runs on another one.
    systemctl stop "$WEB_SOCKET" izz-immich-web.service >>"$LOG_FILE" 2>&1 || log "stopping the page before moving its port failed"
    systemctl start "$WEB_SOCKET" >>"$LOG_FILE" 2>&1 && return 0
    WEB_WHY="$WEB_SOCKET: $(t 'không giữ được cổng' 'could not take the port') ($(web_port_owner "$(web_port)" || echo '?'))"
    return 1
}
web_start() {   # web_start [services]: all of them, or the ones given
    local s; local -a list=("$@")
    [ $# -gt 0 ] || list=("${WEB_SERVICES[@]}")
    web_socket_open || return 1
    for s in "${list[@]}"; do
        systemctl enable "$s.service" >>"$LOG_FILE" 2>&1 || { WEB_WHY="$s: $(t 'không bật được' 'could not be enabled')"; return 1; }
        systemctl restart "$s.service" >>"$LOG_FILE" 2>&1 || { WEB_WHY="$s: $(t 'không khởi động được' 'could not be started')"; return 1; }
    done
}
# On, or off with its notice: whatever WEB_OFF says, started and checked.
web_bring_up() {   # web_bring_up <port>
    if web_is_off; then web_start izz-immich-collector izz-immich-web && web_check_page "$1" "$WEB_WAIT_SEC"
    else web_start && web_check_started "$1"; fi
}

# The proof that the page works. Sets WEB_WHY when it does not.
web_check_page() {   # web_check_page <port> [seconds to wait]
    local port="$1" end pid id uids body
    end=$(( $(date +%s) + ${2:-0} )); id=$(id -u "$WEB_USER" 2>/dev/null) || id="?"
    while :; do
        WEB_WHY=""; uids=""
        pid=$(web_main_pid) && uids=$(awk '/^Uid:/{print $2","$3","$4","$5; exit}' "/proc/$pid/status" 2>/dev/null)
        if [ -z "$uids" ]; then WEB_WHY=$(t 'dịch vụ web không chạy' 'the web service is not running')
        elif [ "$uids" != "$id,$id,$id,$id" ]; then WEB_WHY=$(t "trang không chạy bằng người dùng $WEB_USER" "the page does not run as $WEB_USER")
        elif [ "$(web_port_owner "$port")" != ours ]; then WEB_WHY=$(t "trang không nghe ở cổng $port" "the page does not listen on port $port")
        elif ! port_is_loopback_only "$port"; then WEB_WHY=$(t 'trang đang nghe ra ngoài máy này' 'the page can be reached from outside this machine')
        elif ! body=$(web_get "$port" /) || ! grep -qF '<title>izz-immich</title>' <<< "$body"; then WEB_WHY=$(t 'trang không trả lời đúng' 'the page does not answer correctly')
        elif web_is_off; then
            # The notice, and no answer to anything else.
            if ! grep -qF 'data-izz="off"' <<< "$body" || web_get "$port" /api/session >/dev/null; then WEB_WHY=$(t 'trang vẫn chưa tắt' 'the page is not off yet'); else return 0; fi
        elif ! body=$(web_get "$port" /api/session) || ! grep -qE '"paired": *false' <<< "$body"; then WEB_WHY=$(t 'phần đăng nhập của trang không trả lời đúng' 'the sign-in part of the page does not answer correctly')
        else return 0; fi
        [ "$(date +%s)" -lt "$end" ] || return 1
        sleep 1
    done
}
web_check_services() {
    local s
    if web_socket_unit && ! web_socket_listens "$(web_port)"; then WEB_WHY="$WEB_SOCKET: $(t 'không giữ cổng của trang' 'does not hold the port of the page')"; return 1; fi
    for s in "${WEB_SERVICES[@]}"; do
        systemctl is-active --quiet "$s.service" || { WEB_WHY="$s: $(t 'không chạy' 'not running')"; return 1; }
    done
}
web_check_started() {
    web_check_page "$1" "$WEB_WAIT_SEC" || return 1
    sleep 2                       # a service that dies right after its start is not running
    web_check_services && web_check_page "$1"
}

# ---- Install, upgrade, roll back ----------------------------------------------------------
web_install() {
    local mode="$1" port self have; shift
    port=$(web_port)
    while [ $# -gt 0 ]; do
        case "$1" in
            --port) port="${2:-}"; shift; [ $# -gt 0 ] && shift ;;
            *) say_bad "$(t 'Không hiểu' 'Unknown option'): $1"; return 2 ;;
        esac
    done
    if [ "$mode" = upgrade ] && ! web_installed; then
        say_info "$(t 'Chưa cài trang điều khiển, không có gì để cập nhật.' 'The control panel is not installed; nothing to update.')"; return 0
    fi
    web_files_check >>"$LOG_FILE" || { web_files_check; return 1; }
    web_has_systemd || { say_bad "$(t 'Máy này không dùng systemd, trang điều khiển không chạy được.' 'This machine does not run systemd; the control panel cannot run.')"; return 1; }
    if [ "$mode" = install ]; then
        banner "$(t 'CÀI TRANG ĐIỀU KHIỂN' 'INSTALL THE CONTROL PANEL')"
        web_need_no_job && web_terms || return 1
    fi
    # Tailscale would go on sending visitors to the old port, where anybody may answer next.
    if [ "$port" != "$(web_port)" ] && [ -n "$(state_get WEB_TAILNET)" ]; then
        say_bad "$(t 'Trang đang mở qua Tailscale. Trước khi đổi cổng, chạy: sudo izz-immich web tailscale off' 'The page is published through Tailscale. Before changing the port, run: sudo izz-immich web tailscale off')"; return 1
    fi
    web_need_port "$port" && web_need_python || return 1
    [ "$mode" = upgrade ] || web_sec_gate || return 1
    web_want_smart
    web_need_user && web_need_dirs || { say_bad "$(t 'Không chuẩn bị được người dùng và thư mục' 'Could not prepare the user and folders')"; return 1; }

    WEB_NEW=""; WEB_NEW_MADE=false; WEB_PREV=""; WEB_PREV_TOOL=""; WEB_WAS_ON=true; WEB_WHY=""; WEB_OLD_PORT=$(web_port); WEB_OLD_OFF=$(state_get WEB_OFF)
    if web_installed; then
        WEB_PREV=$(web_current)
        [ "$mode" = install ] || web_enabled || WEB_WAS_ON=false
    fi

    WEB_TXN=true
    # The units call /usr/local/bin/izz-immich, so that must be this version.
    self=$(readlink -f "$SU_SELF")
    if ! cmp -s "$self" "$TOOL_BIN"; then
        [ -f "$self" ] || { WEB_TXN=false; say_bad "$(t 'Hãy tải công cụ về thành tệp rồi chạy tệp đó.' 'Download the tool to a file first, then run that file.')"; return 1; }
        have=$(su_file_version "$TOOL_BIN")
        if [ -n "$have" ] && [ "$(su_relation "$have" "$VERSION")" = older ]; then
            WEB_TXN=false
            say_bad "$(t "Máy đã có bản mới hơn: $have. Hãy chạy: sudo izz-immich web install" "A newer version is installed: $have. Run: sudo izz-immich web install")"; return 1
        fi
        su_put_tool "$self" || { WEB_TXN=false; say_bad "$(t "Không cài được công cụ vào $TOOL_BIN" "Could not install the tool to $TOOL_BIN")"; return 1; }
        WEB_PREV_TOOL="$SU_KEPT"
        say_ok "$(t "Công cụ v$VERSION nằm ở $TOOL_BIN" "Tool v$VERSION is at $TOOL_BIN")"
    fi
    # Installing means wanting the page; an update leaves it off.
    if [ "$WEB_WAS_ON" = true ]; then state_set WEB_OFF "" || { WEB_TXN=false; return 1; }; fi
    if web_unpack && web_port_save "$port" && web_point "$WEB_NEW" && web_units_install "$WEB_NEW" "$WEB_PREV" \
       && web_bring_up "$port"; then
        WEB_TXN=false
    else
        say_bad "$(t 'Trang điều khiển mới không đạt' 'The new control panel failed')${WEB_WHY:+: $WEB_WHY}"
        journalctl -u izz-immich-web -u izz-immich-helper -u izz-immich-collector -n 30 --no-pager >>"$LOG_FILE" 2>&1
        web_rollback
        return 1
    fi
    web_prune_releases
    # Skipped while another operation runs; the next update or the menu does it.
    if declare -F flow_fstab_harden >/dev/null; then ( flock -n 8 && flow_fstab_harden ) 8>"$OP_LOCK"; fi
    if declare -F tele_after_install >/dev/null; then tele_after_install; fi
    if [ "$WEB_WAS_ON" = false ]; then
        say_ok "$(t "Đã đặt trang v$VERSION. Trang đang tắt nên mới kiểm được phần thông báo tắt. Bật: sudo izz-immich web on" "Page v$VERSION is in place. It is switched off, so only its notice was tested. Turn it on: sudo izz-immich web on")"; return 0
    fi
    say_ok "$(t "Trang điều khiển v$VERSION đã chạy, trả lời đúng, chỉ nghe trong máy này" "Control panel v$VERSION is running, answers correctly, listens on this machine only")"
    [ "$mode" = upgrade ] && return 0
    # Without a baseline the page could say "unknown" for ever. Taken now, so that
    # the services of the page are part of it.
    if [ "$WEB_REVIEWED" = true ]; then sec_baseline_save || say_warn "$(t 'Chưa ghi nhớ được máy hiện tại. Thử lại: sudo izz-immich web review' 'The machine as it is now could not be remembered. Try again: sudo izz-immich web review')"; fi
    web_wait_status || say_warn "$(t 'Trang mở được nhưng chưa có số đo. Đợi một phút rồi xem lại: sudo izz-immich web status' 'The page opens but has no measurements yet. Wait a minute, then: sudo izz-immich web status')"
    web_pin_first
    web_pair && web_print_access "$port"
}
web_has_systemd() { [ -d /run/systemd/system ]; }

# Every step is reported; a rollback that fails must not look like a success.
web_rollback() {
    local ok=true
    WEB_TXN=false
    state_set WEB_OFF "$WEB_OLD_OFF" && web_port_save "$WEB_OLD_PORT" || ok=false
    if [ -n "$WEB_PREV_TOOL" ]; then su_put_back "$WEB_PREV_TOOL" || ok=false; fi
    if [ -n "$WEB_PREV" ] && [ -d "$WEB_PREV" ]; then
        say_warn "$(t 'Đang trả về bản trước' 'Going back to the previous version')"
        web_point "$WEB_PREV" && web_units_install "$WEB_PREV" "$WEB_NEW" || ok=false
        web_bring_up "$WEB_OLD_PORT" || ok=false
    else
        say_warn "$(t 'Đang gỡ phần vừa cài' 'Removing what was just installed')"
        web_take_down "$WEB_NEW" || ok=false
    fi
    if [ "$WEB_NEW_MADE" = true ] && [ "$(web_current)" != "$WEB_NEW" ]; then web_release_delete "$WEB_NEW" || ok=false; fi
    if [ "$ok" != true ]; then
        say_bad "$(t 'Trả về bản trước KHÔNG trọn vẹn. Trang có thể không mở được, nhưng menu sudo izz-immich vẫn dùng được.' 'Going back did NOT work completely. The page may not open, but the menu sudo izz-immich still works.')${WEB_WHY:+ ($WEB_WHY)}"
    elif [ -z "$WEB_PREV" ]; then
        say_ok "$(t 'Đã gỡ phần vừa cài. Ảnh và Immich không bị động tới.' 'What was just installed is gone. Photos and Immich were not touched.')"
    elif ! web_is_off; then
        say_ok "$(t 'Bản trước đã trở lại và trả lời đúng' 'The previous version is back and answers correctly')"
    else
        say_ok "$(t 'Bản trước đã trở lại, trang vẫn tắt như cũ' 'The previous version is back; the page stays off as before')"
    fi
    say_info "$(t 'Nhật ký' 'Log'): $LOG_FILE"
    [ "$ok" = true ]
}

# Before the page is stopped, or the next visitor would start it again.
web_socket_close() {
    web_socket_unit || return 0
    systemctl disable --now "$WEB_SOCKET" >>"$LOG_FILE" 2>&1 || log "disable $WEB_SOCKET failed"
    if systemctl is-active --quiet "$WEB_SOCKET"; then say_bad "$WEB_SOCKET: $(t 'vẫn đang chạy' 'still running')"; return 1; fi
}

web_take_down() {   # stop everything and remove the unit files of <release dir>
    local s f ok=true
    web_socket_close || ok=false
    for s in izz-immich-web izz-immich-helper izz-immich-collector; do
        [ -e "$WEB_UNIT_DIR/$s.service" ] || continue
        systemctl disable --now "$s.service" >>"$LOG_FILE" 2>&1 || log "disable $s failed"
        systemctl is-active --quiet "$s.service" && { say_bad "$s $(t 'vẫn đang chạy' 'is still running')"; ok=false; }
    done
    if [ -d "${1:-}/units" ]; then
        for f in "$1"/units/*; do web_unit_drop "${f##*/}" || ok=false; done
    fi
    rm -f -- "${WEB_ROOT:?}/current" "${WEB_TMPFILES:?}"
    if [ -L "$WEB_ROOT/web" ]; then rm -f -- "${WEB_ROOT:?}/web"; fi
    rm -f -- "${WEB_DROPIN:?}" "${WEB_UNIT_DIR:?}/$WEB_SOCKET.d/izz-immich.conf"
    # Only when empty: a setting of the owner's own stays.
    for f in "${WEB_DROPIN%/*}" "$WEB_UNIT_DIR/$WEB_SOCKET.d"; do [ ! -d "$f" ] || rmdir -- "$f" 2>>"$LOG_FILE" || log "$f is not empty, kept"; done
    systemctl daemon-reload || ok=false
    [ ! -e "$WEB_ROOT/current" ] && [ "$ok" = true ]
}

# ---- How to get in -----------------------------------------------------------------------
web_wait_status() {
    local i
    for i in $(seq 1 35); do [ -s "$WEB_RUN/status.json" ] && return 0; sleep 1; done
    return 1
}

web_print_access() {
    local port="$1" to rc=0 addrs others host ts
    to=$(ssh_login_hint) || rc=$?
    host=$(state_get WEB_TAILNET)
    # The state remembers the name also while Tailscale no longer leads here.
    [ -z "$host" ] || [ "$(web_ts_state "$port")" = ours ] || host=""
    echo
    echo "$(t 'Mở trang' 'Open the page')"
    if [ -n "$host" ]; then
        echo "$(t 'Cách đơn giản nhất, trên máy tính hay điện thoại đã vào Tailscale: mở địa chỉ này rồi nhập mã ở trên' 'The simplest way, on a computer or phone that is in your Tailscale: open this address and enter the code above')"
        echo "     https://${host}:${WEB_TS_PORT}"
        echo "$(t 'Hoặc đi qua ssh:' 'Or go through ssh:')"
    fi
    echo "  1. $(t 'Trên máy tính của bạn, mở PowerShell hoặc Terminal, dán dòng này rồi để yên cửa sổ đó:' 'On your computer, open PowerShell or Terminal, paste this line, then leave that window open:')"
    echo "     ssh -N -L 127.0.0.1:${port}:127.0.0.1:${port} ${to}"
    # A guess on a machine with several cards: name the other candidates.
    if [ "$rc" != 0 ]; then
        addrs=$(own_ipv4s)
        if [ "$(grep -c . <<< "$addrs")" -gt 1 ]; then
            others=$(grep -vxF -- "${to##*@}" <<< "$addrs" | paste -sd' ' -)
            echo "     $(t 'Máy này có nhiều địa chỉ. Nếu không nối được, thay bằng' 'This machine has several addresses. If it does not connect, use instead'): ${others// /, }"
        fi
    fi
    echo "  2. $(t 'Mở trình duyệt' 'Open a browser'): http://127.0.0.1:${port}"
    echo "  3. $(t 'Nhập mã ở trên' 'Enter the code above')"
    echo "$(t 'Ngồi ngay tại máy chủ thì chỉ cần bước 2 và 3.' 'At the server itself, steps 2 and 3 are enough.')"
    if [ -z "$host" ]; then
        ts=$(quick 5 tailscale ip -4 2>/dev/null) || ts=""
        ! is_tailnet_addr "${ts%%$'\n'*}" \
            || echo "$(t 'Muốn mở không cần cửa sổ ssh, cả trên điện thoại, hãy chạy' 'To open it without the ssh window, also on a phone, run'): sudo izz-immich web tailscale"
    fi
}

# ---- Settings of the page: systemd drop-ins, written as a whole ------------------------------
# Only three values exist, all checked before they get here. The port is written
# twice: for the socket that listens and for the page, which compares them.
web_settings_write() {   # <port> <tailnet host or empty>
    web_dropin "$WEB_DROPIN" "[Service]" \
        "$([ "$1" = "$WEB_PORT_DEFAULT" ] || echo "Environment=IZZ_WEB_PORT=$1")" "$([ -z "$2" ] || echo "Environment=IZZ_WEB_TAILNET=$2")" \
        "$(! web_is_off || echo "Environment=IZZ_WEB_OFF=1")" || return 1
    # An empty ListenStream= takes back the port of the unit file.
    web_dropin "$WEB_UNIT_DIR/$WEB_SOCKET.d/izz-immich.conf" "[Socket]" \
        "$([ "$1" = "$WEB_PORT_DEFAULT" ] || printf 'ListenStream=\nListenStream=127.0.0.1:%s' "$1")" || return 1
    systemctl daemon-reload
}
web_dropin() {   # <file> <section> <lines...>
    local f="$1" d="${1%/*}" tmp; shift
    install -d -m 755 "$d" && tmp=$(mktemp "$d/.new.XXXXXX") || return 1
    if { echo "# written by: izz-immich web"; printf '%s\n' "$@" | grep .; } > "$tmp" && chmod 644 "$tmp" && mv -f "$tmp" "$f"; then return 0; fi
    rm -f -- "${tmp:?}"
    return 1
}
web_port_save() { web_settings_write "$1" "$(state_get WEB_TAILNET)" && state_set WEB_PORT "$1"; }
web_host_save() { web_settings_write "$(web_port)" "$1" && state_set WEB_TAILNET "$1"; }

# ---- Pairing --------------------------------------------------------------------------------
# 26 characters of 32 = 130 bits. Only its hash is stored, readable by the page;
# the code itself goes to this terminal and nowhere else: not to the log.
web_pair() {
    local code hash
    web_need_installed || return 1
    if web_is_off; then say_bad "$(t 'Trang đang tắt. Bật trước: sudo izz-immich web on' 'The page is off. Turn it on first: sudo izz-immich web on')"; return 1; fi
    web_check_page "$(web_port)" || { say_bad "$(t 'Trang chưa chạy' 'The page is not running'): $WEB_WHY"; say_info "$(t 'Bật trang: sudo izz-immich web on' 'Turn it on: sudo izz-immich web on')"; return 1; }
    code=$(head -c 20 /dev/urandom | base32); code="${code:0:26}"
    [[ "$code" =~ ^[A-Z2-7]{26}$ ]] || { say_bad "$(t 'Không tạo được mã' 'Could not make a code')"; return 1; }
    hash=$(printf '%s' "$code" | sha256sum); hash="${hash%% *}"
    web_put_file "$WEB_RUN/pair.json" "{\"code_sha256\":\"$hash\",\"expires_at\":$(( $(date +%s) + 600 ))}" \
        || { say_bad "$(t 'Không ghi được mã ghép' 'Could not store the pairing code')"; return 1; }
    echo
    echo "$(t 'MÃ GHÉP THIẾT BỊ (dùng một lần, hết hạn sau 10 phút)' 'PAIRING CODE (works once, expires in 10 minutes)')"
    echo
    # Spaces only: the page drops them, so the line can be copied as it is.
    echo "    ${code:0:5} ${code:5:5} ${code:10:5} ${code:15:5} ${code:20:6}"
    echo
    echo "$(t 'Ai có mã này sẽ điều khiển được máy. Đừng gửi cho người khác.' 'Whoever has this code can control the machine. Do not share it.')"
    log "web: new pairing code"
}
web_put_file() {   # <path> <text>: root writes, izz-web may read
    local tmp
    tmp=$(mktemp "$1.XXXXXX") || return 1
    if printf '%s\n' "$2" > "$tmp" && chown "root:$WEB_USER" "$tmp" && chmod 640 "$tmp" && mv -f "$tmp" "$1"; then return 0; fi
    rm -f -- "${tmp:?}"
    return 1
}

# The PIN is typed here and never on the page: whoever got hold of the page, or
# of its process, before the owner did could choose the first one.
web_pin_ask() {   # 0 stored, 1 nothing changed
    local a b out n
    web_has_tty || { say_bad "$(t 'Cần một cửa sổ gõ được để đặt mã PIN. Dùng: ssh -t' 'A real terminal is needed to set the PIN. Use: ssh -t')"; return 1; }
    echo "$(t 'Mã PIN gồm 6 chữ số, trang hỏi mã này trước những việc khó quay lại. Chữ số không hiện khi gõ.' 'The PIN has 6 digits. The page asks for it before steps that are hard to undo. The digits are not shown while you type.')"
    for n in 1 2 3 4 5; do
        read -rsp "$(t '  Mã PIN mới (Enter để thôi):' '  New PIN (Enter to stop):') " a < /dev/tty || a=""; echo
        [ -n "$a" ] || return 1
        read -rsp "$(t '  Gõ lại:' '  Again:') " b < /dev/tty || b=""; echo
        if [ "$a" != "$b" ]; then say_warn "$(t 'Hai lần gõ khác nhau.' 'The two entries differ.')"; continue; fi
        # Through a pipe: arguments of a program are visible to every user.
        if out=$(printf '%s\n' "$a" | "$WEB_PYTHON" -I "$WEB_ROOT/web/helper.py" set-pin "$STATE_DIR" 2>>"$LOG_FILE") && [ -s "$STATE_DIR/pin" ]; then
            log "web: a PIN was set"; say_ok "$(t 'Đã đặt mã PIN' 'The PIN is set')"; return 0
        fi
        out=$("$WEB_PYTHON" -I -c 'import json, sys; print(json.loads(sys.argv[1])["message"][sys.argv[2]])' "$out" "$LANG_UI" 2>/dev/null) || out=$(t 'Không lưu được mã PIN. Xem nhật ký.' 'The PIN could not be stored. See the log.')
        say_warn "$out"
    done
    return 1
}
web_pin_first() {   # while installing: the page works without a PIN, only the important steps do not
    [ ! -e "$STATE_DIR/pin" ] || return 0
    echo
    if web_has_tty; then web_pin_ask && return 0; fi
    say_warn "$(t 'Chưa có mã PIN, nên trang chưa làm được các việc quan trọng như cập nhật. Đặt mã: sudo izz-immich web pin-reset' 'There is no PIN, so the page cannot do important steps such as updates yet. Set one: sudo izz-immich web pin-reset')"
}
web_pin_reset() {
    web_need_installed || return 1
    web_pin_ask && return 0
    if [ -e "$STATE_DIR/pin" ]; then say_info "$(t 'Không thay đổi gì. Mã PIN cũ vẫn dùng.' 'Nothing changed. The old PIN stays.')"
    else say_info "$(t 'Vẫn chưa có mã PIN.' 'There is still no PIN.')"; fi
    return 1
}

# ---- Status, off, on --------------------------------------------------------------------------
web_status() {
    local s port rc=0 v tool at age target
    web_installed || { echo "○  $(t 'Trang điều khiển: chưa cài' 'Control panel: not installed')"; return 1; }
    port=$(web_port); v=$(web_current); v="${v##*/}"
    if web_is_off; then
        echo "○  $(t "Trang điều khiển $v: đang TẮT. Bật: sudo izz-immich web on" "Control panel $v: OFF. Turn it on: sudo izz-immich web on")"
        if web_check_page "$port" && web_socket_listens "$port"; then echo "✅ $(t "Cổng $port vẫn được giữ, chỉ hiện thông báo đang tắt" "Port $port is still held and shows only a notice")"
        else echo "❌ $(t "Cổng $port KHÔNG được giữ như phải có. Chạy lại: sudo izz-immich web off" "Port $port is NOT held as it should be. Run again: sudo izz-immich web off")${WEB_WHY:+: $WEB_WHY}"; fi
        return 1
    fi
    if web_check_page "$port"; then echo "✅ $(t "Trang $v trả lời đúng ở http://127.0.0.1:$port, chỉ nghe trong máy này" "Page $v answers at http://127.0.0.1:$port, on this machine only")"
    else echo "❌ $(t "Trang $v không ổn" "Page $v has a problem"): $WEB_WHY"; rc=1; fi
    for s in "${WEB_SERVICES[@]}"; do
        if systemctl is-active --quiet "$s.service"; then echo "✅ $s: $(t 'đang chạy' 'running')"
        else echo "❌ $s: $(t 'KHÔNG chạy' 'NOT running')"; rc=1; fi
    done
    if web_socket_unit; then
        if web_socket_listens "$port"; then echo "✅ $(t "Cổng $port do systemd giữ, chương trình khác không chiếm được" "Port $port is held by systemd; no other program can take it")"
        else echo "❌ $(t "Cổng $port KHÔNG do systemd giữ. Chạy: sudo izz-immich web on" "Port $port is NOT held by systemd. Run: sudo izz-immich web on")"; rc=1; fi
    fi
    tool=$(su_file_version "$TOOL_BIN")
    if [ "${v%%-r*}" != "$tool" ]; then
        echo "⚠️  $(t "Trang ở bản ${v%%-r*}, công cụ ở bản ${tool:-?}. Chạy: sudo izz-immich web install" "The page is version ${v%%-r*}, the tool is ${tool:-?}. Run: sudo izz-immich web install")"; rc=1
    fi
    at=$(grep -oE '"measured_at": *[0-9]+' "$WEB_RUN/status.json" 2>/dev/null) || at=""
    at=$(to_int "$(grep -oE '[0-9]+$' <<< "$at")")
    if [ "$at" -eq 0 ]; then echo "❌ $(t 'Số đo: không rõ, chưa có lần đo nào' 'Measurements: unknown, none yet')"; rc=1
    else
        age=$(( $(date +%s) - at ))
        if [ "$age" -le 120 ]; then echo "✅ $(t "Số đo mới nhất: $age giây trước" "Latest measurement: $age seconds ago")"
        else echo "❌ $(t "Số đo đã cũ: $((age / 60)) phút trước" "Measurements are old: $((age / 60)) minutes ago")"; rc=1; fi
    fi
    if command -v tailscale >/dev/null 2>&1; then
        target=$(web_ts_state "$port") || target=unknown
        case "$target" in
            ours)    echo "✅ Tailscale: https://$(state_get WEB_TAILNET):$WEB_TS_PORT" ;;
            funnel)  echo "❌ $(t 'Tailscale Funnel đang mở máy này ra Internet. Hãy tắt nếu không cố ý.' 'Tailscale Funnel publishes this machine to the Internet. Turn it off unless you meant it.')"; rc=1 ;;
            unknown) echo "⚠️  $(t 'Tailscale: không rõ' 'Tailscale: unknown')" ;;
            *)       if [ -n "$(state_get WEB_TAILNET)" ]; then echo "❌ $(t 'Tailscale: trang này chưa được mở lại. Chạy: sudo izz-immich web on' 'Tailscale: this page is not published again yet. Run: sudo izz-immich web on')"; rc=1
                     else echo "○  $(t 'Tailscale: chưa mở trang này' 'Tailscale: this page is not published')"; fi ;;
        esac
    fi
    return "$rc"
}

# Off means that nobody outside reaches this port, not even its notice; and an
# address in the tailnet must never lead to a port that we may lose.
web_ts_withdraw() {
    local st left
    command -v tailscale >/dev/null 2>&1 || return 0        # without the program nothing is published
    if ! st=$(web_ts_state "$(web_port)"); then
        [ -n "$(state_get WEB_TAILNET)" ] || { say_warn "$(t 'Không hỏi được Tailscale. Trang này chưa từng được mở qua Tailscale bằng công cụ.' 'Tailscale did not answer. This tool never published the page through it.')"; return 0; }
        return 1
    fi
    if [ "$st" = ours ]; then
        timeout 30 tailscale serve --https="$WEB_TS_PORT" off >>"$LOG_FILE" 2>&1 </dev/null || log "tailscale serve off failed"
    fi
    left=$(web_ts_left "$(web_port)") || return 1
    [ -z "$left" ] && return 0
    say_bad "$(t 'Tailscale vẫn dẫn tới cổng của trang' 'Tailscale still leads to the port of the page'): $left"
    return 1
}

# The port is not given back: another program would be this page for every browser
# that has paired. systemd keeps it, and server.py answers with a notice.
web_off() {
    local ok=true ts=true
    web_need_installed || return 1
    web_ts_withdraw || ts=false
    # The collector stays: it also sends the alerts and keeps the history.
    systemctl disable --now izz-immich-helper.service >>"$LOG_FILE" 2>&1 || log "disable izz-immich-helper failed"
    systemctl is-active --quiet izz-immich-helper.service && { ok=false; say_bad "izz-immich-helper: $(t 'vẫn đang chạy' 'still running')"; }
    WEB_WHY=""
    if ! { state_set WEB_OFF 1 && web_settings_write "$(web_port)" "$(state_get WEB_TAILNET)" && web_bring_up "$(web_port)"; }; then
        ok=false; say_bad "$(t 'Không chuyển được trang sang trạng thái tắt' 'The page could not be switched off')${WEB_WHY:+: $WEB_WHY}"
    fi
    if [ "$ts" = false ]; then
        say_bad "$(t "Không chắc Tailscale đã thôi mở trang này. Chạy: sudo tailscale serve --https=$WEB_TS_PORT off, rồi xem: tailscale serve status" "It is not certain that Tailscale stopped publishing this page. Run: sudo tailscale serve --https=$WEB_TS_PORT off, then look at: tailscale serve status")"
    fi
    [ "$ok" = true ] || return 1
    say_ok "$(t 'Đã tắt trang điều khiển, kể cả sau khi khởi động lại máy' 'The control panel is off, also after a reboot')"
    say_info "$(t 'Cổng của trang vẫn được giữ và chỉ hiện thông báo đang tắt, để chương trình khác không giả làm trang này.' 'The port stays taken and shows only a notice, so that no other program can pretend to be this page.')"
    say_info "$(t 'Immich, sao lưu và cảnh báo vẫn chạy. Việc đang làm dở vẫn chạy tới khi xong.' 'Immich, backups and alerts keep running. A running job continues until it is finished.')"
    say_info "$(t 'Bật lại: sudo izz-immich web on' 'Turn it on again: sudo izz-immich web on')"
    [ "$ts" = true ]
}

web_on() {
    local port; port=$(web_port)
    web_need_installed && web_need_port "$port" || return 1
    WEB_WHY=""
    if web_need_user && web_need_dirs && state_set WEB_OFF "" && web_settings_write "$port" "$(state_get WEB_TAILNET)" && web_bring_up "$port"; then
        say_ok "$(t "Trang đang chạy và trả lời đúng: http://127.0.0.1:$port" "The page is running and answers correctly: http://127.0.0.1:$port")"
        # "off" took the address in the tailnet away; whoever had one gets it back.
        [ -z "$(state_get WEB_TAILNET)" ] || web_tailscale
        return
    fi
    say_bad "$(t 'Trang không chạy được' 'The page does not work')${WEB_WHY:+: $WEB_WHY}"
    say_info "$(t 'Thử cài lại: sudo izz-immich web install' 'Try installing it again: sudo izz-immich web install')"
    return 1
}

web_remove() {
    local rel f keep=false; rel=$(web_current)
    web_need_installed && web_need_no_job || return 1
    echo "$(t 'Sẽ gỡ trang điều khiển, các dịch vụ của nó, và cảnh báo ra điện thoại, gồm cả token và danh sách người dùng của bot Telegram.' 'This removes the control panel, its services, and the alerts to your phone, including the token and the paired people of the Telegram bot.')"
    echo "$(t 'Giữ lại: ảnh, Immich, sao lưu, lịch sử, công cụ sudo izz-immich.' 'Kept: photos, Immich, backups, history, the tool sudo izz-immich.')"
    plain_yes "$(t "  Gõ 'go' để gỡ (Enter để thôi):" "  Type 'remove' to go on (Enter to stop):")" "$(t go remove)" || { say_info "$(t 'Không thay đổi gì.' 'Nothing changed.')"; return 1; }
    # Nobody holds the port afterwards, so by default nobody stays paired. Asked
    # before anything is done: a dropped line must not leave the list behind.
    echo "$(t 'Gỡ xong thì cổng của trang để trống, nên danh sách thiết bị đã ghép cũng được xoá. Cài lại thì ghép lại.' 'Afterwards nobody holds the port of the page, so the list of paired devices is deleted too. After a new installation, pair again.')"
    plain_yes "$(t "  Gõ 'giu' nếu vẫn muốn giữ danh sách, kém an toàn hơn (Enter để xoá):" "  Type 'keep' to keep the list all the same, which is less safe (Enter to delete it):")" "$(t giu keep)" && keep=true
    web_ts_withdraw || { say_bad "$(t 'Không rõ Tailscale còn mở trang này không. Chưa gỡ gì.' 'Could not tell whether Tailscale still publishes the page. Nothing was removed.')"; return 1; }
    if declare -F tele_forget >/dev/null; then tele_forget || return 1; fi
    web_take_down "$rel" || { say_bad "$(t 'Chưa gỡ hết. Xem nhật ký' 'Not everything was removed. See the log'): $LOG_FILE"; return 1; }
    if [ "$keep" = true ]; then say_info "$(t 'Giữ danh sách thiết bị ở' 'The device list is kept in') $WEB_DB_DIR"
    else
        for f in web.db web.db-journal web.db.damaged port-taken; do rm -f -- "${WEB_DB_DIR:?}/${f:?}"; done
        [ ! -e "$WEB_DB_DIR/web.db" ] || { say_bad "$(t 'Không xoá được' 'Could not delete') $WEB_DB_DIR/web.db"; return 1; }
        say_ok "$(t 'Đã xoá danh sách thiết bị' 'The device list is deleted')"
    fi
    WEB_NEW=""; WEB_PREV=""; web_prune_releases
    web_get "$(web_port)" / >/dev/null && { say_bad "$(t 'Vẫn có thứ trả lời ở cổng của trang' 'Something still answers on the port of the page')"; return 1; }
    state_write_pairs WEB_PORT "" WEB_TAILNET "" WEB_OFF "" || return 1
    say_ok "$(t 'Đã gỡ trang điều khiển' 'The control panel is removed')"
    say_info "$(t 'Lịch sử còn ở:' 'The history is still in:') $WEB_HISTORY_DIR $WEB_JOBS_DIR"
}

# ---- Tailscale: https://<machine>.<tailnet>:10443 -------------------------------------------------
# prints: funnel | ours | busy <target> | free; 1 = could not measure.
# Foreground sessions carry a configuration of their own, so all are searched.
web_ts_state() {
    local out
    out=$(timeout 15 tailscale serve status --json 2>/dev/null) || return 1
    "$WEB_PYTHON" -I -c '
import json, sys
port, target = sys.argv[1], "http://127.0.0.1:" + sys.argv[2]
top = json.loads(sys.stdin.read()) or {}
sets = [top] + list((top.get("Foreground") or {}).values())
if any(any((s.get("AllowFunnel") or {}).values()) for s in sets):
    print("funnel"); sys.exit()
found = []
for s in sets:
    for host, web in (s.get("Web") or {}).items():
        if host.rsplit(":", 1)[-1] == port:
            found += [(path, h.get("Proxy") or "other") for path, h in ((web or {}).get("Handlers") or {}).items()]
    tcp = (s.get("TCP") or {}).get(port)
    if tcp and (not tcp.get("HTTPS") or not found):
        found.append(("tcp", tcp.get("TCPForward") or "other"))
if not found: print("free")
elif set(found) == {("/", target)}: print("ours")
else: print("busy", " ".join("".join(c for c in f"{p}={t}" if c.isprintable()) for p, t in found))
' "$WEB_TS_PORT" "$1" <<< "$out" 2>>"$LOG_FILE"
}
# Every address of the tailnet, on any port, that leads to this port of ours.
# Prints nothing when there is none; 1 = could not measure.
web_ts_left() {
    local out
    out=$(timeout 15 tailscale serve status --json 2>/dev/null) || return 1
    "$WEB_PYTHON" -I -c '
import json, re, sys
top = json.loads(sys.stdin.read()) or {}
found = set()
for s in [top] + list((top.get("Foreground") or {}).values()):
    ways = [(host + path, h.get("Proxy")) for host, web in (s.get("Web") or {}).items() for path, h in ((web or {}).get("Handlers") or {}).items()]
    ways += [("tcp " + port, t.get("TCPForward")) for port, t in (s.get("TCP") or {}).items()]
    found |= {"".join(c for c in name if c.isprintable()) for name, to in ways if re.search(r"(^|[:/])" + sys.argv[1] + r"(/|$)", to or "")}
print(" ".join(sorted(found)))
' "$1" <<< "$out" 2>>"$LOG_FILE"
}
web_ts_off() {
    timeout 30 tailscale serve --https="$WEB_TS_PORT" off >>"$LOG_FILE" 2>&1 </dev/null || log "tailscale serve off failed"
    [ "$(web_ts_state "$(web_port)")" = free ] || { say_bad "$(t "Chưa gỡ được cổng $WEB_TS_PORT khỏi Tailscale" "Could not remove port $WEB_TS_PORT from Tailscale")"; return 1; }
    web_host_save ""
}
web_restart_page() {
    web_enabled || return 0
    systemctl restart izz-immich-web.service >>"$LOG_FILE" 2>&1 && web_check_page "$1" "$WEB_WAIT_SEC"
}

web_tailscale() {
    local port host st who body i
    port=$(web_port)
    web_need_installed || return 1
    command -v tailscale >/dev/null 2>&1 || { say_bad "$(t 'Chưa cài Tailscale. Vào sudo izz-immich, mục Truy cập từ xa.' 'Tailscale is not installed. Open sudo izz-immich, Remote access.')"; return 1; }
    st=$(web_ts_state "$port") || { say_bad "$(t 'Không rõ Tailscale đang mở những gì. Chưa thay đổi gì.' 'Could not tell what Tailscale publishes. Nothing was changed.')"; return 1; }
    case "${1:-}" in
        "") ;;
        off) case "$st" in
                free) web_host_save "" && say_info "$(t 'Trang này không mở qua Tailscale.' 'This page is not published through Tailscale.')" ;;
                ours) web_ts_off && web_restart_page "$port" && say_ok "$(t 'Đã thôi mở trang qua Tailscale' 'The page is no longer published through Tailscale')" ;;
                *)    say_bad "$(t "Không động tới, vì đây không phải cấu hình của trang này: $st" "Not touched, because this is not the setting of this page: $st")"; false ;;
             esac; return ;;
        *) say_bad "$(t 'Không hiểu' 'Unknown option'): $1"; return 2 ;;
    esac
    case "$st" in
        funnel) say_bad "$(t 'Tailscale Funnel đang mở máy này ra Internet. Hãy tắt Funnel trước, rồi chạy lại. Xem: tailscale funnel status' 'Tailscale Funnel publishes this machine to the Internet. Turn Funnel off first, then run this again. See: tailscale funnel status')"; return 1 ;;
        busy*)  say_bad "$(t "Cổng HTTPS $WEB_TS_PORT đang thuộc dịch vụ khác: ${st#busy }. Không ghi đè." "HTTPS port $WEB_TS_PORT belongs to another service: ${st#busy }. Not overwritten.")"; return 1 ;;
    esac
    # A program that already has the port would lose it to Tailscale, or the other way round.
    who=$(web_port_owner "$WEB_TS_PORT") || { say_bad "$(t "Không rõ cổng $WEB_TS_PORT có bận không. Dừng lại." "Could not tell whether port $WEB_TS_PORT is in use. Stopping.")"; return 1; }
    case "$who" in free|tailscaled) ;; *) say_bad "$(t "Cổng $WEB_TS_PORT đang do chương trình khác dùng: $who" "Port $WEB_TS_PORT is used by another program: $who")"; return 1 ;; esac
    host=$(get_ts_hostname) || host=""
    [[ "$host" =~ ^[a-z0-9-]+(\.[a-z0-9-]+)+$ ]] || { say_bad "$(t 'Máy chưa có tên trong Tailscale. Đăng nhập (sudo tailscale up), rồi bật MagicDNS và HTTPS Certificates tại https://login.tailscale.com/admin/dns' 'This machine has no Tailscale name. Sign in (sudo tailscale up), then enable MagicDNS and HTTPS Certificates at https://login.tailscale.com/admin/dns')"; return 1; }
    web_check_page "$port" || { say_bad "$(t 'Trang chưa chạy' 'The page is not running'): $WEB_WHY"; return 1; }

    # The page answers only to host names it was told about, so tell it first.
    if ! web_host_save "$host" || ! web_restart_page "$port"; then
        say_bad "$(t 'Trang không nhận tên máy mới' 'The page did not accept the new host name')"
        web_host_save ""; web_restart_page "$port"; return 1
    fi
    # Without HTTPS in the tailnet this command waits for a click in a browser.
    if [ "$st" = free ]; then timeout 60 tailscale serve --bg --https="$WEB_TS_PORT" "http://127.0.0.1:$port" >>"$LOG_FILE" 2>&1 </dev/null || log "tailscale serve failed"; fi
    if [ "$(web_ts_state "$port")" != ours ]; then
        say_bad "$(t 'Tailscale không nhận. Hãy bật HTTPS Certificates tại https://login.tailscale.com/admin/dns rồi chạy lại.' 'Tailscale refused. Enable HTTPS Certificates at https://login.tailscale.com/admin/dns, then run this again.')"
        web_host_save ""; web_restart_page "$port"; return 1
    fi
    say_info "$(t 'Đang chờ chứng chỉ HTTPS (tối đa 90 giây)' 'Waiting for the HTTPS certificate (up to 90 seconds)')"
    for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18; do
        body=$(curl -fsS --noproxy '*' --max-time 5 "https://$host:$WEB_TS_PORT/api/session" 2>/dev/null) || body=""
        if grep -qE '"paired": *false' <<< "$body"; then
            say_ok "$(t 'Mở được qua Tailscale' 'Available through Tailscale'): https://$host:$WEB_TS_PORT"
            say_info "$(t 'Ghép điện thoại: sudo izz-immich web pair' 'Pair a phone: sudo izz-immich web pair')"
            return 0
        fi
        [ "$i" = 18 ] || sleep 5
    done
    say_warn "$(t "Đã đặt nhưng CHƯA xác minh được https://$host:$WEB_TS_PORT. Thử mở trên điện thoại, hoặc bỏ: sudo izz-immich web tailscale off" "It is set but NOT verified: https://$host:$WEB_TS_PORT. Try it on your phone, or undo: sudo izz-immich web tailscale off")"
    return 1
}
