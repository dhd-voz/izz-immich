#!/usr/bin/env bash
# =============================================================================
#  izz-immich — Immich Server Control Center
#  Version : 4.1.0
#  Author  : DHD@VOZ
#  Home    : https://izz-immich.dhd-690.workers.dev
#  Source  : https://github.com/dhd-voz/izz-immich
#  License : MIT (see LICENSE)
#
#  DISCLAIMER: This tool runs as root and performs destructive operations
#  (firewall changes, package removal, data deletion). It is provided free of
#  charge WITHOUT WARRANTY OF ANY KIND. Back up important data before use.
#  The author accepts no liability for data loss or system damage.
#
#  Full system mutation support: Ubuntu 24.04 LTS only.
#  Other apt/dpkg systems run in safe mode: no package/repository/driver changes.
# =============================================================================

set -uo pipefail
# Conservative default permissions for EVERYTHING this process creates: state,
# temporary files, reports and generated configs may hold secrets. Files that
# must be world-readable (the local homepage) are chmod'ed explicitly.
umask 077
export TERM="${TERM:-xterm-256color}"

VERSION="4.1.0"
TERMS_VERSION="5"          # bump when the disclaimer or the risk scope changes
PROJECT_URL="https://izz-immich.dhd-690.workers.dev"
REPO_URL="https://github.com/dhd-voz/izz-immich"
ISSUES_URL="${REPO_URL}/issues"
IMMICH_UPSTREAM_REPO="https://github.com/immich-app/immich"
# Highest Immich MAJOR this release has been tested with. Nothing in this tool
# may move an installation past it: a new major changes the database image and
# the Compose layout, and Immich does not support downgrades.
IMMICH_MAX_MAJOR=4
# A new installation starts on this major. v4 is reached by the upgrade only.
IMMICH_INSTALL_MAJOR=3
# First release with every security fix known when this version was published.
# v3.4.3 fixes a critical remote code execution through uploaded files.
IMMICH_SECURITY_FLOOR="v3.4.3"

DEFAULT_APP_DIR="/opt/immich-app"
DEFAULT_PORT="2283"
STATE_DIR="/var/lib/izz-immich"
STATE_FILE="${STATE_DIR}/state"
STATE_LOCK="${STATE_DIR}/state.lock"
API_KEY_FILE="${STATE_DIR}/api-key"
LOG_FILE="/var/log/izz-immich.log"
GLOBAL_LOCK="/run/izz-immich.lock"
# One OPERATION lock shared by every workflow that changes the database,
# Compose files or data configuration — including the nightly backup job —
# so a backup can never run while Repair recreates containers or Restore
# swaps the database. It is held per operation, not while idling in a menu.
OP_LOCK="/run/izz-immich-op.lock"
BACKUP_MOUNT="/mnt/immich-backup"
SRC_PREFIX="/mnt/izz-src"
HOMEPAGE_FILE="/opt/izz-immich/home.html"
HWACCEL_FILE="izz-hwaccel.yml"
ROLLBACK_MIN=10
MIN_OK_SETS=3                # retention never deletes the newest N valid backup sets
PULL_STALL_SEC=900           # abort after 15 min with no pull-output progress
BACKUP_WARN_GB=20            # dashboard warns below this free space on the backup disk
BACKUP_ONCALENDAR="*-*-* 03:17:00"  # avoid Immich internal DB backup at 02:00
NEED_RELOGIN=false
ESP_GUID="c12a7328-f81f-11d2-ba4b-00a0c93ec93b"

# Supply-chain pins. These are IMMUTABLE maintainer-selected references.
# Updating a dependency is an explicit source-code change, never TOFU at a
# user's first run. apfs-fuse's submodule commits are fixed by the parent SHA.
APFS_FUSE_REPO="https://github.com/sgan81/apfs-fuse.git"
APFS_FUSE_COMMIT="66b86bd525e8cb90f9012543be89b1f092b75cf3"
IMMICH_CLI_IMAGE="ghcr.io/immich-app/immich-cli@sha256:2db17e7205f997a8d860dea04f9dc94b8ed366dc36e4281b0f564f578ec783ba"
NVIDIA_TEST_IMAGE="ubuntu@sha256:008173c23f95b170204355c12626cb5a965d779a7e1283b09e9cffbb1bf33ca3"
UFW_DOCKER_COMMIT="78366b6afe6e566cd53f7e55341889c2e3c863e7"
UFW_DOCKER_URL="https://raw.githubusercontent.com/chaifeng/ufw-docker/${UFW_DOCKER_COMMIT}/ufw-docker"
# SHA-256 of that file, computed from the commit itself (git blob 3092e9d1).
# Change it together with the commit; a mismatch is never executed.
UFW_DOCKER_SHA256="c3e5f0bf6061a3a2e7d7ac06abc80665707d2f4c91e90d76f22e4168863fb472"
UFW_DOCKER_BIN="/usr/local/bin/ufw-docker"
# Primary key of Docker's apt repository, as published in docs.docker.com.
DOCKER_APT_KEY_FPR="9DC858229FC7DD38854AE2D88D81803C0EBFCD88"
FW_SYNC_SCRIPT="/usr/local/bin/izz-immich-firewall-sync.sh"
FW_SYNC_SERVICE="/etc/systemd/system/izz-immich-firewall-sync.service"
FW_SYNC_TIMER="/etc/systemd/system/izz-immich-firewall-sync.timer"
FW_SUBNET_HASH_FILE="${STATE_DIR}/docker-subnets.sha256"
FW_ROLLBACK_SCRIPT="/usr/local/bin/izz-firewall-rollback.sh"
FW_ROLLBACK_LOCK="/run/izz-immich-fw-rollback.lock"
FW_DEADMAN_SCRIPT="/usr/local/bin/izz-firewall-deadman.sh"
FW_DEADMAN_SERVICE="/etc/systemd/system/izz-rollback.service"
FW_DEADMAN_TIMER="/etc/systemd/system/izz-rollback.timer"
FW_DEADMAN_FILE="${STATE_DIR}/fw-deadman"       # exists: a network change awaits confirmation
FW_DEADMAN_LAST="${STATE_DIR}/fw-deadman.last"  # what the last automatic rollback did

WORK_DIR=""                  # private temp dir, created in main()

# -----------------------------------------------------------------------------
# Internationalisation
# Menus are hard-coded bilingual (users must be able to navigate in either
# language). Detailed terminal output uses t() and follows the chosen language.
# -----------------------------------------------------------------------------
LANG_UI="vi"
t() { if [ "$LANG_UI" = "en" ]; then printf '%s' "$2"; else printf '%s' "$1"; fi; }

BACKTITLE="izz-immich v${VERSION} | DHD@VOZ | ${PROJECT_URL}"
footer_msg() { printf '⚠️  %s' "$(t 'Sao lưu dữ liệu trước khi bắt đầu' 'Back up your data before starting')"; }

# The language before anybody has chosen one: Vietnamese when the person's own
# session is Vietnamese, else English. Under sudo that is the session behind it,
# because sudo may hand over only a part of the environment.
LOCALE_FILE="/etc/default/locale"
lang_default() {
    local l="" pid="$$" i uid
    if [ -n "${SUDO_UID:-}" ]; then
        for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
            pid=$(awk '/^PPid:/{print $2; exit}' "$PROC_DIR/$pid/status" 2>/dev/null)
            [[ "$pid" =~ ^[0-9]+$ ]] && [ "$pid" -gt 1 ] || break
            uid=$(awk '/^Uid:/{print $2; exit}' "$PROC_DIR/$pid/status" 2>/dev/null)
            [ "$uid" = "$SUDO_UID" ] || continue
            l=$({ tr '\0' '\n' < "$PROC_DIR/$pid/environ"; } 2>/dev/null | lang_of_env)
            break
        done
    fi
    [ -n "$l" ] || l="${LC_ALL:-${LC_MESSAGES:-${LANG:-}}}"
    [ -n "$l" ] || l=$({ tr -d "\"'" < "$LOCALE_FILE"; } 2>/dev/null | lang_of_env)
    case "$l" in vi|vi[_.@-]*) echo vi ;; *) echo en ;; esac
}
# stdin: NAME=value lines; the first that is set wins, as in the C library.
lang_of_env() { awk -F= '/^(LC_ALL|LC_MESSAGES|LANG)=/{v[$1]=$2} END{print (v["LC_ALL"] != "" ? v["LC_ALL"] : v["LC_MESSAGES"] != "" ? v["LC_MESSAGES"] : v["LANG"])}'; }

# -----------------------------------------------------------------------------
# Logging and terminal output
# -----------------------------------------------------------------------------
log()      { echo "[$(date '+%F %T')] $*" >> "$LOG_FILE" 2>/dev/null; }
say()      { echo "$*"; log "$*"; }
say_ok()   { echo "✅ $*"; log "OK: $*"; }
say_bad()  { echo "❌ $*"; log "FAIL: $*"; }
say_warn() { echo "⚠️  $*"; log "WARN: $*"; }
say_info() { echo "ℹ️  $*"; log "INFO: $*"; }

hr()    { echo "──────────────────────────────────────────────────────────────"; }
banner() {
    echo ""
    echo "╔══════════════════════════════════════════════════════════════╗"
    printf "║  %-58s  ║\n" "$1"
    echo "╚══════════════════════════════════════════════════════════════╝"
}

msg()  { whiptail --backtitle "$BACKTITLE" --msgbox "$1" "${2:-12}" "${3:-72}" 3>&1 1>&2 2>&3; }
ask()  { whiptail --backtitle "$BACKTITLE" --yesno  "$1" "${2:-12}" "${3:-72}" 3>&1 1>&2 2>&3; }

pause_return() {
    echo ""
    echo "$(t 'Bấm Enter để quay lại menu...' 'Press Enter to return to the menu...')"
    read -r < /dev/tty
}

# -----------------------------------------------------------------------------
# Numeric safety helpers
#
# "grep -c ... || echo 0" is a trap: grep -c ALREADY prints 0 when nothing
# matches but exits 1, so the fallback prints a SECOND "0" and the variable
# becomes "0\n0" — every later [ -eq ] then fails with "Illegal number".
# The same applies to curl: -w '%{http_code}' prints 000 on a transport error
# and exits non-zero, so "|| echo 000" produced "000000".
# -----------------------------------------------------------------------------
to_int() {
    local v="${1:-}"
    v="${v%%$'\n'*}"                  # keep the first line only
    [[ "$v" =~ ^[0-9]+$ ]] && printf '%s' "$v" || printf '0'
}

# count_matches <grep-args...>  — reads stdin, always prints ONE integer
count_matches() {
    local n
    n=$(grep -c "$@" 2>/dev/null) || true
    to_int "$n"
}

# http_status <url> [timeout] — prints a 3-digit HTTP status. Transport
# failures (no connection, timeout) print 000 AND return 1, so callers can
# tell "server answered with an error" apart from "nothing answered at all".
http_status() {
    local out rc
    out=$(curl -s -o /dev/null -w '%{http_code}' --max-time "${2:-5}" "$1" 2>/dev/null); rc=$?
    [[ "$out" =~ ^[0-9]{3}$ ]] || out="000"
    printf '%s' "$out"
    [ "$rc" -eq 0 ] && [ "$out" != "000" ]
}

# Read one KEY=value from an env file WITHOUT sourcing it (sourcing would
# execute arbitrary content with root privileges).
env_get() {
    local key="$1" file="$2" v
    [ -f "$file" ] || return 1
    v=$(grep -m1 "^${key}=" "$file" 2>/dev/null | cut -d= -f2-) || true
    v="${v%$'\r'}"
    v="${v#\"}"; v="${v%\"}"; v="${v#\'}"; v="${v%\'}"
    printf '%s' "$v"
}

# Replace or append KEY=value in an env file, then VERIFY the result.
# awk receives the value through the environment, so NO character is special:
# sed treated "&" as "the matched text", "\" as an escape and "|" as our
# delimiter, which corrupted perfectly valid passwords. Only a newline is
# rejected (it cannot be represented in a KEY=value line). The file is
# written to a same-directory temp file, metadata copied, then atomically renamed.
env_set() {
    local key="$1" val="$2" file="$3" tmp
    [[ "$key" =~ ^[A-Z_][A-Z0-9_]*$ ]] || { say_bad "env_set: invalid key $key"; return 1; }
    [[ "$val" == *$'\n'* ]] && { say_bad "env_set: newline in value for $key"; return 1; }
    [ -f "$file" ] || { say_bad "env_set: missing file $file"; return 1; }
    tmp=$(mktemp "${file}.XXXXXX") || return 1
    K="$key" V="$val" awk '
        BEGIN { k = ENVIRON["K"]; v = ENVIRON["V"]; done = 0 }
        index($0, k "=") == 1 { if (!done) print k "=" v; done = 1; next }
        { print }
        END { if (!done) print k "=" v }' "$file" > "$tmp" 2>/dev/null \
      || { rm -f "$tmp"; return 1; }
    chown --reference="$file" "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
    chmod --reference="$file" "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
    sync -f "$tmp" 2>/dev/null || sync
    mv -f "$tmp" "$file" || { rm -f "$tmp"; return 1; }
    [ "$(env_get "$key" "$file")" = "$val" ]
}

# -----------------------------------------------------------------------------
# Locking
# A tool that edits Docker, firewalls, mounts and databases must never run
# twice at once: two SSH sessions, or a restore racing the nightly backup,
# produce unpredictable states. flock locks are released automatically when
# the process dies, so a crash cannot leave a stale lock behind.
# -----------------------------------------------------------------------------
acquire_global_lock() {
    exec 9>"$GLOBAL_LOCK" || return 1
    if ! flock -n 9; then
        echo "❌ $(t 'Đang có một phiên izz-immich khác chạy trên máy này.' \
                    'Another izz-immich session is already running on this machine.')"
        echo "   $(t 'Hãy đóng phiên đó trước.' 'Close that session first.')"
        exit 1
    fi
}

# -----------------------------------------------------------------------------
# APT with lock waiting
# unattended-upgrades (which this tool can enable) holds the dpkg lock
# regularly. Calling apt-get during that window fails, and several installs
# used to be fire-and-forget — the failure only surfaced later as a confusing
# "mount failed". Every apt call goes through apt_get.
# -----------------------------------------------------------------------------
apt_wait() {
    local i
    for i in $(seq 1 60); do
        if ! fuser /var/lib/dpkg/lock-frontend /var/lib/dpkg/lock \
                   /var/lib/apt/lists/lock /var/cache/apt/archives/lock >/dev/null 2>&1; then
            return 0
        fi
        [ "$i" = 1 ] && say_info "$(t 'Đang chờ một tiến trình cài đặt khác (tối đa 5 phút)...' \
                                      'Waiting for another package process (up to 5 minutes)...')"
        sleep 5
    done
    say_bad "$(t 'Trình quản lý gói bị khoá quá 5 phút' 'The package manager has been locked for over 5 minutes')"
    return 1
}
pkg_installed() {
    [ "$(dpkg-query -W -f='${Status}' "$1" 2>/dev/null)" = "install ok installed" ]
}
apt_mutation_allowed() {
    [ "$PLATFORM_CAN_MUTATE" = true ] || {
        say_bad "$(t 'Chỉ Ubuntu 24.04 được phép cài/gỡ/thay đổi gói hệ thống.' \
                     'Package installation/removal is allowed only on Ubuntu 24.04.')"
        return 1
    }
}
apt_get() {
    apt_mutation_allowed || return 1
    apt_wait || return 1
    DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=120 "$@"
}
# Install packages only when apt itself succeeds AND every package reaches
# dpkg state "install ok installed".  dpkg -s alone also succeeds for the
# residual-config (rc) state and therefore is not a valid installation check.
apt_install() {
    local p rc
    local -a missing=()
    apt_mutation_allowed || return 1
    apt_get install -y "$@" 2>&1 | tee -a "$LOG_FILE" | tail -3
    rc=${PIPESTATUS[0]}
    if [ "$rc" -ne 0 ]; then
        say_bad "$(t "apt thất bại (mã $rc)" "apt failed (code $rc)")"
        return "$rc"
    fi
    for p in "$@"; do
        [[ "$p" == -* ]] && continue
        if [ "$(dpkg-query -W -f='${Status}' "$p" 2>/dev/null)" != "install ok installed" ]; then
            missing+=("$p")
        fi
    done
    if [ ${#missing[@]} -gt 0 ]; then
        say_bad "$(t 'Chưa cài hoàn chỉnh' 'Not fully installed'): ${missing[*]}"
        return 1
    fi
    return 0
}

# -----------------------------------------------------------------------------
# Persistent state — atomic and locked.
# Each write uses a unique temp file in the same directory (so mv is atomic)
# under an exclusive lock, and values are validated so a newline or "=" in a
# value cannot corrupt the file.
# -----------------------------------------------------------------------------
# state_write_pairs KEY VALUE [KEY VALUE ...]
# A whole state update is built in a temp file and committed by atomic rename
# only after every read/write/validation step succeeds. ENOSPC/EIO can never
# replace a good state file with a partial one.
state_write_pairs() {
    [ $(( $# % 2 )) -eq 0 ] || return 1
    local tmp work key val rc=0
    mkdir -p "$STATE_DIR" || return 1
    (
        flock -x 8 || exit 1
        tmp=$(mktemp "${STATE_FILE}.XXXXXX") || exit 1
        work=$(mktemp "${STATE_FILE}.work.XXXXXX") || { rm -f "$tmp"; exit 1; }
        if [ -f "$STATE_FILE" ]; then
            cat "$STATE_FILE" > "$tmp" || { rm -f "$tmp" "$work"; exit 1; }
        else
            : > "$tmp" || { rm -f "$tmp" "$work"; exit 1; }
        fi
        while [ "$#" -gt 0 ]; do
            key="$1"; val="$2"; shift 2
            [[ "$key" =~ ^[A-Z_][A-Z0-9_]*$ ]] || { rc=1; break; }
            [[ "$val" != *$'\n'* ]] || { rc=1; break; }
            awk -v k="$key" 'index($0,k"=")!=1 {print}' "$tmp" > "$work" || { rc=1; break; }
            printf '%s=%s\n' "$key" "$val" >> "$work" || { rc=1; break; }
            cat "$work" > "$tmp" || { rc=1; break; }
        done
        if [ "$rc" -eq 0 ]; then
            # fsync is not universally available as a command; sync -f flushes
            # the temp file's filesystem before the atomic rename on Ubuntu.
            sync -f "$tmp" 2>/dev/null || sync
            mv -f "$tmp" "$STATE_FILE" || rc=1
            [ "$rc" -eq 0 ] && chmod 600 "$STATE_FILE" 2>/dev/null
        fi
        rm -f "$tmp" "$work"
        exit "$rc"
    ) 8>"$STATE_LOCK"
}
state_set() {
    state_write_pairs "$1" "$2" || {
        log "state_set FAILED: key=$1 (filesystem full/I/O error?)"
        return 1
    }
}
state_get() {
    [ -f "$STATE_FILE" ] || { echo ""; return; }
    grep -m1 "^$1=" "$STATE_FILE" 2>/dev/null | cut -d= -f2- || echo ""
}

# -----------------------------------------------------------------------------
# run_step — verified action, without eval.
#
#   run_step "<description>" <command> [args...] ::: <verify-command> [args...]
#
# Both sides are executed as argument arrays, never as strings, so quoting
# cannot break them and nothing is re-parsed by the shell. Three outcomes are
# reported distinctly:
#   0  action succeeded AND verification passed
#   1  action FAILED (even if the target state happens to exist already)
#   2  action succeeded but verification FAILED
#   3  misuse (missing verification) — refused on purpose
# -----------------------------------------------------------------------------
run_step() {
    local desc="$1"; shift
    local -a act=() verify_cmd=()
    local a sep=false
    for a in "$@"; do
        if [ "$a" = ":::" ]; then sep=true; continue; fi
        if $sep; then verify_cmd+=("$a"); else act+=("$a"); fi
    done
    if [ ${#act[@]} -eq 0 ] || [ ${#verify_cmd[@]} -eq 0 ]; then
        say_bad "run_step('$desc'): $(t 'thiếu lệnh xác minh — từ chối chạy' 'missing verification — refusing')"
        return 3
    fi

    say "▶ $desc"
    "${act[@]}" 2>&1 | tee -a "$LOG_FILE"
    local arc=${PIPESTATUS[0]}

    if [ "$arc" -ne 0 ]; then
        if "${verify_cmd[@]}" >/dev/null 2>&1; then
            say_warn "$desc — $(t "lệnh báo lỗi (mã $arc) dù trạng thái đích đã có sẵn" \
                                  "command failed (code $arc) although the target state already exists")"
        else
            say_bad "$desc — $(t "lệnh thất bại (mã $arc)" "command failed (code $arc)")"
        fi
        return 1
    fi
    if "${verify_cmd[@]}" >/dev/null 2>&1; then
        say_ok "$desc"
        return 0
    fi
    say_bad "$desc — $(t 'lệnh chạy xong nhưng XÁC MINH THẤT BẠI' 'command ran but VERIFICATION FAILED')"
    return 2
}

# -----------------------------------------------------------------------------
# confirm_danger — multi-layer confirmation for irreversible operations.
# One layer INVERTS the question so that a reflex "y" keeps the data.
# -----------------------------------------------------------------------------
confirm_danger() {
    local what="$1" word="$2" ans i
    clear
    banner "$(t 'THAO TÁC KHÔNG THỂ HOÀN TÁC' 'IRREVERSIBLE OPERATION')"
    echo ""; echo "$what"; echo ""; hr
    echo "$(t 'XÁC NHẬN 1/2 — Bạn có muốn GIỮ LẠI dữ liệu không?' \
             'CONFIRM 1/2 — Do you want to KEEP the data?')"
    read -rp "  $(t "Gõ 'giu' để GIỮ (an toàn), 'xoa' để tiếp tục: " \
                    "Type 'keep' to KEEP (safe), 'delete' to proceed: ")" ans < /dev/tty
    case "$ans" in
        xoa|delete) ;;
        *) say_ok "$(t 'Đã GIỮ LẠI. Không thay đổi gì.' 'KEPT. Nothing changed.')"; return 1 ;;
    esac
    echo ""
    echo "$(t 'XÁC NHẬN 2/2 — Gõ chính xác để chắc chắn không nhầm:' \
             'CONFIRM 2/2 — Type exactly to be sure you target the right thing:')"
    read -rp "  ${word}: " ans < /dev/tty
    if [ "$ans" != "$word" ]; then
        say_bad "$(t 'Không khớp — HUỶ' 'Mismatch — CANCELLED')"
        return 1
    fi
    echo ""
    for i in 5 4 3 2 1; do
        printf "\r  $(t 'Bắt đầu sau %s giây... (Ctrl+C để huỷ) ' 'Starting in %s seconds... (Ctrl+C to cancel) ')" "$i"
        sleep 1
    done
    echo ""
    return 0
}

# ---- Addresses for people who are not sitting at the server ----------------
# True when "localhost" would mean the reader's own computer or phone: an SSH
# session (also with X forwarding), or a machine without a desktop.
session_is_remote() {
    [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] || return 0
    dies_with_ssh
}

# IPv4 address of this machine on the home network. Taken from the interface of
# the default route, so the address of a Docker bridge is never returned.
lan_ip() {
    local dev
    dev=$(ip -4 route show default 2>/dev/null | sed -n 's/.* dev \([^ ]*\).*/\1/p' | head -1)
    [ -n "$dev" ] || return 1
    ip -4 -o addr show dev "$dev" scope global 2>/dev/null \
        | awk -v d="$dev" '$2 == d { sub(/\/.*/, "", $4); print $4; exit }'
}

# Address for devices in the user's Tailscale network, only when it can work:
# "tailscale serve" publishes THIS port, or the port itself listens there.
immich_tailscale_url() {
    local port="$1" u a
    [ "$TS_OK" = true ] || return 1
    u=$(quick 5 tailscale serve status 2>/dev/null | awk -v a="http://127.0.0.1:$port" -v b="http://localhost:$port" '
        /^https:\/\// { u=$1; next }
        !done && index($0, "|-- / proxy ") == 1 && ($NF == a || $NF == b) { print u; done=1 }')
    if [ -z "$u" ] && [ -n "$TS_HOST" ]; then
        a=$(port_local_addrs "$port")
        if grep -qE '^(0\.0\.0\.0|\*|\[::\]):' <<< "$a" || grep -qE "$TAILNET_RE" <<< "$a"; then
            u="http://${TS_HOST}:${port}"
        fi
    fi
    [ -n "$u" ] && printf '%s' "$u"
}

# The address of THIS server that the current ssh session came in on; 1 when
# unknown. sudo strips SSH_CONNECTION, so the parent processes are asked too.
# A hint for a command we print, NOT a security decision: the environment can be
# set by the user or be old (tmux). Who may do what is ssh_origin's question.
ssh_server_addr() {
    local c="${SSH_CONNECTION:-}" p="$$" n=0 a
    while [ -z "$c" ] && [[ "$p" =~ ^[0-9]+$ ]] && [ "$p" -gt 1 ] && [ "$n" -lt 64 ]; do
        c=$(tr '\0' '\n' 2>/dev/null < "$PROC_DIR/$p/environ" | sed -n 's/^SSH_CONNECTION=//p' | head -1)
        p=$(proc_field "$p" PPid); n=$((n + 1))
    done
    a=$(awk '{print $3}' <<< "$c"); a="${a#::ffff:}"
    case "$a" in 127.*|::1) return 1 ;; esac
    is_ip_literal "$a" || return 1
    printf '%s' "$a"
}

# IPv4 addresses of the real network cards, one per line, the one of the default
# route first. Bridges of Docker and virtual machines lead nowhere from outside.
own_ipv4s() {
    local first
    first=$(lan_ip) || first=""
    { [ -z "$first" ] || echo "$first"
      ip -4 -o addr show scope global 2>/dev/null \
          | awk '$2 !~ /^(lo$|docker|br-|veth|virbr|tailscale)/ { sub(/\/.*/, "", $4); print $4 }'
    } | awk 'NF && !seen[$0]++'
}

# user@host for a sample ssh command: the address this session already reached,
# else the one that suits the network the admin comes from.
# Returns 0 when the session proves the address, 2 when it is a guess.
ssh_login_hint() {
    local u="${SUDO_USER:-}" h rc=0
    [ -n "$u" ] || u=$(logname 2>/dev/null) || u=root
    if ! h=$(ssh_server_addr); then
        h=""; rc=2
        if is_tailnet_addr "$(ssh_origin)"; then
            h="${TS_HOST:-}"
            [ -n "$h" ] || h=$(get_ts_hostname) || h=""
            [ -n "$h" ] || [ "$TS_OK" != true ] || h="$TS_IP"
        fi
        [ -n "$h" ] || h=$(lan_ip) || h=$(own_ipv4s | head -1)
    fi
    [ -n "$h" ] || h="$(t '<địa-chỉ-máy-chủ>' '<server-address>')"
    printf '%s@%s' "$u" "$h"
    return "$rc"
}

# best_immich_url <port> — the address the reader can really open.
# Returns 0 with one URL, or 1 with instructions (several lines) when Immich is
# reachable only from the server itself. Never turn the second case into a QR.
best_immich_url() {
    local port="$1" url a
    if ! session_is_remote; then printf 'http://localhost:%s' "$port"; return 0; fi
    url=$(immich_tailscale_url "$port") && { printf '%s' "$url"; return 0; }
    if port_is_lan_open "$port"; then
        a=$(port_local_addrs "$port" | grep -vE "$LOOPBACK_RE" | grep -vE "$TAILNET_RE")
        if grep -qE '^(0\.0\.0\.0|\*|\[::\]):' <<< "$a"; then a=$(lan_ip) || a=""
        else a="${a%%$'\n'*}"; a="${a%:*}"; fi
        [ -n "$a" ] && { printf 'http://%s:%s' "$a" "$port"; return 0; }
    fi
    printf '%s' "$(t "http://localhost:${port} (chỉ mở được ngay trên máy chủ)
Từ máy khác: chạy lệnh dưới đây và để cửa sổ đó mở, rồi vào
http://localhost:${port} trên máy đó.
  ssh -L ${port}:127.0.0.1:${port} $(ssh_login_hint)" \
                     "http://localhost:${port} (opens only on the server itself)
From another computer: run this command, keep its window open, then
visit http://localhost:${port} on that computer.
  ssh -L ${port}:127.0.0.1:${port} $(ssh_login_hint)")"
    return 1
}

# Launch the browser as the REAL user. Descriptors 7 and 9 carry the
# operation and global locks; a browser that inherited them would keep the
# tool "already running" long after it exited.
open_url() {
    local url="$1" label="$2" hint="${3:-}" remote=false qr=true p
    session_is_remote && remote=true
    if [ "$remote" = true ]; then
        case "$url" in
            http://localhost:*|http://127.0.0.1:*)
                p="${url#http://*:}"
                url=$(best_immich_url "${p%%/*}") || qr=false ;;
            file://*)
                url="${url} $(t '(chỉ mở được ngay trên máy chủ)' '(opens only on the server itself)')"; qr=false ;;
        esac
    fi
    echo ""
    echo "  🔗 ${label}"
    printf '%s\n' "$url" | sed 's/^/     /'
    [ -n "$hint" ] && echo "     → ${hint}"

    if [ "$remote" = true ]; then
        [ "$qr" = true ] || return 0
        if command -v qrencode >/dev/null 2>&1; then
            echo ""
            qrencode -t ANSI256 -m 2 "$url" 2>/dev/null || true
            echo "     $(t 'Quét mã QR bằng điện thoại' 'Scan the QR code with your phone')"
        else
            echo "     $(t 'Mở địa chỉ này trên máy tính hoặc điện thoại của bạn' \
                           'Open this address on your own computer or phone')"
        fi
        return 0
    fi

    local u uid
    u="${SUDO_USER:-${USER:-root}}"
    uid=$(id -u "$u" 2>/dev/null) || uid=""
    [[ "$uid" =~ ^[0-9]+$ ]] || return 0
    # Never launch a graphical browser as root. Show the URL/QR only.
    [ "$uid" -eq 0 ] && { say_info "$(t 'Không tự mở trình duyệt bằng root' 'Not opening a browser as root')"; return 0; }
    if ask "$(t 'Mở trang này trong trình duyệt?' 'Open this page in a browser?')\n\n${label}\n${url}" 11 72; then
        sudo -u "$u" DISPLAY="${DISPLAY:-:0}" XDG_RUNTIME_DIR="/run/user/${uid}" \
            xdg-open "$url" >/dev/null 2>&1 7>&- 9>&- &
        sleep 1
    fi
}

# Distinguish "user declined" (remember it) from "install failed" (ask again
# next time — it may have been a transient repository error).
maybe_install_qrencode() {
    command -v qrencode >/dev/null 2>&1 && return 0
    [ "$PLATFORM_CAN_MUTATE" = true ] || return 1
    [ "$(state_get QR_DECLINED)" = "1" ] && return 1
    if ask "$(t 'Cài gói qrencode để hiện mã QR cho các đường dẫn?\n(giúp mở nhanh trên điện thoại khi bạn dùng SSH)' \
                'Install qrencode to display QR codes for links?\n(handy for opening services on your phone over SSH)')" 11 72; then
        if apt_install qrencode >/dev/null 2>&1; then
            return 0
        fi
        log "qrencode install failed — will ask again next time"
        return 1
    fi
    state_set QR_DECLINED 1
    return 1
}

# -----------------------------------------------------------------------------
# Signal handling and cleanup
#
# Ctrl+C, a dropped SSH connection (SIGHUP) or SIGTERM must not leave FUSE
# mounts, activated RAID arrays or half-applied firewall changes behind.
# Cleanup only touches resources THIS session created — tracked explicitly —
# never anything that existed before the tool started.
# -----------------------------------------------------------------------------
IN_UPLOAD=false
IMPORT_CANCELLED=false
IMPORT_SESSION_ACTIVE=false
FW_TXN_ACTIVE=false
# Hardware / remote facts (filled by scan_hardware; defaults keep set -u safe)
TS_OK=false; TS_IP=""; TS_HOST=""; HAS_GPU=""; GPU_TYPE="NONE"; GPU_READY=false
HAS_SSD=false; RAM_GB=0; CPU_CORES=0; IMMICH_INSTALLED=false
CLEANUP_DONE=false
OP_LOCK_HELD=false
PULL_PID=""
PLATFORM_CAN_MUTATE=false
UPDATE_BACKUP_SET=""

# Idempotent: runs once even though both the signal handler and the EXIT trap
# may call it.
global_cleanup() {
    [ "$CLEANUP_DONE" = true ] && return 0
    CLEANUP_DONE=true
    if declare -F sec_own_end >/dev/null; then sec_own_end 2>/dev/null || true; fi
    if [ -n "$PULL_PID" ] && kill -0 "$PULL_PID" 2>/dev/null; then
        say_warn "$(t 'Đang dừng tiến trình tải image còn chạy...' 'Stopping the still-running image pull...')"
        kill "$PULL_PID" 2>/dev/null || true
        for _i in 1 2 3 4 5; do kill -0 "$PULL_PID" 2>/dev/null || break; sleep 1; done
        kill -9 "$PULL_PID" 2>/dev/null || true
        wait "$PULL_PID" 2>/dev/null || true
    fi
    PULL_PID=""
    if [ "$IMPORT_SESSION_ACTIVE" = true ]; then
        release_sources quiet 2>/dev/null || true
    fi
    if [ "$FW_TXN_ACTIVE" = true ] && [ -x "$FW_ROLLBACK_SCRIPT" ]; then
        say_warn "$(t 'Thay đổi mạng bị gián đoạn — đang hoàn tác' \
                      'Network change interrupted — rolling back')"
        if fw_undo_interrupted; then
            FW_TXN_ACTIVE=false
        else
            echo "❌ $(t 'HOÀN TÁC MẠNG THẤT BẠI — KHÔNG xoá snapshot; xem log và khôi phục thủ công.' \
                           'NETWORK ROLLBACK FAILED — snapshot was kept; inspect the log and recover manually.')" >&2
            echo "   $FW_SNAP" >&2
            log "FATAL: interrupted network rollback failed; snapshot=$FW_SNAP"
        fi
    fi
    [ -n "$WORK_DIR" ] && rm -rf "$WORK_DIR"
}

on_interrupt() {
    # During an upload, Ctrl+C cancels THAT upload only and returns to the
    # import session, where the mounts remain available for a retry.
    if [ "$IN_UPLOAD" = true ]; then
        IMPORT_CANCELLED=true
        return
    fi
    on_fatal_signal INT
}
on_fatal_signal() {
    trap - INT TERM HUP EXIT
    echo ""
    say_warn "$(t "Nhận tín hiệu $1 — đang dọn dẹp..." "Received $1 — cleaning up...")"
    global_cleanup
    exit 130
}

# =============================================================================
#  PARSING & DISCOVERY HELPERS
# =============================================================================

# Extract one field from a "lsblk -P" line WITHOUT eval.
# Filesystem labels come from external, possibly hostile, devices; passing
# them through the shell parser as root is an unnecessary trust boundary.
# lsblk escapes quotes inside values (\x22), so [^"]* is a safe match.
# The (^| ) anchor keeps TYPE from matching FSTYPE or PARTTYPE.
lsblk_field() {
    local line="$1" key="$2" re
    re="(^| )${key}=\"([^\"]*)\""
    [[ $line =~ $re ]] && printf '%s' "${BASH_REMATCH[2]}"
    return 0
}

# Disks that carry the running system (root, /boot, EFI, swap). These must
# never be auto-mounted as import sources nor chosen as backup targets.
system_disks() {
    local src
    {
        findmnt -no SOURCE / 2>/dev/null
        findmnt -no SOURCE /boot 2>/dev/null
        findmnt -no SOURCE /boot/efi 2>/dev/null
        swapon --noheadings --show=NAME 2>/dev/null
    } | while read -r src; do
        src="${src%%\[*}"                       # btrfs: /dev/sda2[/@]
        [[ "$src" == /dev/* ]] || continue
        lsblk -nrso NAME,TYPE "$src" 2>/dev/null | awk '$2=="disk"{print $1}'
    done | sort -u
}

# Parent physical disk(s) of a block device, walking through LVM/RAID layers.
parent_disks() {
    lsblk -nrso NAME,TYPE "$1" 2>/dev/null | awk '$2=="disk"{print $1}' | sort -u
}


# Tailscale DNS name, without a hard dependency on Python.
# Tier 1 jq, tier 2 python3 (present on standard Ubuntu), tier 3 pure text.
# The naive  grep '"DNSName":"'  approach FAILS: the JSON is pretty-printed
# with a space after the colon, and DNSName also appears for every peer, so
# the first match may belong to another machine. Tier 3 therefore isolates
# the "Self" block first and tolerates whitespace.
get_ts_hostname() {
    local j
    j=$(quick 5 tailscale status --json 2>/dev/null) || return 1
    if command -v jq >/dev/null 2>&1; then
        printf '%s' "$j" | jq -r '.Self.DNSName // ""' 2>/dev/null | sed 's/\.$//'
        return 0
    fi
    if command -v python3 >/dev/null 2>&1; then
        printf '%s' "$j" | python3 -c \
            "import json,sys;print(json.load(sys.stdin).get('Self',{}).get('DNSName','').rstrip('.'))" 2>/dev/null
        return 0
    fi
    printf '%s\n' "$j" | sed -n '/^  "Self"[[:space:]]*:[[:space:]]*{/,/^  }/p' \
        | grep -oE '"DNSName"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 \
        | sed -E 's/.*"([^"]*)"$/\1/; s/\.$//'
}

# Absolute data paths from .env (library + database), resolved against APP_DIR.
data_paths() {
    local p
    for p in "$(env_get UPLOAD_LOCATION "$APP_DIR/.env")" "$(env_get DB_DATA_LOCATION "$APP_DIR/.env")"; do
        [ -z "$p" ] && continue
        [[ "$p" == /* ]] || p="${APP_DIR}/${p#./}"
        printf '%s\n' "$p"
    done
}

# =============================================================================
#  HARDWARE
# =============================================================================
# quick <seconds> <program> [args]: 124 or 137 when it does not answer in time. A dead
# driver or a stuck daemon must not freeze the menu, or the measurement for the
# page. A shell function of that name (lib/10-issues.sh) brings its own limit.
quick() {
    local secs="$1"; shift
    if declare -F "$1" >/dev/null; then "$@"; else timeout -k 2 "$secs" "$@"; fi
}

scan_hardware() {
    CPU_CORES=$(nproc 2>/dev/null) || CPU_CORES=1
    RAM_GB=$(free -g 2>/dev/null | awk '/^Mem:/{print $2}'); RAM_GB="${RAM_GB:-?}"

    local pci ts_rc
    pci=$(quick 4 lspci 2>/dev/null)
    GPU_TYPE="NONE"
    HAS_GPU="$(t 'Không có / CPU' 'None / CPU')"
    if grep -i "vga\|3d" <<< "$pci" | grep -iq nvidia; then
        GPU_TYPE="NVIDIA"; HAS_GPU="NVIDIA (CUDA & NVENC)"
    elif grep -i "vga\|3d\|display" <<< "$pci" | grep -iq intel; then
        GPU_TYPE="INTEL";  HAS_GPU="Intel (QuickSync & OpenVINO)"
    elif grep -i "vga\|3d\|display" <<< "$pci" | grep -iqE "amd|ati|radeon"; then
        GPU_TYPE="AMD";    HAS_GPU="AMD (VAAPI)"
    fi

    # Exclude loop devices: snap images always report ROTA=0.
    HAS_SSD=$(quick 4 lsblk -d -n -o NAME,ROTA 2>/dev/null | grep -v '^loop' \
              | awk '$2==0{f=1} END{print (f?"SSD":"HDD")}')

    # Tailscale in three layers: binary, assigned IP, interface present.
    TS_IP=""; TS_OK=false; TS_HOST=""; ts_rc=0
    if command -v tailscale >/dev/null 2>&1; then
        TS_IP=$(quick 5 tailscale ip -4 2>/dev/null); ts_rc=$?
        TS_IP="${TS_IP%%$'\n'*}"
        if [ -n "$TS_IP" ] && ip link show tailscale0 >/dev/null 2>&1; then
            TS_OK=true
            TS_HOST=$(get_ts_hostname)
        fi
    fi
    if [ "$TS_OK" != true ]; then
        case "$ts_rc" in
            124|137) TS_IP="$(t 'Không rõ, Tailscale không trả lời' 'Unknown, Tailscale does not answer')" ;;
            *)       TS_IP="$(t 'Chưa kết nối' 'Not connected')" ;;
        esac
    fi

    APP_DIR=$(state_get APP_DIR); APP_DIR="${APP_DIR:-$DEFAULT_APP_DIR}"
    IMMICH_INSTALLED=false
    [ -f "${APP_DIR}/.env" ] && IMMICH_INSTALLED=true

    GPU_READY=false
    case "$GPU_TYPE" in
        NVIDIA) command -v nvidia-smi >/dev/null 2>&1 && quick 10 nvidia-smi >/dev/null 2>&1 && GPU_READY=true ;;
        INTEL|AMD) [ -d /dev/dri ] && GPU_READY=true ;;
    esac
}

# Published host port of immich-server. Sources, in order of authority:
#  1. docker itself (the live binding),
#  2. the RESOLVED compose config (handles variables and long syntax),
#  3. a regex on the short syntax (last resort, for a stopped stack).
get_current_port() {
    local dir="${1:-$APP_DIR}" p=""
    [ -f "$dir/docker-compose.yml" ] || { echo "$DEFAULT_PORT"; return; }
    p=$(cd "$dir" 2>/dev/null && docker compose port immich-server 2283 2>/dev/null | head -1) || p=""
    p="${p##*:}"
    if ! [[ "$p" =~ ^[0-9]+$ ]]; then
        p=$(cd "$dir" 2>/dev/null && docker compose config 2>/dev/null | awk '
            /^  immich-server:/ {s=1; next}
            /^  [^ ]/           {s=0}
            s && /target: 2283/ {t=1; next}
            s && t && /published:/ {gsub(/[^0-9]/,""); print; exit}') || p=""
    fi
    if ! [[ "$p" =~ ^[0-9]+$ ]]; then
        p=$(grep -oE "['\"]?(127\.0\.0\.1:)?[0-9]+:2283['\"]?" "$dir/docker-compose.yml" 2>/dev/null \
            | head -1 | tr -d "'\"" | awk -F: '{print $(NF-1)}')
    fi
    [[ "$p" =~ ^[0-9]+$ ]] && echo "$p" || echo "$DEFAULT_PORT"
}

# Service-level health: every service DECLARED in the compose file must be
# running and none may be unhealthy. Counting "Up" lines against a fixed
# number breaks as soon as a release adds or removes a service.
immich_service_state() {
    local dir="$1" req run unh s
    SVC_REQUIRED=0; SVC_RUNNING=0; SVC_MISSING=""; SVC_UNHEALTHY=""
    [ -f "$dir/docker-compose.yml" ] || return 1
    req=$(cd "$dir" && docker compose config --services 2>/dev/null) || return 1
    run=$(cd "$dir" && docker compose ps --status running --services 2>/dev/null) || run=""
    unh=$(cd "$dir" && docker compose ps --format '{{.Service}} {{.Health}}' 2>/dev/null \
          | awk '$2=="unhealthy"{print $1}') || unh=""
    for s in $req; do
        SVC_REQUIRED=$((SVC_REQUIRED + 1))
        if grep -qx "$s" <<< "$run"; then SVC_RUNNING=$((SVC_RUNNING + 1))
        else SVC_MISSING="${SVC_MISSING} ${s}"; fi
    done
    SVC_MISSING="${SVC_MISSING# }"
    SVC_UNHEALTHY=$(printf '%s' "$unh" | tr '\n' ' ' | sed 's/ $//')
    [ "$SVC_REQUIRED" -gt 0 ] && [ -z "$SVC_MISSING" ] && [ -z "$SVC_UNHEALTHY" ]
}

# Running Immich version from the container label. Filters whitespace/CR and
# the literal "<no value>" that Go templates print for a MISSING label.
get_running_version() {
    local dir="${1:-$APP_DIR}" rv cid=""
    if [ -f "$dir/docker-compose.yml" ]; then
        cid=$(cd "$dir" 2>/dev/null && docker compose ps --all -q immich-server 2>/dev/null) || cid=""
        [ -n "$cid" ] || cid=$(cd "$dir" 2>/dev/null && docker compose ps -q immich-server 2>/dev/null) || cid=""
        cid="${cid%%$'\n'*}"
    fi
    if [ -z "$cid" ] && [ "$dir" = "$APP_DIR" ]; then
        cid=$(docker ps -aq -f "name=^immich_server$" 2>/dev/null) || cid=""
        cid="${cid%%$'\n'*}"
    fi
    [ -z "$cid" ] && return 1
    rv=$(docker inspect "$cid" \
         --format '{{index .Config.Labels "org.opencontainers.image.version"}}' 2>/dev/null) || return 1
    rv=$(printf '%s' "$rv" | tr -d ' \r\n"')
    case "$rv" in ""|"<no value>"|"<nil>") return 1 ;; esac
    [[ "$rv" =~ ^v?[0-9]+\.[0-9]+(\.[0-9]+)?([.-][A-Za-z0-9._-]+)?$ ]] || return 1
    [[ "$rv" == v* ]] || rv="v${rv}"
    printf '%s' "$rv"
}

# Exact image tags accepted by Repair. Stable Update targets are deliberately
# stricter: public Update only selects vMAJOR.MINOR.PATCH, never moving tags or
# release candidates.
is_exact_immich_version() {
    [[ "${1:-}" =~ ^v[0-9]+\.[0-9]+\.[0-9]+([.-][A-Za-z0-9][A-Za-z0-9._-]*)?$ ]]
}
is_stable_immich_version() {
    [[ "${1:-}" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]
}

# Print: newer | same | older | invalid
# TARGET must be stable. A stable final release is considered newer than a
# prerelease with the same numeric core.
version_target_relation() {
    local cur="${1:-}" tgt="${2:-}" cma cmi cpa cpre tma tmi tpa
    if [[ "$cur" =~ ^v([0-9]+)\.([0-9]+)\.([0-9]+)([.-][A-Za-z0-9][A-Za-z0-9._-]*)?$ ]]; then
        cma="${BASH_REMATCH[1]}"; cmi="${BASH_REMATCH[2]}"; cpa="${BASH_REMATCH[3]}"; cpre="${BASH_REMATCH[4]:-}"
    else
        printf 'invalid'; return 2
    fi
    if [[ "$tgt" =~ ^v([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
        tma="${BASH_REMATCH[1]}"; tmi="${BASH_REMATCH[2]}"; tpa="${BASH_REMATCH[3]}"
    else
        printf 'invalid'; return 2
    fi
    if (( 10#$tma > 10#$cma )); then printf 'newer'; return 0
    elif (( 10#$tma < 10#$cma )); then printf 'older'; return 0; fi
    if (( 10#$tmi > 10#$cmi )); then printf 'newer'; return 0
    elif (( 10#$tmi < 10#$cmi )); then printf 'older'; return 0; fi
    if (( 10#$tpa > 10#$cpa )); then printf 'newer'; return 0
    elif (( 10#$tpa < 10#$cpa )); then printf 'older'; return 0; fi
    if [ -n "$cpre" ]; then printf 'newer'; else printf 'same'; fi
}

# Newest stable release of ONE major. "releases/latest" is useless here: it
# always points at the newest major. Tags come from the GitHub API, or from the
# git endpoint when the unauthenticated API quota is used up. A tag alone is not
# a release, so each candidate must also have a published release page.
immich_latest_in_major() {
    local major="${1:-}" raw="" tags v n=0
    [[ "$major" =~ ^[0-9]+$ ]] || return 1
    raw=$(curl -fsSL --connect-timeout 10 --max-time 30 \
          "https://api.github.com/repos/immich-app/immich/git/matching-refs/tags/v${major}." 2>/dev/null) || raw=""
    tags=$(grep -oE "refs/tags/v${major}\.[0-9]+\.[0-9]+\"" <<< "$raw" | tr -d '"') || tags=""
    if [ -z "$tags" ]; then
        raw=$(curl -fsSL --connect-timeout 10 --max-time 60 \
              "${IMMICH_UPSTREAM_REPO}.git/info/refs?service=git-upload-pack" 2>/dev/null | tr -d '\000') || raw=""
        tags=$(grep -aoE "refs/tags/v${major}\.[0-9]+\.[0-9]+$" <<< "$raw") || tags=""
    fi
    [ -n "$tags" ] || return 1
    while IFS= read -r v; do
        v="${v#refs/tags/}"
        is_stable_immich_version "$v" || continue
        n=$((n + 1)); [ "$n" -gt 5 ] && return 1
        immich_release_exists "$v" && { printf '%s' "$v"; return 0; }
    done < <(sort -t/ -k3 -Vr <<< "$tags")
    return 1
}

immich_major() { local m="${1#v}"; m="${m%%.*}"; [[ "$m" =~ ^[0-9]+$ ]] && printf '%s' "$m"; }

# Version for a brand-new installation: newest release of IMMICH_INSTALL_MAJOR,
# never older than the security floor. Offline lookups fall back to the floor.
immich_install_version() {
    local v
    v=$(immich_latest_in_major "$IMMICH_INSTALL_MAJOR") || v=""
    if [ -z "$v" ] || [ "$(version_target_relation "$v" "$IMMICH_SECURITY_FLOOR")" = newer ]; then
        v="$IMMICH_SECURITY_FLOOR"
    fi
    printf '%s' "$v"
}

# True only when this version is known to contain every security fix.
has_security_floor() {
    case "$(version_target_relation "$1" "$IMMICH_SECURITY_FLOOR")" in same|older) return 0 ;; *) return 1 ;; esac
}

immich_release_exists() {
    local v="${1:-}" code
    is_stable_immich_version "$v" || return 1
    code=$(http_status "${IMMICH_UPSTREAM_REPO}/releases/tag/${v}" 15) || return 1
    [ "$code" = "200" ]
}


# Backup status file written by the backup job itself.
backup_status_get() {
    local f="${BACKUP_MOUNT}/.izz-last-status"
    [ -f "$f" ] || { echo ""; return; }
    grep -m1 "^$1=" "$f" 2>/dev/null | cut -d= -f2-
}

# What the checks of the backup job left on the backup disk (lib/40-backup.sh).
# Read only from the registered disk; a missing file means "never checked".
bk_note_get() { [ -f "${BACKUP_MOUNT}/$1" ] && grep -m1 "^$2=" "${BACKUP_MOUNT}/$1" 2>/dev/null | cut -d= -f2-; }
backup_findings() {   # sets H_BK_SUSPECT H_BK_DAMAGED H_BK_TESTFAIL H_BK_ONLY_SUSPECT
    local uuid
    H_BK_SUSPECT=false; H_BK_DAMAGED=false; H_BK_TESTFAIL=false; H_BK_ONLY_SUSPECT=false
    uuid=$(state_get BACKUP_UUID)
    [ -n "$uuid" ] && [ "$(findmnt -no UUID "$BACKUP_MOUNT" 2>/dev/null)" = "$uuid" ] || return 0
    [ -f "${BACKUP_MOUNT}/.izz-suspect" ] && H_BK_SUSPECT=true
    [ "$(bk_note_get .izz-integrity result)" = damaged ] && H_BK_DAMAGED=true
    [ "$(bk_note_get .izz-restoretest result)" = failed ] && H_BK_TESTFAIL=true
    # Such a run is recorded as "partial" although every part was saved.
    [ "$H_BK_SUSPECT" = true ] && [ "$(backup_status_get db)$(backup_status_get library)$(backup_status_get config)" = okokok ] && H_BK_ONLY_SUSPECT=true
    return 0
}

# =============================================================================
#  HEALTH SNAPSHOT — single source of truth for the dashboard, module
#  preconditions and the diagnostic report.
# =============================================================================
health_snapshot() {
    scan_hardware

    H_DOCKER="down"; H_IMMICH="down"; H_BACKUP="off"; H_BACKUP_AGE=""
    H_DISK_FREE=0; H_DISK_WHERE="/"; H_SERVE=0; H_TODO=(); H_BK_FREE=""; H_DISK="ok"

    command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1 && H_DOCKER="up"

    H_PORT=$(get_current_port "$APP_DIR")
    [ "$IMMICH_INSTALLED" = true ] || H_IMMICH="none"
    if [ "$IMMICH_INSTALLED" = true ] && [ "$H_DOCKER" = "up" ]; then
        if immich_service_state "$APP_DIR"; then
            if immich_http_ok "http://127.0.0.1:${H_PORT}" 5; then H_IMMICH="up"; else H_IMMICH="starting"; fi
        elif [ "$SVC_RUNNING" -gt 0 ]; then
            H_IMMICH="partial"
        fi
    fi

    local p line free tgt min=999999
    local -a dpaths=(); mapfile -t dpaths < <(data_paths 2>/dev/null)
    for p in "$APP_DIR" ${dpaths[@]+"${dpaths[@]}"}; do
        [ -e "$p" ] || continue
        line=$(df -BG --output=avail,target "$p" 2>/dev/null | tail -1) || continue
        free=$(to_int "$(awk '{gsub("G","",$1); print $1}' <<< "$line")")
        tgt=$(sed -E 's/^[[:space:]]*[0-9]+G[[:space:]]+//' <<< "$line")
        if [ "$free" -lt "$min" ]; then min="$free"; H_DISK_WHERE="$tgt"; fi
    done
    [ "$min" -eq 999999 ] && min=$(to_int "$(df -BG --output=avail / 2>/dev/null | tail -1 | tr -dc '0-9')")
    H_DISK_FREE="$min"
    if [ "$H_DISK_FREE" -lt 5 ]; then H_DISK="down"
    elif [ "$H_DISK_FREE" -lt 20 ]; then H_DISK="warn"
    else H_DISK="ok"; fi

    # Backup health is accepted only from the configured physical disk. A
    # status file found on some other filesystem at the same mountpoint is not
    # evidence. Also include systemd's last service result so ExecStart-level
    # failures cannot leave an old "ok" status looking current.
    if systemctl is-enabled --quiet izz-immich-backup.timer 2>/dev/null; then
        local bkuuid mounted_uuid svc_result svc_started svc_epoch=0 res ts stat_uuid
        bkuuid=$(state_get BACKUP_UUID)
        mounted_uuid=$(findmnt -no UUID "$BACKUP_MOUNT" 2>/dev/null || true)
        svc_result=$(systemctl show -p Result --value izz-immich-backup.service 2>/dev/null || true)
        svc_started=$(systemctl show -p ExecMainStartTimestamp --value izz-immich-backup.service 2>/dev/null || true)
        [ -n "$svc_started" ] && svc_epoch=$(date -d "$svc_started" +%s 2>/dev/null || echo 0)
        if ! systemctl is-active --quiet izz-immich-backup.timer 2>/dev/null; then
            H_BACKUP="inactive"
        elif [ -z "$bkuuid" ] || [ "$mounted_uuid" != "$bkuuid" ]; then
            H_BACKUP="offline"
        else
            res=$(backup_status_get result); ts=$(to_int "$(backup_status_get time)"); stat_uuid=$(backup_status_get uuid)
            if [ -n "$stat_uuid" ] && [ "$stat_uuid" != "$bkuuid" ]; then
                H_BACKUP="unknown"
            elif [ -z "$res" ]; then
                H_BACKUP="unknown"
            elif [ -n "$svc_result" ] && [ "$svc_result" != "success" ] \
              && { [ "$svc_epoch" -eq 0 ] || [ "$ts" -lt "$svc_epoch" ]; }; then
                # The unit failed AFTER the last status write (syntax,
                # ExecStart...): an older status file must not hide that. A
                # status written since that start is the newer evidence, whether
                # it came from the unit itself or from a later manual run.
                H_BACKUP="failed"
            else
                H_BACKUP_AGE=$(( ( $(date +%s) - ts ) / 3600 ))
                case "$res" in
                    ok)      if [ "$H_BACKUP_AGE" -gt 48 ]; then H_BACKUP="stale"; else H_BACKUP="ok"; fi ;;
                    partial) H_BACKUP="partial" ;;
                    *)       H_BACKUP="failed" ;;
                esac
            fi
            H_BK_FREE=$(to_int "$(df -BG --output=avail "$BACKUP_MOUNT" 2>/dev/null | tail -1 | tr -dc '0-9')")
        fi
    fi

    backup_findings

    [ "$TS_OK" = true ] && H_SERVE=$(quick 5 tailscale serve status 2>/dev/null | count_matches "^https://")

    # ---- Things the user should do ----------------------------------------
    local pw rv_now; pw=$(state_get PENDING_WORKFLOW)
    # Most urgent first: small terminals only show the top entries.
    if [ "$IMMICH_INSTALLED" = true ]; then
        if restore_interrupted; then
            H_TODO+=("$(restore_interrupted_hint)")
        fi
        # Whatever answers on the port: without its database files nothing is fine.
        db_start_state "$APP_DIR" || case "$DB_STATE" in
            mount)   H_TODO+=("$(t "Ổ dữ liệu CHƯA được gắn tại $DB_STATE_AT. ĐỪNG tạo tài khoản mới trong Immich. Cắm lại ổ rồi khởi động lại máy" \
                                   "The data disk is NOT mounted at $DB_STATE_AT. Do NOT create a new Immich account. Reconnect it and restart the computer")") ;;
            missing) H_TODO+=("$(t "KHÔNG thấy database tại $DB_STATE_AT. ĐỪNG tạo tài khoản mới trong Immich. Vào Sửa lỗi" \
                                   "Database NOT found at $DB_STATE_AT. Do NOT create a new Immich account. Open Repair")") ;;
            unknown) H_TODO+=("$(t 'Không xác định được database nằm ở đâu. Vào Sửa lỗi' 'Could not determine where the database is. Open Repair')") ;;
        esac
        if [ "$H_DOCKER" != up ]; then
            H_TODO+=("$(t 'Docker KHÔNG chạy nên Immich cũng dừng — vào Sửa lỗi' 'Docker is NOT running, so Immich is down too — open Repair')")
        elif [ "$H_IMMICH" = down ]; then
            H_TODO+=("$(t 'Immich ĐÃ DỪNG — vào Sửa lỗi. Ảnh vẫn nằm trên ổ' 'Immich is STOPPED — open Repair. Your photos are still on the disk')")
        elif rv_now=$(get_running_version "$APP_DIR" 2>/dev/null) \
          && [ "$(version_target_relation "$rv_now" "$IMMICH_SECURITY_FLOOR")" = newer ]; then
            H_TODO+=("$(t "Immich $rv_now THIẾU bản vá bảo mật nghiêm trọng (cần từ $IMMICH_SECURITY_FLOOR) — vào Cập nhật Immich" \
                          "Immich $rv_now LACKS a critical security fix ($IMMICH_SECURITY_FLOOR or later needed) — open Update Immich")")
        fi
    fi
    if [ "$(state_get UPDATE_IN_PROGRESS)" = "1" ]; then
        H_TODO+=("$(t "Update Immich chưa được xác minh — target $(state_get UPDATE_TARGET_VERSION); chạy Repair hoặc Restore recovery point"                        "Immich Update is unverified — target $(state_get UPDATE_TARGET_VERSION); run Repair or restore the recovery point")")
    fi
    if [ -n "$pw" ]; then
        if [ "$GPU_TYPE" != "NVIDIA" ] || [ "$GPU_READY" = true ]; then
            H_TODO+=("$(t "Driver GPU đã sẵn sàng — hãy TIẾP TỤC quy trình '$pw' (mục R)" \
                           "GPU driver is ready — CONTINUE the '$pw' workflow (item R)")")
        else
            H_TODO+=("$(t "Quy trình '$pw' đang chờ KHỞI ĐỘNG LẠI máy" "The '$pw' workflow is waiting for a REBOOT")")
        fi
    fi
    local app_mp
    if [ "$IMMICH_INSTALLED" != true ] && app_mp=$(data_mount_missing "$APP_DIR"); then
        # The installation itself is on the missing disk: "not installed" is wrong.
        H_TODO+=("$(t "Ổ chứa Immich CHƯA được gắn tại $app_mp. ĐỪNG cài lại. Cắm lại ổ rồi khởi động lại máy" \
                       "The disk holding Immich is NOT mounted at $app_mp. Do NOT reinstall. Reconnect it and restart the computer")")
    elif [ "$IMMICH_INSTALLED" != true ] && [ -z "$pw" ]; then
        H_TODO+=("$(t 'Chưa cài Immich — vào mục Cài đặt lần đầu' 'Immich not installed — run Initial Setup')")
    fi
    if [ "$H_DISK_FREE" -lt 20 ]; then
        H_TODO+=("$(t "Chỉ còn ${H_DISK_FREE}GB tại ${H_DISK_WHERE} — Immich sẽ chết khi hết chỗ" \
                       "Only ${H_DISK_FREE}GB free on ${H_DISK_WHERE} — Immich crashes when it fills")")
    fi
    if [ "$IMMICH_INSTALLED" = true ]; then
        [ "$H_BK_SUSPECT" = true ] && H_TODO+=("$(t 'Ảnh thay đổi BẤT THƯỜNG, ĐỪNG xoá gì. Vào Kiểm tra bản sao lưu' \
                                                    'UNUSUAL changes to the photos, delete NOTHING. Open Check the backup')")
        [ "$H_BK_DAMAGED" = true ] && H_TODO+=("$(t 'Có tệp hỏng trong bản sao lưu hoặc ảnh gốc. Vào Kiểm tra bản sao lưu' \
                                                    'Damaged files in the backup or the originals. Open Check the backup')")
        [ "$H_BK_TESTFAIL" = true ] && H_TODO+=("$(t 'Khôi phục thử KHÔNG đạt. Vào Kiểm tra bản sao lưu' \
                                                     'The restore test FAILED. Open Check the backup')")
        case "$H_BACKUP" in
            off)      H_TODO+=("$(t 'Chưa có sao lưu tự động — ảnh chưa được bảo vệ' 'No automatic backup — photos are unprotected')") ;;
            inactive) H_TODO+=("$(t 'Lịch sao lưu đã bật nhưng KHÔNG hoạt động' 'Backup timer is enabled but NOT active')") ;;
            offline)  H_TODO+=("$(t 'Ổ sao lưu đã cấu hình KHÔNG được mount đúng UUID' 'The configured backup disk is NOT mounted with the expected UUID')") ;;
            failed)   H_TODO+=("$(t 'Lần sao lưu/systemd gần nhất THẤT BẠI — xem nhật ký' 'The last backup/systemd run FAILED — check the log')") ;;
            partial)  [ "$H_BK_ONLY_SUSPECT" = true ] || H_TODO+=("$(t 'Lần sao lưu gần nhất KHÔNG ĐẦY ĐỦ' 'The last backup was INCOMPLETE')") ;;
            stale)    H_TODO+=("$(t "Bản sao lưu tốt gần nhất đã ${H_BACKUP_AGE} giờ" "Last good backup is ${H_BACKUP_AGE} hours old")") ;;
            unknown)  H_TODO+=("$(t 'Chưa từng có lần sao lưu thành công nào' 'No backup has ever succeeded yet')") ;;
        esac
        # The backup library accumulates (deleted photos are kept), so the
        # backup disk only grows — warn well before it fills.
        if [ -n "$H_BK_FREE" ] && [ "$H_BK_FREE" -lt "$BACKUP_WARN_GB" ]; then
            H_TODO+=("$(t "Ổ sao lưu chỉ còn ${H_BK_FREE}GB — sắp đầy" "Backup disk has only ${H_BK_FREE}GB left — nearly full")")
        fi
        case "$H_IMMICH" in
            partial|starting) H_TODO+=("$(t 'Immich chưa chạy đầy đủ — xem Chẩn đoán' 'Immich not fully up — see Diagnostics')") ;;
        esac
    fi
    if [ "$GPU_TYPE" != "NONE" ] && [ "$GPU_READY" != true ] && [ -z "$pw" ]; then
        H_TODO+=("$(t "Có GPU ${GPU_TYPE} nhưng chưa dùng được — cần driver + khởi động lại" \
                       "${GPU_TYPE} GPU present but unusable — needs driver and reboot")")
    fi
    if [ "$IMMICH_INSTALLED" = true ] && port_is_lan_open "$H_PORT"; then
        H_TODO+=("$(t "Cổng ${H_PORT} đang mở ra toàn mạng LAN" "Port ${H_PORT} is exposed to the whole LAN")")
    fi
    if fw_unfinished; then
        H_TODO+=("$(t 'Thay đổi mạng còn DỞ DANG — vào Bảo mật mạng, chọn Hoàn tác' \
                       'A network change is UNFINISHED — open Network Security and choose Undo')")
    elif [ "$(state_get FW_MODE)" = "tailscale-only" ]; then
        local cur_fwhash saved_fwhash
        # The stored flag is only a wish; the firewall itself is asked. The
        # exposed port has its own entry above.
        fw_live_check
        case $? in
            1) H_TODO+=("$(t "‼ Tường lửa KHÔNG còn đúng chế độ chỉ-Tailscale: ${FW_LIVE_WHY} — vào Bảo mật mạng" \
                             "‼ The firewall NO LONGER enforces Tailscale-only mode: ${FW_LIVE_WHY} — open Network Security")") ;;
            2) H_TODO+=("$(t "Không kiểm được tường lửa: ${FW_LIVE_WHY}" "The firewall could not be checked: ${FW_LIVE_WHY}")") ;;
        esac
        cur_fwhash=$(docker_subnet_hash 2>/dev/null) || cur_fwhash=""
        saved_fwhash=$(cat "$FW_SUBNET_HASH_FILE" 2>/dev/null || true)
        if ! systemctl is-active --quiet izz-immich-firewall-sync.timer 2>/dev/null; then
            H_TODO+=("$(t 'Đồng bộ firewall theo Docker network KHÔNG hoạt động — vào Bảo mật mạng để sửa.' \
                           'Docker-network firewall sync is NOT active — open Network Security to repair it.')")
        elif [ -n "$cur_fwhash" ] && [ "$cur_fwhash" != "$saved_fwhash" ]; then
            H_TODO+=("$(t 'Docker network vừa thay đổi; firewall đang chờ đồng bộ lại.' \
                           'Docker networks changed; firewall rules are waiting to be refreshed.')")
        fi
    fi
    return 0
}

# Localised label for a dashboard state word.
state_label() {
    case "$1" in
        up)       t 'đang chạy' 'running' ;;
        down)     t 'KHÔNG chạy' 'DOWN' ;;
        starting) t 'đang khởi động / chưa phản hồi' 'starting / not responding' ;;
        partial)  t 'chạy thiếu dịch vụ' 'partially running' ;;
        none)     t 'chưa cài' 'not installed' ;;
        *)        echo "$1" ;;
    esac
}
dot() { case "$1" in up|on|ok) echo "●";; starting|partial|warn|stale|unknown|inactive|offline) echo "◐";; *) echo "○";; esac; }

# =============================================================================
#  VERIFICATION
# =============================================================================
verify_docker() {
    command -v docker >/dev/null 2>&1 || { say_bad "$(t 'Không có lệnh docker' 'docker not found')"; return 1; }
    docker info >/dev/null 2>&1 || { say_bad "$(t 'Docker daemon không chạy' 'Docker daemon not running')"; return 1; }
    docker compose version >/dev/null 2>&1 || { say_bad "$(t 'Thiếu docker compose v2' 'docker compose v2 missing')"; return 1; }
    say_ok "Docker: $(docker --version)"
    snap list docker >/dev/null 2>&1 && \
        say_warn "$(t 'Vẫn còn docker snap (xung đột AppArmor)' 'docker snap still present (AppArmor conflict)')"
    return 0
}

# Docker is installed but its daemon is stopped: start it and wait. Returns 0
# only when "docker info" really answers.
ensure_docker_running() {
    local i
    command -v docker >/dev/null 2>&1 || return 1
    docker info >/dev/null 2>&1 && return 0
    say_info "$(t 'Docker đang tắt — đang khởi động lại...' 'Docker is stopped — starting it...')"
    # After several crashes systemd refuses every new start until its counter is
    # cleared. Results go to the log: only "docker info" below decides.
    systemctl reset-failed docker.service docker.socket >>"$LOG_FILE" 2>&1
    systemctl start docker >>"$LOG_FILE" 2>&1
    for i in $(seq 1 30); do
        docker info >/dev/null 2>&1 && { say_ok "$(t 'Docker đã chạy lại' 'Docker is running again')"; return 0; }
        # systemd has given up, or has nothing it may start: waiting cannot help.
        case "$(systemctl show -p LoadState -p ActiveState docker.service 2>/dev/null)" in
            *ActiveState=failed*|*LoadState=masked*|*LoadState=not-found*) break ;;
        esac
        sleep 2
    done
    say_bad "$(t 'Docker không khởi động được — xem: journalctl -u docker -n 50' 'Docker did not start — see: journalctl -u docker -n 50')"
    return 1
}

# ---- Database start guard ------------------------------------------------------
# The PostgreSQL image initialises a NEW, EMPTY database whenever its data
# directory holds none. When the directory is empty because a disk is not
# mounted, that hides every photo behind the "create admin" page. So the
# database files are looked for BEFORE anything may start the container.

# Where is the live PostgreSQL cluster? Up to 17 it is the mounted folder itself.
# From 18 on it is <N> (mounted at .../data, as in the Immich Compose file) or
# <N>/docker. The numbered folder wins: when a major upgrade is cut off while the
# old files are moved aside, both exist.
pg_cluster_dir() {
    local d="${1%/}" n sub
    [ -n "$d" ] || return 1
    while IFS= read -r n; do
        [ -n "$n" ] || continue
        for sub in "$n" "$n/docker"; do
            if [ -s "$d/$sub/PG_VERSION" ]; then printf '%s' "$d/$sub"; return 0; fi
        done
    done < <(find "$d" -mindepth 1 -maxdepth 1 -type d -name '[1-9][0-9]' -printf '%f\n' 2>/dev/null | sort -rn)
    [ -s "$d/PG_VERSION" ] && { printf '%s' "$d"; return 0; }
    return 1
}
db_dir_has_cluster() { pg_cluster_dir "$1" >/dev/null; }

# Host directory PostgreSQL will use at the next start; returns 1 when unknown.
# The resolved Compose file decides, because it may not use DB_DATA_LOCATION at
# all; .env is the fallback. Neither needs a running Docker daemon.
db_host_dir() {   # <app_dir>
    local dir="$1" src p
    src=$(cd "$dir" 2>/dev/null && docker compose config --format json 2>/dev/null | python3 -I -c '
import json, sys
try:
    doc = json.load(sys.stdin)
except ValueError:
    sys.exit(0)
for v in ((doc.get("services") or {}).get("database") or {}).get("volumes") or []:
    if isinstance(v, dict) and str(v.get("target", "")).rstrip("/") in ("/var/lib/postgresql/data", "/var/lib/postgresql"):
        src = v.get("source") or ""
        if v.get("type") == "volume":
            src = ((doc.get("volumes") or {}).get(src) or {}).get("name") or src
        if src:
            print(str(v.get("type")) + ":" + src)
            break
' 2>/dev/null) || src=""
    case "$src" in
        bind:/*)   p="${src#bind:}" ;;
        volume:?*)
            # Only Docker knows where a volume lives. Stopped daemon = unknown,
            # with the volume named; a volume that does not exist = no database.
            docker info >/dev/null 2>&1 || { printf 'docker volume %s' "${src#volume:}"; return 1; }
            p=$(docker volume inspect -f '{{.Mountpoint}}' "${src#volume:}" 2>/dev/null) || p=""
            [[ "$p" == /* ]] || p="/var/lib/docker/volumes/${src#volume:}/_data" ;;
        *)
            p=$(env_get DB_DATA_LOCATION "$dir/.env") || return 1
            [ -n "$p" ] || return 1
            [[ "$p" == /* ]] || p="${dir}/${p#./}" ;;
    esac
    printf '%s' "${p%/}"
}

# Prints the first mountpoint from /etc/fstab that should hold the application,
# the photos or the database but is not mounted. Returns 1 when there is none.
data_mount_missing() {   # <app_dir>
    local APP_DIR="$1" p        # data_paths reads APP_DIR
    while IFS= read -r p; do
        [[ "$p" == /* ]] || continue
        # Runs on every dashboard refresh: keep it off the screen and the log.
        ( log() { :; }; restore_expected_mount_ok "$p" ) >/dev/null 2>&1 && continue
        fstab_mount_ancestor "$p"
        return 0
    done < <(printf '%s\n' "$APP_DIR"; data_paths; db_host_dir "$APP_DIR"; echo)
    return 1
}

# db_start_state <app_dir> — silent. Returns 0 when the existing database can be
# started. Otherwise sets DB_STATE (mount | restore | missing | unknown) and
# DB_STATE_AT (the path concerned).
DB_STATE=""; DB_STATE_AT=""
db_start_state() {
    local APP_DIR="$1"          # restore_interrupted reads APP_DIR
    # Mounts first: with a disk detached, every later answer would be wrong.
    if DB_STATE_AT=$(data_mount_missing "$APP_DIR"); then DB_STATE=mount; return 1; fi
    if restore_interrupted; then DB_STATE=restore; DB_STATE_AT="$RI_DBOLD"; return 1; fi
    if ! DB_STATE_AT=$(db_host_dir "$APP_DIR"); then DB_STATE=unknown; return 1; fi
    if ! db_dir_has_cluster "$DB_STATE_AT"; then DB_STATE=missing; return 1; fi
    DB_STATE=ok
}

# Prints the first sign that this installation once held data. Returns 1 only
# when every place could be checked and none has any.
db_past_traces() {   # <app_dir> <db_dir>
    local d f lib uuid
    for d in "$2"?*; do
        db_dir_has_cluster "$d" && { printf '%s' "$d"; return 0; }
    done
    for f in "$BACKUP_MOUNT"/sets/*/immich-db.sql.gz*; do
        [ -e "$f" ] && { dirname "$f"; return 0; }
    done
    uuid=$(state_get BACKUP_UUID)
    if [ -n "$uuid" ] && [ "$(findmnt -no UUID "$BACKUP_MOUNT" 2>/dev/null)" != "$uuid" ]; then
        t 'Ổ sao lưu chưa được gắn, nên không rõ có bản sao lưu hay không' \
          'The backup disk is not attached, so it is unknown whether a backup exists'
        return 0
    fi
    lib=$(env_get UPLOAD_LOCATION "$1/.env") || lib=""
    if [ -z "$lib" ]; then
        t 'Không rõ thư viện ảnh nằm ở đâu' 'The location of the photo library is unknown'; return 0
    fi
    [[ "$lib" == /* ]] || lib="$1/${lib#./}"
    for d in "$lib" "$BACKUP_MOUNT/library"; do
        [ -d "$d" ] || continue
        # Immich puts an empty ".immich" marker in each folder at first start.
        f=$(find "$d" -type f ! -name .immich -print -quit 2>/dev/null) || f="$d"
        [ -n "$f" ] && { printf '%s' "$f"; return 0; }
    done
    return 1
}

refuse_unmounted_data() {   # <app_dir> — explains and returns 1 when a disk is missing
    local mp
    mp=$(data_mount_missing "$1") || return 0
    log "FAIL: refused to continue, not mounted: $mp"
    msg "$(t "Ổ dữ liệu CHƯA được gắn tại:
$mp

Đã DỪNG, chưa đổi gì. Nếu chạy Immich lúc này, ảnh của bạn sẽ trông như biến mất.

1. Kiểm tra dây cáp, cắm lại ổ.
2. Khởi động lại máy, rồi mở lại công cụ này.
Hoặc gắn bằng lệnh:  sudo mount '$mp'

ĐỪNG tạo tài khoản mới trong Immich." \
             "The data disk is NOT mounted at:
$mp

STOPPED, nothing was changed. If Immich ran now, your photos would seem to be gone.

1. Check the cable and reconnect the disk.
2. Restart the computer, then open this tool again.
Or mount it with:  sudo mount '$mp'

Do NOT create a new account in Immich.")" 18 78
    return 1
}

# refuse_unsafe_db_start <app_dir> [ask] — call before every "compose up" that
# expects an EXISTING database. Returns 1 (and explains) when starting
# PostgreSQL now could initialise an empty database over missing data.
# Only with "ask", and only without any trace of old data, may the user state
# that there never were photos. The caller then declares "local DB_NEW_OK",
# which carries that answer to its later checks and dies with the workflow.
refuse_unsafe_db_start() {
    local dir="$1" may_ask="${2:-}" past="" ans
    local -a words=()
    db_start_state "$dir" && return 0
    if [ "$DB_STATE" = missing ] && [ "$may_ask" = ask ] && [ "${DB_NEW_OK:-}" = "$DB_STATE_AT" ]; then return 0; fi
    log "FAIL: database start refused: $DB_STATE $DB_STATE_AT"
    case "$DB_STATE" in
        mount)   refuse_unmounted_data "$dir"; return 1 ;;
        restore)
            msg "$(t 'Lần KHÔI PHỤC trước chưa xong, database chưa ở đúng chỗ. Đã DỪNG, không khởi động Immich.

Hãy vào Sửa lỗi trước. ĐỪNG tạo tài khoản mới trong Immich.' \
                     'The previous RESTORE is not finished and the database is not in place. STOPPED, Immich was not started.

Open Repair first. Do NOT create a new account in Immich.')" 13 78
            return 1 ;;
        unknown)
            msg "$(t "Không xác định được database của Immich nằm ở đâu, nên DỪNG và không khởi động Immich.

Hãy kiểm tra dòng DB_DATA_LOCATION trong:
$dir/.env
Nếu Docker đang tắt, hãy khởi động lại máy rồi thử lại." \
                     "Could not determine where the Immich database is, so this STOPS and Immich was not started.

Check the DB_DATA_LOCATION line in:
$dir/.env
If Docker is stopped, restart the computer and try again.")" 15 78
            return 1 ;;
    esac

    if past=$(db_past_traces "$dir" "$DB_STATE_AT") || [ "$may_ask" != ask ]; then
        msg "$(t "KHÔNG thấy database của Immich tại:
$DB_STATE_AT
${past:+
Dấu vết dữ liệu cũ: $past
}
Đã DỪNG: khởi động lúc này sẽ tạo database trống, ảnh của bạn sẽ trông như biến mất.

1. Database nằm trên ổ khác? Cắm lại ổ, khởi động lại máy.
2. Có bản sao lưu? Chế độ nâng cao, Sao lưu & khôi phục, Khôi phục.
3. Chưa từng có ảnh? Vào Sửa lỗi.

ĐỪNG tạo tài khoản mới trong Immich." \
                 "The Immich database was NOT found at:
$DB_STATE_AT
${past:+
Trace of earlier data: $past
}
STOPPED: starting now would create an empty database and your photos would seem to be gone.

1. Is the database on another disk? Reconnect it and restart the computer.
2. Do you have a backup? Advanced mode, Backup & restore, Restore.
3. Never had any photos? Open Repair.

Do NOT create a new account in Immich.")" 22 80
        return 1
    fi

    ans=$(whiptail --backtitle "$BACKTITLE" --title "$(t 'KHÔNG THẤY DATABASE' 'DATABASE NOT FOUND')" --inputbox \
"$(t "Không có database tại:
$DB_STATE_AT
Cũng không thấy bản sao lưu hay ảnh nào.

Máy này ĐÃ TỪNG có ảnh? Chọn Cancel, cắm lại ổ dữ liệu rồi khởi động lại máy.

Chỉ khi Immich ở đây CHƯA TỪNG có ảnh: gõ câu sau để tạo database mới (không dấu cũng được):
chưa từng có ảnh" \
    "There is no database at:
$DB_STATE_AT
No backup and no photos were found either.

Did this machine EVER have photos? Choose Cancel, reconnect the data disk and restart the computer.

Only if Immich here NEVER had photos: type this to create a new database:
never had photos")" 19 78 "" 3>&1 1>&2 2>&3) || return 1
    read -r -a words <<< "${ans,,}"; ans="${words[*]:-}"      # case and extra spaces do not matter
    case "$ans" in
        'chưa từng có ảnh'|'chua tung co anh'|'never had photos')
            DB_NEW_OK="$DB_STATE_AT"
            log "user states there never were photos: new database allowed at $DB_STATE_AT"
            return 0 ;;
    esac
    msg "$(t 'Câu gõ không khớp. Đã DỪNG, không tạo gì.' 'The text does not match. STOPPED, nothing was created.')" 9 66
    return 1
}

verify_nvidia() {
    command -v nvidia-smi >/dev/null 2>&1 || { say_bad "$(t 'Chưa có nvidia-smi (chưa khởi động lại?)' 'nvidia-smi missing (not rebooted?)')"; return 1; }
    quick 20 nvidia-smi >/dev/null 2>&1 || { say_bad "$(t 'nvidia-smi lỗi' 'nvidia-smi failed')"; return 1; }
    say_ok "Driver: $(quick 20 nvidia-smi --query-gpu=name,driver_version --format=csv,noheader 2>/dev/null | head -1)"
    if cmd_has '^nouveau ' lsmod; then
        say_bad "$(t 'nouveau vẫn nạp — cần khởi động lại' 'nouveau still loaded — reboot required')"; return 1
    fi
    docker run --rm --gpus all "$NVIDIA_TEST_IMAGE" nvidia-smi >/dev/null 2>&1 || {
        say_bad "$(t 'Docker KHÔNG truy cập được GPU' 'Docker cannot access the GPU')"; return 1; }
    say_ok "$(t 'Docker truy cập GPU thành công' 'Docker can access the GPU')"
    return 0
}

verify_immich() {
    local dir="$1" port="$2" i
    say "$(t 'Đợi các dịch vụ khởi động...' 'Waiting for services...')"
    for i in $(seq 1 30); do
        immich_service_state "$dir" && break
        sleep 2
    done
    (cd "$dir" && docker compose ps)
    if [ -n "$SVC_MISSING" ] || [ -n "$SVC_UNHEALTHY" ]; then
        [ -n "$SVC_MISSING" ]   && say_bad "$(t 'Chưa chạy' 'Not running'): $SVC_MISSING"
        [ -n "$SVC_UNHEALTHY" ] && say_bad "$(t 'Không khoẻ' 'Unhealthy'): $SVC_UNHEALTHY"
        say_info "cd $dir && docker compose logs --tail 50"
        return 1
    fi
    say_ok "$(t "Đủ ${SVC_RUNNING}/${SVC_REQUIRED} dịch vụ đang chạy" "All ${SVC_RUNNING}/${SVC_REQUIRED} services running")"
    say "$(t 'Đợi Immich trả lời (15-45 giây)...' 'Waiting for Immich to answer (15-45s)...')"
    for i in $(seq 1 15); do
        if immich_http_ok "http://127.0.0.1:${port}" 5; then
            say_ok "$(t "Immich trả lời đúng tại cổng $port" "Immich answered correctly on port $port")"
            return 0
        fi
        sleep 3
    done
    say_bad "$(t "Immich không trả lời /api/server/ping tại cổng $port" "Immich did not answer /api/server/ping on port $port")"
    say_info "cd $dir && docker compose logs immich-server --tail 50"
    return 1
}

# =============================================================================
#  INPUT VALIDATION
# =============================================================================

# APP_DIR is later used in sed expressions and in destructive operations
# (restore moves the database directory), so it must be a canonical, dedicated
# directory: absolute, no symlinks or "..", no characters that break sed, and
# never a system location.
validate_app_dir() {
    local d="${1%/}" r
    VALID_DIR=""
    [[ "$d" == /* ]] || { say_bad "$(t 'Phải là đường dẫn tuyệt đối' 'Must be an absolute path')"; return 1; }
    [[ "$d" =~ ^[A-Za-z0-9._/-]+$ ]] || {
        say_bad "$(t 'Chỉ dùng chữ, số và . _ - /' 'Only letters, digits and . _ - / are allowed')"; return 1; }
    r=$(realpath -m "$d" 2>/dev/null) || return 1
    [ "$r" = "$d" ] || { say_bad "$(t "Đường dẫn chứa symlink hoặc '..' (thực tế: $r)" "Path contains a symlink or '..' (resolves to: $r)")"; return 1; }
    case "$r" in
        /|/bin|/bin/*|/boot|/boot/*|/dev|/dev/*|/etc|/etc/*|/lib*|/proc|/proc/*|/root|/run|/run/*|\
        /sbin|/sbin/*|/sys|/sys/*|/usr|/usr/*|/var|/var/lib|/var/log|/var/log/*|/home|/tmp|/tmp/*|/snap|/snap/*|\
        /mnt|/media|"$BACKUP_MOUNT"|"$BACKUP_MOUNT"/*|"$SRC_PREFIX"*)
            say_bad "$(t "Không được dùng thư mục hệ thống: $r" "A system location is not allowed: $r")"; return 1 ;;
    esac
    if [ -d "$r" ] && [ -n "$(ls -A "$r" 2>/dev/null)" ] && [ ! -f "$r/docker-compose.yml" ]; then
        say_bad "$(t 'Thư mục đã có dữ liệu khác — hãy chọn thư mục trống, dành riêng cho Immich' \
                     'Directory already contains other data — choose an empty one dedicated to Immich')"
        return 1
    fi
    VALID_DIR="$r"
}

validate_port() {
    local p="$1"
    [[ "$p" =~ ^[0-9]+$ ]] || { say_bad "$(t 'Cổng phải là số' 'Port must be a number')"; return 1; }
    if [ "$p" -lt 1 ] || [ "$p" -gt 65535 ]; then
        say_bad "$(t 'Cổng phải trong khoảng 1–65535' 'Port must be between 1 and 65535')"; return 1
    fi
    if ss -Htln "sport = :${p}" 2>/dev/null | grep -q .; then
        say_bad "$(t "Cổng $p đang bị chiếm" "Port $p is already in use")"; return 1
    fi
    return 0
}

# =============================================================================
#  DOCKER
# =============================================================================
chk_docker_ok() { command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; }

docker_inventory() {
    DK_SNAP=false; DK_DISTRO=false; DK_CE=false; DK_WORKS=false; DK_OTHER=0
    snap list docker >/dev/null 2>&1 && DK_SNAP=true
    pkg_installed docker.io && DK_DISTRO=true
    pkg_installed docker-ce && DK_CE=true
    chk_docker_ok && DK_WORKS=true
    log "docker inventory: snap=$DK_SNAP distro=$DK_DISTRO ce=$DK_CE works=$DK_WORKS"
    if [ "$DK_WORKS" = true ]; then
        # Containers that do NOT belong to the Immich project = other workloads
        DK_OTHER=$(docker ps -a --format '{{.Label "com.docker.compose.project"}}' 2>/dev/null \
                   | count_matches -vx 'immich')
    fi
}

# Can reinstalling help? Only when files are missing or damaged. A bad
# daemon.json, a full disk or a masked service survives a reinstall, and
# removing packages on the way would add risk for nothing.
docker_pkg_broken() {
    local p st engine=false
    command -v dockerd >/dev/null 2>&1 && command -v containerd >/dev/null 2>&1 || return 0
    for p in docker-ce docker.io docker-ce-cli containerd.io containerd runc; do
        st=$(dpkg-query -W -f='${db:Status-Status}' "$p" 2>/dev/null) || continue
        case "$st" in
            installed) ;;
            not-installed|config-files) continue ;;
            *) return 0 ;;                        # half-installed, half-configured...
        esac
        case "$p" in docker-ce|docker.io) engine=true ;; esac
        # Programs and unit files only: manual pages may be left out on purpose,
        # and an edited configuration file (marked "c") is not damage.
        grep -qE '^(missing|..5......) +/(usr/)?(s?bin|lib|libexec)/' <<< "$(dpkg --verify "$p" 2>/dev/null)" && return 0
    done
    [ "$engine" = false ]
}

# The packages are sound but the daemon does not start: show the cause instead
# of reinstalling. DOCKER_WHY carries a short reason into the caller's dialog,
# because a dialog covers what was printed before it.
DOCKER_WHY=""
docker_explain_no_start() {
    local conf=/etc/docker/daemon.json free
    DOCKER_WHY="$(t 'Gói Docker còn nguyên nên cài lại không giúp được.' 'The Docker packages are intact, so reinstalling would not help.')"
    if grep -q masked <<< "$(systemctl show -p LoadState docker.service 2>/dev/null)"; then
        DOCKER_WHY+="
$(t 'Dịch vụ Docker đang bị khoá. Mở khoá: sudo systemctl unmask docker' 'The Docker service is masked. Unmask it: sudo systemctl unmask docker')"
    fi
    if [ -f "$conf" ] && cmd_has '--validate' dockerd --help && ! dockerd --validate --config-file "$conf" >>"$LOG_FILE" 2>&1; then
        DOCKER_WHY+="
$(t "File cấu hình bị lỗi: $conf" "The configuration file is invalid: $conf")"
    fi
    free=$(df -BM --output=avail /var/lib/docker 2>/dev/null | tail -1 | tr -dc '0-9')
    if [ -n "$free" ] && [ "$free" -lt 500 ]; then
        DOCKER_WHY+="
$(t "Ổ chứa Docker chỉ còn ${free}MB trống." "The disk holding Docker has only ${free}MB free.")"
    fi
    DOCKER_WHY+="
$(t 'Xem nguyên nhân: sudo journalctl -u docker -n 50' 'See the cause: sudo journalctl -u docker -n 50')"
    say_bad "$DOCKER_WHY"
    journalctl -u docker -n 15 --no-pager 2>&1 | tee -a "$LOG_FILE"
}
docker_ready() { ensure_docker_running && chk_docker_ok; }

# apt_key_is <file> <fingerprint> — the file holds exactly ONE primary key, and
# it is this one. apt would trust any additional key as well.
apt_key_is() {
    local out
    mkdir -p "$WORK_DIR/gnupg" || return 1
    out=$(gpg --homedir "$WORK_DIR/gnupg" --batch --show-keys --with-colons "$1" 2>/dev/null) || return 1
    [ "$(awk -F: '$1 == "pub" { want = 1; next } want && $1 == "fpr" { print $10; want = 0 }' <<< "$out")" = "$2" ]
}

install_docker_ce() {
    local -a inst=(install -y)
    banner "$(t 'KIỂM TRA DOCKER' 'CHECKING DOCKER')"
    DOCKER_WHY=""
    docker_inventory

    # Stopped is not damaged: start it before thinking about packages.
    if [ "$DK_WORKS" = false ] && [ "$DK_SNAP" = false ] \
       && command -v docker >/dev/null 2>&1 && ! docker info >/dev/null 2>&1; then
        if ensure_docker_running; then
            docker_inventory
        elif docker_pkg_broken; then
            say_warn "$(t 'Gói Docker bị thiếu hoặc hỏng, cần cài lại. Ảnh và database không bị đụng tới.' \
                          'Docker packages are missing or damaged and must be reinstalled. Photos and the database are not touched.')"
            # Without this apt answers "already the newest version" and leaves
            # the damaged files as they are.
            inst+=(--reinstall)
        else
            docker_explain_no_start
            return 1
        fi
    fi

    if [ "$DK_WORKS" = true ] && [ "$DK_SNAP" = false ]; then
        say_ok "$(t 'Dùng Docker đang hoạt động sẵn có — không cài lại' 'Using the existing working Docker — not reinstalling')"
        [ "$DK_OTHER" -gt 0 ] && say_info "$(t "Phát hiện $DK_OTHER container khác — sẽ không bị đụng tới" \
                                               "$DK_OTHER other container(s) found — they will not be touched")"
        verify_docker
        return $?
    fi

    # From here on the workflow removes/installs packages or repositories.
    # Safe-mode OSes may reuse a working Docker, but may never mutate it.
    apt_mutation_allowed || return 1

    # Before anything is removed: no trusted key means no new Docker, and the
    # machine must keep the one it has.
    apt_install ca-certificates curl gnupg || return 1
    install -m 0755 -d /etc/apt/keyrings
    curl -fsSL --connect-timeout 15 --max-time 120 \
        https://download.docker.com/linux/ubuntu/gpg -o "$WORK_DIR/docker.asc" || return 1
    if ! apt_key_is "$WORK_DIR/docker.asc" "$DOCKER_APT_KEY_FPR"; then
        say_bad "$(t 'Khoá ký của kho Docker KHÔNG đúng vân tay đã biết. Dừng, chưa cài Docker. Có thể Docker đã đổi khoá: hãy tìm bản izz-immich mới.' \
                     'The signing key of the Docker repository does NOT have the known fingerprint. Stopped, Docker was not installed. Docker may have changed its key: look for a newer izz-immich.')"
        return 1
    fi

    if [ "$DK_SNAP" = true ]; then
        snap_docker_data
        ask "$(t "Docker đang được cài qua SNAP (xung đột AppArmor, gây lỗi container).

Dữ liệu Docker snap hiện có: $SNAP_CONTAINERS container, $SNAP_VOLUMES volume, $SNAP_SIZE.
Khi gỡ, snapd tự tạo một SNAPSHOT của dữ liệu này (không dùng --purge);
xem lại bằng: sudo snap saved

Các container trong Docker snap sẽ DỪNG và cần tạo lại trên Docker CE.

Chuyển sang Docker CE chính thức?" \
                "Docker is installed via SNAP (AppArmor conflict, broken containers).

Existing snap Docker data: $SNAP_CONTAINERS container(s), $SNAP_VOLUMES volume(s), $SNAP_SIZE.
On removal snapd keeps an automatic SNAPSHOT of it (no --purge is used);
inspect it with: sudo snap saved

Containers in the snap Docker will STOP and must be recreated on Docker CE.

Switch to the official Docker CE?")" 22 78 || return 1
        snap remove docker 2>&1 | tail -2
        if snap list docker >/dev/null 2>&1; then
            say_bad "$(t 'Gỡ Docker snap thất bại' 'Removing snap Docker failed')"; return 1
        fi
        say_ok "$(t 'Đã gỡ Docker snap (dữ liệu giữ trong snapshot của snapd)' 'Snap Docker removed (data kept in a snapd snapshot)')"
    fi

    local pkg
    for pkg in docker.io docker-doc docker-compose docker-compose-v2 podman-docker; do
        pkg_installed "$pkg" && apt_get remove -y "$pkg" >/dev/null 2>&1
    done

    install -m 644 "$WORK_DIR/docker.asc" /etc/apt/keyrings/docker.asc || return 1
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
        > /etc/apt/sources.list.d/docker.list
    chmod 644 /etc/apt/sources.list.d/docker.list
    apt_get update

    run_step "$(t 'Cài Docker CE' 'Install Docker CE')" \
        apt_get "${inst[@]}" docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin \
        ::: docker_ready || return 1

    local real_user="${SUDO_USER:-}"
    if [ -n "$real_user" ] && ! id -nG "$real_user" 2>/dev/null | tr ' ' '\n' | grep -qx docker; then
        say_warn "$(t "Thành viên nhóm docker có thể điều khiển daemon và thực tế có quyền tương đương root." \
                      "Membership in the docker group can control the daemon and is effectively root-equivalent.")"
        if ask "$(t "Thêm '$real_user' vào nhóm docker?\n\nMặc định an toàn là No; izz-immich vẫn chạy bằng sudo/root." \
                     "Add '$real_user' to the docker group?\n\nThe safer default is No; izz-immich still works via sudo/root.")" 12 74; then
            usermod -aG docker "$real_user" || return 1
            NEED_RELOGIN=true
            say_ok "$(t "Đã thêm '$real_user' vào nhóm docker" "Added '$real_user' to the docker group")"
            say_warn "$(t 'Quyền mới có hiệu lực sau khi đăng xuất/đăng nhập lại.' \
                          'The new membership applies after logging out and back in.')"
        else
            say_info "$(t 'Không thay đổi nhóm người dùng.' 'User group membership was not changed.')"
        fi
    fi
    verify_docker
}

chk_nvidia_driver_pkg() {
    # shellcheck disable=SC2016  # ${Status} is a dpkg-query field, not a shell variable
    cmd_has '^install ok installed nvidia-driver-[0-9]+' \
        dpkg-query -W -f='${Status} ${Package}\n' 'nvidia-driver-*'
}
chk_nvidia_runtime()    { grep -q nvidia /etc/docker/daemon.json 2>/dev/null; }

install_nvidia_stack() {
    banner "$(t 'CÀI DRIVER NVIDIA' 'INSTALLING NVIDIA DRIVER')"
    apt_mutation_allowed || return 1
    apt_wait || return 1
    # 'ubuntu-drivers devices' only lists information but may exit non-zero.
    ubuntu-drivers devices 2>&1 | tee -a "$LOG_FILE" || true

    run_step "$(t 'Cài driver NVIDIA' 'Install NVIDIA driver')" \
        ubuntu-drivers autoinstall ::: chk_nvidia_driver_pkg || return 1

    if ! pkg_installed nvidia-container-toolkit; then
        curl -fsSL --connect-timeout 15 --max-time 120 \
            https://nvidia.github.io/libnvidia-container/gpgkey \
            | gpg --dearmor --yes -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg || return 1
        # -f and a look inside: an error page here would break every apt run.
        curl -fsSL --connect-timeout 15 --max-time 120 -o "$WORK_DIR/nvidia.list" \
            https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list || return 1
        grep -q '^deb https://nvidia\.github\.io/' "$WORK_DIR/nvidia.list" || return 1
        sed 's#deb https://#deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://#g' \
            "$WORK_DIR/nvidia.list" > /etc/apt/sources.list.d/nvidia-container-toolkit.list || return 1
        chmod 644 /etc/apt/sources.list.d/nvidia-container-toolkit.list /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg
        apt_get update
        apt_install nvidia-container-toolkit || return 1
    fi

    run_step "$(t 'Đăng ký runtime nvidia cho Docker' 'Register the nvidia runtime with Docker')" \
        nvidia-ctk runtime configure --runtime=docker ::: chk_nvidia_runtime || return 1
    systemctl restart docker
    return 0
}

# =============================================================================
#  HARDWARE ACCELERATION — via a separate override file
#
#  The upstream docker-compose.yml is never edited for GPU purposes. Instead a
#  dedicated izz-hwaccel.yml is REGENERATED from scratch for the current GPU
#  and activated through COMPOSE_FILE in .env. This avoids three problems of
#  the old sed-based patching: fragility against upstream format changes,
#  stale settings left behind when the GPU type changes, and mixing auxiliary
#  files downloaded from "latest" with an older pinned Immich.
#  The content mirrors upstream hwaccel.transcoding.yml / hwaccel.ml.yml.
# =============================================================================

# Release URL matching the installed Immich version (full semver only).
immich_release_url() {
    local v; v=$(env_get IMMICH_VERSION "$APP_DIR/.env")
    is_stable_immich_version "$v" || v=$(get_running_version "$APP_DIR" 2>/dev/null) || v=""
    if [[ "$v" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        echo "https://github.com/immich-app/immich/releases/download/${v}/$1"
    else
        # Version unknown: never hand out files of an untested newer major.
        echo "https://github.com/immich-app/immich/releases/download/${IMMICH_SECURITY_FLOOR}/$1"
    fi
}

compose_service_block() {
    (cd "$1" && docker compose config 2>/dev/null) | awk -v s="  $2:" '
        $0 == s {f=1; next}
        f && /^  [^ ]/ {f=0}
        f'
}


# Replace the base compose with a pristine copy of the SAME release — only on
# explicit request, after saying what will be lost, keeping a backup.
rebuild_base_compose() {
    local dir="$1" port bind="" tmp bak
    port=$(get_current_port "$dir")
    grep -q "127.0.0.1:${port}:2283" "$dir/docker-compose.yml" && bind="127.0.0.1:"
    tmp="$WORK_DIR/compose.pristine"
    curl -fsSL --connect-timeout 15 --max-time 120 -o "$tmp" "$(immich_release_url docker-compose.yml)" && [ -s "$tmp" ] \
        || { say_bad "$(t 'Tải docker-compose.yml gốc thất bại' 'Failed to download the pristine docker-compose.yml')"; return 1; }
    if [ "$port" != "2283" ] || [ -n "$bind" ]; then
        apply_port_binding "$tmp" "$port" "$bind" || { say_bad "$(t 'Không áp được cổng vào file mới' 'Could not apply the port to the new file')"; return 1; }
    fi
    bak="$dir/docker-compose.yml.bak-$(date +%s)"
    cp -p "$dir/docker-compose.yml" "$bak"
    cat "$tmp" > "$dir/docker-compose.yml"
    if ! (cd "$dir" && docker compose config >/dev/null 2>&1); then
        cp -p "$bak" "$dir/docker-compose.yml"
        say_bad "$(t 'File gốc mới không hợp lệ — đã khôi phục' 'New base file invalid — restored')"
        return 1
    fi
    say_ok "$(t 'Đã dựng lại docker-compose.yml sạch; bản trước lưu tại' 'Rebuilt a clean docker-compose.yml; previous copy at'): $bak"
}

# apply_hwaccel <dir> [gpu_changed]
apply_hwaccel() {
    local dir="$1" gpu_changed="${2:-}" f env ov_bak="" env_bak
    f="$dir/$HWACCEL_FILE"; env="$dir/.env"
    cd "$dir" || return 1

    if base_compose_has_accel "$dir"; then
        # Acceleration is configured in the user's own file: never stack a
        # second configuration on it; remove only OUR override.
        rm -f "$f"
        compose_file_remove "$env" "$HWACCEL_FILE"
        if [ -z "$gpu_changed" ]; then
            say_info "$(t 'docker-compose.yml đã có cấu hình tăng tốc riêng — izz-immich không chỉnh sửa' \
                          'docker-compose.yml already has its own acceleration settings — izz-immich leaves it alone')"
            return 0
        fi
        say_warn "$(t 'GPU đã đổi nhưng docker-compose.yml có cấu hình tăng tốc do BẠN tự đặt.' \
                      'The GPU changed, but docker-compose.yml carries acceleration settings YOU configured.')"
        ask "$(t "Dựng lại docker-compose.yml SẠCH để izz-immich quản lý tăng tốc?

⚠️  Mọi tuỳ chỉnh riêng trong file (volume, network, label...) sẽ MẤT.
   Bản cũ được sao lưu cạnh file để so sánh và chép lại.

Chọn No để tự chỉnh file cho GPU mới." \
                  "Rebuild a CLEAN docker-compose.yml so izz-immich manages acceleration?

⚠️  Any custom edits in the file (volumes, networks, labels...) will be LOST.
   The old copy is kept next to it for comparison.

Choose No to edit the file for the new GPU yourself.")" 17 78 || return 0
        rebuild_base_compose "$dir" || return 1
    fi

    env_bak="$WORK_DIR/env.hwaccel.bak"; cp -p "$env" "$env_bak"
    [ -f "$f" ] && { ov_bak="$WORK_DIR/hwaccel.bak"; cp -p "$f" "$ov_bak"; }

    case "$GPU_TYPE" in
      NVIDIA)
        cat > "$f" <<'EOF'
# managed-by: izz-immich — NVIDIA. Regenerated whole on every change; do not edit.
services:
  immich-server:
    deploy:
      resources:
        reservations:
          devices:
            - driver: nvidia
              count: 1
              capabilities: [gpu, compute, video]
  immich-machine-learning:
    image: ghcr.io/immich-app/immich-machine-learning:${IMMICH_VERSION:-release}-cuda
    deploy:
      resources:
        reservations:
          devices:
            - driver: nvidia
              count: 1
              capabilities: [gpu]
EOF
        ;;
      INTEL)
        cat > "$f" <<'EOF'
# managed-by: izz-immich — Intel. Regenerated whole on every change; do not edit.
services:
  immich-server:
    devices:
      - /dev/dri:/dev/dri
  immich-machine-learning:
    image: ghcr.io/immich-app/immich-machine-learning:${IMMICH_VERSION:-release}-openvino
    device_cgroup_rules:
      - 'c 189:* rmw'
    devices:
      - /dev/dri:/dev/dri
    volumes:
      - /dev/bus/usb:/dev/bus/usb
EOF
        ;;
      AMD)
        cat > "$f" <<'EOF'
# managed-by: izz-immich — AMD. Regenerated whole on every change; do not edit.
services:
  immich-server:
    devices:
      - /dev/dri:/dev/dri
EOF
        ;;
      *)
        rm -f "$f"
        compose_file_remove "$env" "$HWACCEL_FILE"
        say_info "$(t 'Không có GPU — dùng CPU' 'No GPU — using CPU')"
        return 0 ;;
    esac
    chmod 600 "$f"
    compose_file_add "$env" "$HWACCEL_FILE" || return 1

    # Valid YAML is not enough: check the RESOLVED configuration.
    local ok=true srv ml
    if ! docker compose config >/dev/null 2>&1; then
        ok=false
    else
        srv=$(compose_service_block "$dir" immich-server)
        ml=$(compose_service_block "$dir" immich-machine-learning)
        case "$GPU_TYPE" in
            NVIDIA) grep -q 'driver: nvidia' <<< "$srv" || ok=false
                    grep -q 'driver: nvidia' <<< "$ml"  || ok=false
                    grep -q -- '-cuda' <<< "$ml"        || ok=false ;;
            INTEL)  grep -q '/dev/dri' <<< "$srv"       || ok=false
                    grep -q -- '-openvino' <<< "$ml"    || ok=false ;;
            AMD)    grep -q '/dev/dri' <<< "$srv"       || ok=false ;;
        esac
        [ "$GPU_TYPE" != "NVIDIA" ] && grep -q -- '-cuda' <<< "$ml" && ok=false
        [ "$GPU_TYPE" != "INTEL" ]  && grep -q -- '-openvino' <<< "$ml" && ok=false
    fi
    if [ "$ok" != true ]; then
        say_bad "$(t 'Cấu hình tăng tốc không đúng như mong đợi — khôi phục' 'Acceleration config not as expected — restoring')"
        cat "$env_bak" > "$env"
        if [ -n "$ov_bak" ]; then cp -p "$ov_bak" "$f"; else rm -f "$f"; fi
        return 1
    fi
    say_ok "$(t "Đã bật tăng tốc phần cứng ($GPU_TYPE) — đã xác minh cấu hình" \
                "Hardware acceleration enabled ($GPU_TYPE) — configuration verified")"
    return 0
}

gpu_manual_hint() {
    case "$GPU_TYPE" in
        NVIDIA) t 'Administration → Settings → Video Transcoding → Hardware Acceleration → chọn NVENC → Save' \
                  'Administration → Settings → Video Transcoding → Hardware Acceleration → select NVENC → Save' ;;
        INTEL)  t 'Administration → Settings → Video Transcoding → chọn Quick Sync → Save' \
                  'Administration → Settings → Video Transcoding → select Quick Sync → Save' ;;
        AMD)    t 'Administration → Settings → Video Transcoding → chọn VAAPI → Save' \
                  'Administration → Settings → Video Transcoding → select VAAPI → Save' ;;
    esac
}

# =============================================================================
#  MODULE: INITIAL SETUP
# =============================================================================
preflight_setup() {
    local missing=() c
    for c in curl openssl ss realpath findmnt lsblk; do
        command -v "$c" >/dev/null 2>&1 || missing+=("$c")
    done
    if [ ${#missing[@]} -gt 0 ]; then
        apt_install curl openssl iproute2 coreutils util-linux || return 1
    fi
    local free; free=$(to_int "$(df -BG --output=avail / 2>/dev/null | tail -1 | tr -dc '0-9')")
    if [ "$free" -lt 10 ]; then
        say_bad "$(t "Ổ hệ thống chỉ còn ${free}GB — cần ít nhất 10GB" "Only ${free}GB free — at least 10GB required")"
        return 1
    fi
    http_status "https://github.com" 10 >/dev/null || {
        say_bad "$(t 'Không kết nối được Internet (github.com)' 'No Internet connection (github.com)')"; return 1; }
    return 0
}

# May this setup mode start PostgreSQL in <dir>? Only a fresh installation and a
# half-finished setup that never had a database may create a new one.
setup_db_guard() {   # <mode> <dir>
    case "$1" in
        fresh)
            refuse_unmounted_data "$2" || return 1
            local old
            old=$(find "$BACKUP_MOUNT/sets" -mindepth 2 -maxdepth 2 -name 'immich-db.sql.gz*' -printf '%h\n' 2>/dev/null | sort | tail -1)
            if [ -n "$old" ] && [ -z "${FRESH_SETS_OK:-}" ]; then
                ask "$(t "Ổ sao lưu ĐÃ CÓ bản sao lưu Immich (mới nhất: ${old##*/}).

Nếu bạn muốn lấy lại ảnh cũ: cài xong, hãy vào Sao lưu & khôi phục và chọn Khôi phục TRƯỚC khi tạo tài khoản mới.

Các bản sao lưu cũ sẽ được giữ nguyên. Tiếp tục cài mới?" \
                          "The backup disk ALREADY HOLDS Immich backups (newest: ${old##*/}).

To get your old photos back: after the installation open Backup & restore and choose Restore BEFORE creating a new account.

The old backups are kept. Continue with a new installation?")" 16 78 || return 1
                FRESH_SETS_OK=1
            fi
            backup_keep_older_sets; return $? ;;
        adopt)
            db_start_state "$2" && return 0
            [ "$DB_STATE" = missing ] && ! db_past_traces "$2" "$DB_STATE_AT" >/dev/null && { backup_keep_older_sets; return $?; } ;;
    esac
    refuse_unsafe_db_start "$2" ask || return 1
    [ "$DB_STATE" = ok ] || backup_keep_older_sets
}

# A new, empty database is about to be created: from now on the nightly job may
# only remove sets newer than this moment. Kept in the state file because the
# backup disk may be unplugged right now.
backup_keep_older_sets() {
    local now newest
    now=$(date +%Y%m%d-%H%M%S)
    # A clock that runs behind must not leave newer sets unprotected.
    newest=$(find "$BACKUP_MOUNT/sets" -mindepth 1 -maxdepth 1 -type d -name '[0-9]*-[0-9]*' -printf '%f\n' 2>/dev/null | sort | tail -1)
    [[ "$newest" > "$now" ]] && now=$newest
    state_set BACKUP_KEEP_BEFORE "$now" || {
        say_bad "$(t 'Không ghi được dấu giữ các bộ sao lưu cũ — DỪNG.' 'Could not record that older backups must be kept — STOPPED.')"; return 1; }
}

# adopt_database_traces <dir> — prints the first sign that this installation
# once had a database, although none is in place now (disk not mounted, moved
# aside, kept in a volume...). Returns 1 when there is no such sign.
adopt_database_traces() {
    local dir="$1" db raw up s f
    raw=$(env_get DB_DATA_LOCATION "$dir/.env"); db="$raw"
    if [ -n "$db" ]; then
        [[ "$db" == /* ]] || db="$dir/${db#./}"
        db="${db%/}"
        [ -d "$db" ] && [ -n "$(ls -A "$db" 2>/dev/null)" ] && { printf '%s' "$db"; return 0; }
        f=$(compgen -G "${db}.rollback-*" | head -1); [ -n "$f" ] || f=$(compgen -G "${db}.failed-*" | head -1)
        [ -n "$f" ] && { printf '%s' "$f"; return 0; }
    fi
    # Early Immich releases kept the database in a named volume.
    f=$(docker volume ls -q 2>/dev/null | grep -xF -e immich_pgdata -e "immich_${raw:-pgdata}" | head -1)
    [ -n "$f" ] && { printf 'docker volume %s' "$f"; return 0; }
    # The server writes into these folders only after it has used its database.
    up=$(env_get UPLOAD_LOCATION "$dir/.env"); [ -n "$up" ] || return 1
    [[ "$up" == /* ]] || up="$dir/${up#./}"
    for s in upload library thumbs encoded-video profile backups; do
        [ -d "$up/$s" ] || continue
        f=$(find "$up/$s" -type f -print -quit 2>/dev/null)
        [ -n "$f" ] && { printf '%s' "$up/$s"; return 0; }
    done
    return 1
}

setup_wizard() {
    local DB_NEW_OK=""
    local resume="${1:-}" mode="fresh" dir="$DEFAULT_APP_DIR" port="$DEFAULT_PORT" bind="" ver=""

    if [ "$resume" = "resume" ] && [ "$(state_get PENDING_WORKFLOW)" = "setup" ]; then
        dir=$(state_get PENDING_APP_DIR); port=$(state_get PENDING_PORT); mode=$(state_get PENDING_MODE)
        if [ -z "$dir" ] || [ -z "$port" ] || [ -z "$mode" ] || ! [[ "$port" =~ ^[0-9]+$ ]]            || [ "$port" -lt 1 ] || [ "$port" -gt 65535 ] || ! [[ "$mode" =~ ^(fresh|reinstall|adopt)$ ]]; then
            msg "$(t 'Trạng thái tiếp tục không đầy đủ/không hợp lệ — DỪNG, không dùng giá trị mặc định.'                      'Resume state is incomplete/invalid — STOPPED; defaults will not be used.')" 10 74
            return 1
        fi
        if [ "$GPU_TYPE" = "NVIDIA" ] && [ "$GPU_READY" != true ]; then
            msg "$(t 'Driver NVIDIA vẫn chưa hoạt động. Hãy khởi động lại máy trước.' \
                     'The NVIDIA driver is still not active. Reboot the machine first.')" 9 70
            return
        fi
        say_info "$(t "Tiếp tục cài đặt: $dir, cổng $port, chế độ $mode" "Resuming setup: $dir, port $port, mode $mode")"
    elif [ -f "${APP_DIR}/.env" ]; then
        refuse_unmounted_data "$APP_DIR" || return 1
        if restore_interrupted; then module_repair; return; fi
        # Reinstalling used to overwrite .env — with it the only copy of the
        # database password — and to reset data paths to defaults, making the
        # library "disappear". An existing install is routed to Repair; a forced
        # reinstall PRESERVES config, data paths, port and version.
        local c
        c=$(whiptail --backtitle "$BACKTITLE" --title "$(t 'ĐÃ CÓ CÀI ĐẶT' 'EXISTING INSTALLATION')" --menu \
"$(t "Phát hiện Immich tại ${APP_DIR}. Khuyến nghị dùng Sửa lỗi." \
    "Immich already exists at ${APP_DIR}. Repair is recommended.")\n\n$(footer_msg)" 16 80 3 \
            "1" "🔄 $(t 'Sửa lỗi (khuyến nghị)' 'Repair (recommended)')" \
            "2" "♻️  $(t 'Cài lại — GIỮ cấu hình, đường dẫn dữ liệu, cổng, phiên bản' 'Reinstall — KEEP config, data paths, port, version')" \
            "0" "$(t 'Huỷ' 'Cancel')" 3>&1 1>&2 2>&3) || return
        case "$c" in
            1) module_repair; return ;;
            2) mode="reinstall"; dir="$APP_DIR"; port=$(get_current_port "$APP_DIR") ;;
            *) return ;;
        esac
    else
        local m old_mp
        if old_mp=$(data_mount_missing "$APP_DIR"); then
            ask "$(t "Ổ chứa Immich cũ CHƯA được gắn tại:
$old_mp

Nên chọn No, cắm lại ổ rồi khởi động lại máy.

Vẫn cài một Immich MỚI, trống, ở chỗ khác?" \
                     "The disk holding the earlier Immich is NOT mounted at:
$old_mp

Better choose No, reconnect it and restart the computer.

Install a NEW, empty Immich somewhere else anyway?")" 14 76 || return 1
        fi
        m=$(whiptail --backtitle "$BACKTITLE" --title "$(t 'CHẾ ĐỘ CÀI ĐẶT' 'SETUP MODE')" \
            --menu "$(t 'Chọn chế độ cài đặt' 'Choose a setup mode'):\n\n$(footer_msg)" 16 78 2 \
            "1" "⚡ $(t 'Nhanh, theo mặc định' 'Quick, with defaults') (${DEFAULT_APP_DIR}, :${DEFAULT_PORT})" \
            "2" "⚙️  $(t 'Tuỳ chỉnh (thư mục, cổng)' 'Custom (folder, port)')" 3>&1 1>&2 2>&3) || return
        if [ "$m" = "2" ]; then
            local in
            in=$(whiptail --backtitle "$BACKTITLE" --inputbox "$(t 'Thư mục cài đặt (dành riêng cho Immich):' 'Install directory (dedicated to Immich):')" 10 70 "$dir" 3>&1 1>&2 2>&3) || return
            clear; validate_app_dir "$in" || { pause_return; return; }
            dir="$VALID_DIR"
            in=$(whiptail --backtitle "$BACKTITLE" --inputbox "$(t 'Cổng (1–65535):' 'Port (1–65535):')" 10 66 "$port" 3>&1 1>&2 2>&3) || return
            clear; validate_port "$in" || { pause_return; return; }
            port="$in"
        elif ss -Htln "sport = :${port}" 2>/dev/null | grep -q .; then
            msg "$(t "Cổng mặc định $port đang bị chiếm — hãy dùng chế độ Tuỳ chỉnh." "Default port $port is in use — use Custom mode.")" 9 70
            return
        fi
        mode="fresh"
    fi

    # Fresh install never overwrites arbitrary content. If a directory already
    # contains BOTH Immich config files, it may be an interrupted setup or an
    # existing installation that is not yet registered in state. Offer to ADOPT
    # it without rewriting either file; anything else non-empty is refused.
    if [ "$mode" = "fresh" ]; then
        if [ -f "$dir/.env" ] && [ -f "$dir/docker-compose.yml" ]; then
            if ask "$(t "Phát hiện cấu hình Immich đã có tại $dir. Có thể đây là lần cài trước bị gián đoạn hoặc một bản cài thật chưa được ghi trong state.\n\nTiếp tục bằng CHÍNH .env và docker-compose.yml hiện có, không ghi đè chúng?" \
                         "Existing Immich configuration found at $dir. This may be an interrupted setup or a real installation no longer recorded in state.\n\nContinue using the CURRENT .env and docker-compose.yml without overwriting them?")" 15 80; then
                local adopt_db
                refuse_unmounted_data "$dir" || return 1
                if adopt_db=$(db_host_dir "$dir") && db_dir_has_cluster "$adopt_db"; then
                    # This is an existing database, not merely generated config.
                    # Treat it as reinstall so a moving tag such as "release"
                    # can never cause an implicit one-way database upgrade.
                    mode="reinstall"
                    say_info "$(t 'Đã phát hiện database hiện hữu — dùng chế độ cài lại an toàn và giữ nguyên phiên bản.' \
                                  'Existing database detected — using safe reinstall semantics and preserving its version.')"
                else
                    mode="adopt"
                fi
                port=$(get_current_port "$dir")
            else
                return 1
            fi
        elif [ -e "$dir/.env" ] || [ -e "$dir/docker-compose.yml" ] \
          || { [ -d "$dir" ] && [ -n "$(ls -A "$dir" 2>/dev/null)" ]; }; then
            msg "$(t "DỪNG: thư mục $dir đã có dữ liệu/cấu hình không đầy đủ. Cài mới không ghi đè nội dung hiện hữu." \
                     "STOPPED: $dir already contains data/incomplete configuration. Fresh install will not overwrite existing content.")" 11 78
            return 1
        fi
    fi

    if ! setup_db_guard "$mode" "$dir"; then
        # Repair and Restore work on the registered folder: without this, an
        # adopted installation could not follow the advice just shown.
        if [ "$mode" != fresh ] && [ "$dir" != "$APP_DIR" ] && [ "$DB_STATE" != mount ]; then
            state_set APP_DIR "$dir" || say_bad "state APP_DIR"
        fi
        return 1
    fi

    # A reinstall keeps the installed version; an upgrade is a separate,
    # explicit decision.
    if [ "$mode" = "reinstall" ]; then
        ver=$(env_get IMMICH_VERSION "${dir}/.env")
        if ! [[ "$ver" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then ver=$(get_running_version "$dir") || ver=""; fi
        if ! [[ "$ver" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
            # A database exists but nothing proves its version. A moving tag
            # could migrate it one-way into an untested major: refuse.
            msg "$(t 'Không xác định được phiên bản Immich đang dùng, nên DỪNG: cài lại lúc này có thể nâng cấp database một chiều.

Hãy ghi đúng phiên bản vào dòng IMMICH_VERSION trong file .env (ví dụ v3.4.3) rồi thử lại. Phiên bản cũ có ghi trong từng bộ sao lưu.' \
                     'Could not determine the installed Immich version, so this STOPS: reinstalling now could upgrade the database one-way.

Put the exact version on the IMMICH_VERSION line of the .env file (for example v3.4.3) and try again. Each backup set records its version.')" 15 78
            return 1
        fi
        port_is_loopback_only "$port" && bind="127.0.0.1:"
        grep -q "127.0.0.1:${port}:2283" "${dir}/docker-compose.yml" 2>/dev/null && bind="127.0.0.1:"
    fi

    # Adopting an unfinished setup (no database in place). Immich cannot go back
    # to an older version, so an existing container decides, then an exact pin.
    # Only an installation that never ran gets the version of a fresh install.
    if [ "$mode" = "adopt" ]; then
        local pin run_ver="" trace="" why=""
        pin=$(env_get IMMICH_VERSION "${dir}/.env"); ver="$pin"
        if command -v docker >/dev/null 2>&1 && ! ensure_docker_running; then
            # Even an exact pin proves nothing here: a newer container may exist.
            msg "$(t 'DỪNG, chưa thay đổi gì.

Docker không chạy nên không biết ở đây đang có phiên bản Immich nào. Hãy sửa Docker trước rồi thử lại.

Xem nguyên nhân: sudo journalctl -u docker -n 50' \
                     'STOPPED, nothing was changed.

Docker is not running, so it is unknown which Immich version is installed here. Fix Docker first, then try again.

See the cause: sudo journalctl -u docker -n 50')" 14 76
            return 1
        elif run_ver=$(APP_DIR="$dir" get_running_version "$dir"); then
            ver="$run_ver"
            # Anything but vX.Y.Z is pulled through the tag in .env below, so
            # the two must agree.
            is_stable_immich_version "$ver" || [ "$ver" = "$pin" ] \
                || why="$(t "Container Immich đang là $ver nhưng file .env ghi '${pin:-trống}'." "The Immich container is $ver but .env says '${pin:-empty}'.")"
        elif [ -n "$(APP_DIR="$dir" svc_cid_all immich-server immich_server)" ]; then
            why="$(t 'Đã có container Immich nhưng không đọc được phiên bản của nó.' 'An Immich container exists but its version cannot be read.')"
        elif ! is_exact_immich_version "$pin"; then
            if trace=$(adopt_database_traces "$dir"); then
                why="$(t "Ở đây từng có database Immich nhưng không rõ phiên bản. Dấu vết: $trace" "There was an Immich database here, but its version is unknown. Trace: $trace")"
            else
                ver=$(immich_install_version)
            fi
        fi
        if [ -n "$why" ]; then
            msg "$(t "DỪNG, chưa thay đổi gì.

$why

Chạy sai phiên bản có thể làm hỏng database. Khi đã biết đúng phiên bản, hãy ghi vào dòng IMMICH_VERSION trong file $dir/.env (ví dụ v3.4.3) rồi thử lại. Phiên bản cũ có ghi trong từng bộ sao lưu." \
                     "STOPPED, nothing was changed.

$why

Running the wrong version can damage the database. Once you know the exact version, put it on the IMMICH_VERSION line of $dir/.env (for example v3.4.3) and try again. Each backup set records its version.")" 18 78
            return 1
        fi
    fi

    if [ "$resume" != "resume" ]; then
        local reboot_note=""
        [ "$GPU_TYPE" = "NVIDIA" ] && [ "$GPU_READY" = false ] && reboot_note="$(t '

⚠️  Cần KHỞI ĐỘNG LẠI sau khi cài driver NVIDIA; công cụ sẽ nhớ và tiếp tục.' '

⚠️  A REBOOT is needed after the NVIDIA driver; the tool will remember and resume.')"
        ask "$(t "Tiến trình ($mode):
1. Kiểm tra điều kiện   2. Docker   3. Driver GPU ($GPU_TYPE)
4. Cấu hình Immich — $dir, cổng $port${ver:+, phiên bản $ver}
5. Tăng tốc phần cứng   6. Xác minh${reboot_note}

Bắt đầu?" \
                "Steps ($mode):
1. Preflight   2. Docker   3. GPU driver ($GPU_TYPE)
4. Configure Immich — $dir, port $port${ver:+, version $ver}
5. Hardware acceleration   6. Verify${reboot_note}

Start?")" 18 78 || return
    fi

    clear
    log "=== SETUP mode=$mode dir=$dir port=$port ver=${ver:-latest} resume=${resume:-no} ==="
    preflight_setup || { pause_return; return; }
    install_docker_ce || { msg "$(t 'Cài Docker THẤT BẠI' 'Docker installation FAILED')\n${DOCKER_WHY:+$DOCKER_WHY\n}$LOG_FILE" 15 76; pause_return; return; }

    if [ "$GPU_TYPE" = "NVIDIA" ] && [ "$GPU_READY" = false ]; then
        if install_nvidia_stack; then
            set_pending setup "APP_DIR=$dir" "PORT=$port" "MODE=$mode" || { pause_return; return 1; }
            msg "$(t "⚠️  CẦN KHỞI ĐỘNG LẠI

Sau khi máy bật lại, mở công cụ — menu sẽ có mục 'R: Tiếp tục'
để hoàn tất với đúng thư mục và cổng đã chọn." \
                    "⚠️  REBOOT REQUIRED

After the restart, open the tool — the menu shows an 'R: Resume'
item that finishes with the same folder and port.")" 14 74
            ask "$(t 'Khởi động lại NGAY BÂY GIỜ?' 'Reboot NOW?')" 9 60 && { clear; global_cleanup; reboot; }
            return
        fi
        ask "$(t 'Cài driver NVIDIA thất bại. Tiếp tục KHÔNG có tăng tốc GPU?' 'NVIDIA driver failed. Continue WITHOUT GPU acceleration?')" 10 70 || return
        GPU_TYPE="NONE"
    fi

    if [ "$mode" = "reinstall" ] || [ "$mode" = "adopt" ]; then
        # Reinstall/adopt means RECREATE using the CURRENT .env + Compose graph.
        # Never replace the user's compose file. A clean upstream reset is a
        # separate explicit action in the hardware-acceleration workflow.
        [ -f "$dir/.env" ] && [ -f "$dir/docker-compose.yml" ] || {
            msg "$(t 'Reinstall cần cả .env và docker-compose.yml hiện tại.' 'Reinstall requires the existing .env and docker-compose.yml.')" 9 72
            return 1
        }
        local bdir; bdir="${STATE_DIR}/config-backups/$(date +%Y%m%d-%H%M%S)"
        mkdir -p "$bdir" || return 1
        cp -p "$dir/.env" "$dir/docker-compose.yml" "$bdir/" || { say_bad "config backup"; return 1; }
        [ -f "$dir/$HWACCEL_FILE" ] && cp -p "$dir/$HWACCEL_FILE" "$bdir/"
        say_ok "$(t 'Giữ nguyên Compose và cấu hình dữ liệu; bản chụp tại' 'Keeping Compose and data configuration; snapshot at'): $bdir"
        # Reinstall promises to keep the currently running version. Pull and
        # recreate with an environment override first, leaving .env byte-for-byte
        # unchanged until the new containers are VERIFIED. Only then is a moving
        # tag (e.g. release) replaced by the exact running version.
        banner "$(t 'TẢI & TÁI TẠO IMMICH' 'PULL & RECREATE IMMICH')"
        # Use the exact resolved version when available. The persistent pin is
        # committed only after successful verification below.
        if [[ "$ver" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
            IMMICH_VERSION="$ver" pull_guarded "$dir" || { msg "$(t 'Tải image thất bại — .env và Compose hiện có chưa bị thay đổi.' 'Image pull failed — the existing .env and Compose files were not changed.')" 9 72; return 1; }
            # Checked again: the download can take long enough to lose a disk.
            setup_db_guard "$mode" "$dir" || return 1
            (cd "$dir" && IMMICH_VERSION="$ver" docker compose up -d --force-recreate) || {
                say_bad "$(t 'Tái tạo container thất bại — cấu hình vẫn giữ nguyên' 'Container recreation failed — configuration is still unchanged')"; return 1; }
        else
            pull_guarded "$dir" || { msg "$(t 'Tải image thất bại — .env và Compose hiện có chưa bị thay đổi.' 'Image pull failed — the existing .env and Compose files were not changed.')" 9 72; return 1; }
            setup_db_guard "$mode" "$dir" || return 1
            (cd "$dir" && docker compose up -d --force-recreate) || {
                say_bad "$(t 'Tái tạo container thất bại — cấu hình vẫn giữ nguyên' 'Container recreation failed — configuration is still unchanged')"; return 1; }
        fi
        firewall_sync_after_compose || true
        if verify_immich "$dir" "$port"; then
            if [ "$mode" = "reinstall" ] || [ "$mode" = "adopt" ]; then
                local actual_ver
                actual_ver=$(get_running_version "$dir" 2>/dev/null) || actual_ver=""
                [ -z "$actual_ver" ] && [[ "$ver" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] && actual_ver="$ver"
                if [[ "$actual_ver" =~ ^v[0-9]+\.[0-9]+(\.[0-9]+)?([.-][A-Za-z0-9._-]+)?$ ]] \
                   && [ "$(env_get IMMICH_VERSION "$dir/.env")" != "$actual_ver" ]; then
                    env_set IMMICH_VERSION "$actual_ver" "$dir/.env" || { say_bad "IMMICH_VERSION pin"; return 1; }
                    say_ok "$(t "Đã ghim phiên bản sau khi xác minh: $actual_ver" \
                                  "Pinned the verified version: $actual_ver")"
                fi
            fi
            clear_pending || true
            state_write_pairs APP_DIR "$dir" IMMICH_PORT "$port" || {
                say_bad "$(t 'Hệ thống chạy được nhưng không lưu được trạng thái izz-immich — kiểm tra dung lượng đĩa.' \
                             'The system is running but izz-immich state could not be saved — check disk space.')"
                return 1
            }
            if [ "$mode" = "adopt" ]; then
                say_ok "$(t 'Đã tiếp quản/cứu lần cài dở; cấu hình hiện có được giữ nguyên' 'Existing/interrupted installation adopted; current configuration preserved')"
            else
                say_ok "$(t 'Cài lại hoàn tất; Compose tùy chỉnh được giữ nguyên' 'Reinstall complete; custom Compose preserved')"
            fi
        else
            say_bad "$(t 'Cài lại xong nhưng xác minh thất bại; xem log, cấu hình gốc vẫn còn' 'Reinstall finished but verification failed; see logs; original configuration remains')"
            return 1
        fi
        pause_return
        return 0
    fi

    banner "$(t 'CẤU HÌNH IMMICH' 'CONFIGURING IMMICH')"
    mkdir -p "$dir" || { msg "$(t 'Không tạo được thư mục' 'Cannot create directory'): $dir" 8 66; pause_return; return; }
    cd "$dir" || { msg "$(t 'Không vào được thư mục' 'Cannot enter directory'): $dir" 8 66; pause_return; return; }
    chmod 700 "$dir"

    local base_url tc="$WORK_DIR/compose.dl" te="$WORK_DIR/env.dl"
    [ -n "$ver" ] || ver=$(immich_install_version)
    say_info "$(t 'Phiên bản Immich sẽ cài' 'Immich version to install'): $ver"
    base_url="https://github.com/immich-app/immich/releases/download/${ver}"
    curl -fsSL --connect-timeout 15 --max-time 120 -o "$tc" "$base_url/docker-compose.yml" && [ -s "$tc" ] \
        || { msg "$(t 'Tải docker-compose.yml thất bại' 'Failed to download docker-compose.yml')" 8 66; pause_return; return; }
    curl -fsSL --connect-timeout 15 --max-time 120 -o "$te" "$base_url/example.env" && [ -s "$te" ] \
        || { msg "$(t 'Tải .env thất bại' 'Failed to download .env')" 8 66; pause_return; return; }

    # Reinstall returned earlier and never reaches this block. From here on,
    # configuration is strictly a fresh install into the already-validated
    # empty directory.
    env_set IMMICH_VERSION   "$ver" "$te" || { say_bad "IMMICH_VERSION"; pause_return; return; }
    env_set UPLOAD_LOCATION  "${dir}/library"  "$te" || { say_bad "UPLOAD_LOCATION"; pause_return; return; }
    env_set DB_DATA_LOCATION "${dir}/postgres" "$te" || { say_bad "DB_DATA_LOCATION"; pause_return; return; }
    env_set DB_PASSWORD      "$(openssl rand -hex 16)" "$te" || { say_bad "DB_PASSWORD"; pause_return; return; }
    if [ "$port" != "2283" ] || [ -n "$bind" ]; then
        apply_port_binding "$tc" "$port" "$bind" \
            || { say_bad "$(t 'Không đặt được cổng trong docker-compose.yml' 'Could not set the port in docker-compose.yml')"; pause_return; return; }
    fi
    install -m 600 "$tc" "$dir/docker-compose.yml"
    install -m 600 "$te" "$dir/.env"

    apply_hwaccel "$dir" || say_warn "$(t 'Bỏ qua tăng tốc phần cứng' 'Skipping hardware acceleration')"

    banner "$(t 'KHỞI ĐỘNG IMMICH' 'STARTING IMMICH')"
    pull_guarded "$dir" || { msg "$(t 'Tải image thất bại — xem nhật ký rồi chạy lại.' 'Image download failed — check the log and retry.')" 9 70; pause_return; return; }
    setup_db_guard fresh "$dir" || return 1
    docker compose up -d
    firewall_sync_after_compose || true

    if verify_immich "$dir" "$port"; then
        clear_pending || true
        state_write_pairs APP_DIR "$dir" IMMICH_PORT "$port" || {
            say_bad "$(t 'Cài đặt chạy được nhưng không lưu được trạng thái — kiểm tra dung lượng rồi chạy lại.' \
                         'Install is running but state could not be saved — check disk space and rerun.')"
            pause_return; return 1
        }
        APP_DIR="$dir"
        local hint relogin="" imm_url
        hint=$(gpu_manual_hint)
        imm_url=$(best_immich_url "$port")
        [ "$NEED_RELOGIN" = true ] && relogin="$(t '

⚠️  Đăng xuất rồi đăng nhập lại để dùng docker không cần sudo.' '

⚠️  Log out and back in to use docker without sudo.')"
        msg "$(t "✅ CÀI ĐẶT THÀNH CÔNG (đã xác minh)

Immich: ${imm_url}
Tăng tốc: ${HAS_GPU}${relogin}

💾 Tiếp theo: thiết lập SAO LƯU trong nhóm Quản trị." \
                "✅ INSTALLATION VERIFIED

Immich: ${imm_url}
Acceleration: ${HAS_GPU}${relogin}

💾 Next: set up BACKUP from the Administration group.")" 20 78
        clear
        banner "$(t 'BƯỚC TIẾP THEO' 'NEXT STEPS')"
        [ "$mode" = "fresh" ] && open_url "http://localhost:${port}" "Immich" "$(t 'Tạo tài khoản quản trị đầu tiên' 'Create the first admin account')"
        [ -n "$hint" ] && { echo ""; say_warn "$(t 'Bước thủ công bắt buộc' 'Required manual step'): $hint"; }
        pause_return
    else
        msg "$(t "⚠️  CHƯA HOÀN TẤT — xác minh thất bại

  cd $dir && docker compose logs --tail 50" \
                "⚠️  NOT COMPLETE — verification failed

  cd $dir && docker compose logs --tail 50")" 12 74
        pause_return
    fi
}

# =============================================================================
#  MODULE: IMPORT MEDIA
#
#  Session model: disks are mounted once per session and reused for any number
#  of imports; only leaving the session releases them.
#
#  OWNERSHIP RULE: the session tracks exactly which mounts, MD arrays and LVM
#  volume groups IT created, and releases only those. Arrays or volume groups
#  that were already active before — possibly serving other workloads — are
#  never stopped. The tracking lists are append-only for the whole session.
# =============================================================================

MOUNTED_LIST=()      # mountpoints created by this session
ACTIVATED_MD=()      # MD arrays assembled by this session
ACTIVATED_VG=()      # LVM VG UUIDs activated by this session
RO_SET=()            # block devices switched to read-only by this session
declare -A MOUNT_DEV      # mountpoint -> canonical block device
declare -A MEDIA_CACHE

MEDIA_EXT='jpg|jpeg|png|heic|heif|gif|bmp|tiff|webp|dng|raw|cr2|cr3|nef|arw|orf|rw2|raf|mp4|mov|avi|mkv|m4v|3gp|mts|m2ts|wmv|webm|mpg|mpeg'

# Always prints exactly ONE integer.
media_count_of() {
    find "$1" -type f 2>/dev/null | count_matches -iE "\.(${MEDIA_EXT})$"
}
media_count_cached() {
    local d="$1"
    [ -z "${MEDIA_CACHE[$d]:-}" ] && MEDIA_CACHE[$d]=$(media_count_of "$d")
    printf '%s' "${MEDIA_CACHE[$d]}"
}

# A disk counts as EXTERNAL only with positive evidence: USB/FireWire
# transport, hot-pluggable, or removable media. Anything else that is not a
# system disk is shown to the user as "unverified" and never auto-mounted.
disk_is_external() {
    local line
    line=$(lsblk -dP -o TRAN,HOTPLUG,RM "/dev/$1" 2>/dev/null) || return 1
    case "$(lsblk_field "$line" TRAN)" in usb|ieee1394) return 0 ;; esac
    [ "$(lsblk_field "$line" HOTPLUG)" = "1" ] && return 0
    [ "$(lsblk_field "$line" RM)" = "1" ] && return 0
    return 1
}

# apfs-fuse: pinned by commit AND by the hash of the built binary, so an
# existing binary (left from an older version, or modified) is never trusted
# blindly.
ensure_apfs_tool() {
    local bin="/opt/apfs-fuse/build/apfs-fuse" want head binsum
    want="${APFS_FUSE_COMMIT:-$(state_get APFS_FUSE_COMMIT)}"
    if [ -x "$bin" ] && [ -n "$want" ]; then
        head=$(cd /opt/apfs-fuse 2>/dev/null && git rev-parse HEAD 2>/dev/null) || head=""
        binsum=$(sha256sum "$bin" 2>/dev/null | cut -d' ' -f1)
        if [ "$head" = "$want" ] && [ -n "$binsum" ] && [ "$binsum" = "$(state_get APFS_FUSE_BIN_SHA256)" ]; then
            APFS_BIN="$bin"; return 0
        fi
        say_warn "$(t 'Bản apfs-fuse hiện có không khớp bản đã ghim — sẽ biên dịch lại' \
                      'The existing apfs-fuse does not match the pinned build — rebuilding')"
    elif [ -x "$bin" ]; then
        say_info "$(t 'Có apfs-fuse chưa được ghim (từ phiên bản cũ) — sẽ biên dịch lại để ghim' \
                      'Found an unpinned apfs-fuse (from an older version) — rebuilding to pin it')"
    fi

    ask "$(t 'Cần công cụ apfs-fuse để đọc ổ APFS (macOS).

Biên dịch apfs-fuse ngay? (2-5 phút)' \
            'The apfs-fuse tool is needed to read APFS (macOS) disks.

Build apfs-fuse now? (2-5 minutes)')" 11 72 || return 1

    clear
    banner "$(t 'BIÊN DỊCH apfs-fuse' 'BUILDING apfs-fuse')"
    apt_install fuse3 libfuse3-dev bzip2 libbz2-dev cmake gcc g++ git libattr1-dev zlib1g-dev || return 1
    rm -rf /opt/apfs-fuse
    git clone --quiet "$APFS_FUSE_REPO" /opt/apfs-fuse || { say_bad "git clone"; return 1; }
    if [ -n "$want" ]; then
        (cd /opt/apfs-fuse && git checkout --quiet "$want") || {
            say_bad "$(t "Không tìm thấy commit đã ghim: $want" "Pinned commit not found: $want")"; return 1; }
    else
        want=$(cd /opt/apfs-fuse && git rev-parse HEAD)
        say_info "$(t 'Ghim commit lần đầu' 'Pinning commit on first use'): ${want:0:12}"
    fi
    ( cd /opt/apfs-fuse && git submodule update --init --recursive --quiet \
      && mkdir -p build && cd build && cmake .. >/dev/null && make -j"$(nproc)" >/dev/null ) \
      || { say_bad "$(t 'Biên dịch thất bại' 'Build failed')"; return 1; }
    [ -x "$bin" ] || { say_bad "$(t 'Không thấy binary sau khi build' 'Binary missing after build')"; return 1; }
    state_write_pairs APFS_FUSE_COMMIT "$want" APFS_FUSE_BIN_SHA256 "$(sha256sum "$bin" | cut -d' ' -f1)" || {
        say_bad "$(t 'Không lưu được pin apfs-fuse — từ chối dùng bản build không được ghi nhận' \
                     'Could not persist the apfs-fuse pin — refusing to use an unrecorded build')"
        return 1
    }
    grep -q "^user_allow_other" /etc/fuse.conf 2>/dev/null || echo "user_allow_other" >> /etc/fuse.conf
    APFS_BIN="$bin"
    say_ok "apfs-fuse @ ${want:0:12}"
}

# Assemble ONLY the arrays whose members sit on the selected disks, read-only.
# mdadm must be installed BEFORE discovery: "mdadm --examine" is what finds
# the array UUIDs, and on a fresh machine it silently found nothing.
assemble_scoped() {
    local -a members=("$@") uuids=()
    local dev uuid active path
    [ ${#members[@]} -eq 0 ] && return 0

    if ! command -v mdadm >/dev/null 2>&1; then
        apt_install mdadm || { say_bad "$(t 'Không cài được mdadm — bỏ qua các ổ RAID' 'Could not install mdadm — skipping RAID disks')"; return 1; }
    fi
    for dev in "${members[@]}"; do
        uuid=$(mdadm --examine --export "$dev" 2>/dev/null | grep -m1 '^MD_UUID=' | cut -d= -f2) || uuid=""
        [ -n "$uuid" ] && uuids+=("$uuid")
    done
    if [ ${#uuids[@]} -eq 0 ]; then
        say_warn "$(t 'Không đọc được thông tin RAID từ các thành viên' 'Could not read RAID metadata from the members')"
        return 0
    fi
    active=$(mdadm --detail --scan 2>/dev/null) || active=""

    for uuid in $(printf '%s\n' "${uuids[@]}" | sort -u); do
        if grep -q "UUID=${uuid}" <<< "$active"; then
            say_info "$(t "Mảng RAID $uuid đã chạy từ trước — không đụng tới" "RAID array $uuid was already active — leaving it alone")"
            continue
        fi
        if mdadm --assemble --scan --readonly --uuid="$uuid" >>"$LOG_FILE" 2>&1; then
            path=$(mdadm --detail --scan 2>/dev/null | grep "UUID=${uuid}" | awk '{print $2}')
            if [ -n "$path" ]; then
                ACTIVATED_MD+=("$path")
                say_ok "$(t 'Đã lắp mảng RAID (chỉ đọc)' 'Assembled RAID array (read-only)'): $path"
            fi
        else
            say_warn "$(t "Không lắp được mảng RAID $uuid" "Could not assemble RAID array $uuid")"
        fi
    done
}

# Activate ONLY volume groups whose physical volumes are on our devices.
# Selecting by VG UUID avoids clashes with a host VG of the same name.
activate_scoped_lvm() {
    local -a pvs_=("$@")
    local pv vgu act
    [ ${#pvs_[@]} -eq 0 ] && return 0
    command -v vgchange >/dev/null 2>&1 || apt_install lvm2 || return 1
    pvscan --cache >/dev/null 2>&1 || true

    for pv in "${pvs_[@]}"; do
        vgu=$(pvs --noheadings -o vg_uuid "$pv" 2>/dev/null | tr -d ' ')
        [ -z "$vgu" ] && continue
        printf '%s\n' "${ACTIVATED_VG[@]:-}" | grep -qx "$vgu" && continue
        act=$(lvs --noheadings -o lv_active --select "vg_uuid=${vgu}" 2>/dev/null | tr -d ' ')
        if grep -q "active" <<< "$act"; then
            say_info "$(t 'Volume group đã hoạt động từ trước — không đụng tới' 'Volume group was already active — leaving it alone')"
            continue
        fi
        if vgchange -ay --select "vg_uuid=${vgu}" >>"$LOG_FILE" 2>&1; then
            ACTIVATED_VG+=("$vgu")
            say_ok "$(t 'Đã kích hoạt volume group' 'Activated volume group'): $vgu"
        fi
    done
}

mount_one() {
    local dev="$1" fstype="$2" mp
    findmnt -S "$dev" >/dev/null 2>&1 && return 0
    mp="${SRC_PREFIX}-$(basename "$dev")"
    if mountpoint -q "$mp" 2>/dev/null; then
        say_warn "$mp $(t 'đang được dùng — bỏ qua' 'is in use — skipping')"; return 1
    fi
    if ! set_block_ro "$dev"; then
        say_warn "$dev: $(t 'không khoá được chỉ-đọc ở tầng thiết bị — chỉ dựa vào tuỳ chọn mount' \
                            'could not set block-level read-only — relying on mount options only')"
    fi
    mkdir -p "$mp"
    case "$fstype" in
        apfs)
            [ -z "${APFS_BIN:-}" ] && { rmdir "$mp" 2>/dev/null; say_warn "$dev: $(t 'thiếu apfs-fuse' 'apfs-fuse missing')"; return 1; }
            "$APFS_BIN" -o allow_other,ro,nosuid,nodev "$dev" "$mp" >>"$LOG_FILE" 2>&1 || true ;;
        ntfs|ntfs3)
            mount -t ntfs-3g -o ro,nosuid,nodev "$dev" "$mp" >>"$LOG_FILE" 2>&1 \
                || mount -t ntfs3 -o ro,nosuid,nodev "$dev" "$mp" >>"$LOG_FILE" 2>&1 || true ;;
        ext2|ext3|ext4)
            mount -t "$fstype" -o ro,nosuid,nodev,noload "$dev" "$mp" >>"$LOG_FILE" 2>&1 \
                || mount -t "$fstype" -o ro,nosuid,nodev "$dev" "$mp" >>"$LOG_FILE" 2>&1 || true ;;
        xfs)
            mount -t xfs -o ro,nosuid,nodev,norecovery "$dev" "$mp" >>"$LOG_FILE" 2>&1 || true ;;
        btrfs)
            mount -t btrfs -o ro,nosuid,nodev,rescue=nologreplay "$dev" "$mp" >>"$LOG_FILE" 2>&1 \
                || mount -t btrfs -o ro,nosuid,nodev,nologreplay "$dev" "$mp" >>"$LOG_FILE" 2>&1 || true ;;
        *)  mount -o ro,nosuid,nodev "$dev" "$mp" >>"$LOG_FILE" 2>&1 || true ;;
    esac
    if mountpoint -q "$mp" 2>/dev/null; then
        MOUNTED_LIST+=("$mp")
        MOUNT_DEV["$mp"]=$(readlink -f "$dev")
        say_ok "$dev ($fstype) → $mp $(t '(chỉ đọc)' '(read-only)')"
        return 0
    fi
    rmdir "$mp" 2>/dev/null
    # If this mount never succeeded, do not leave a device read-only for the
    # rest of the session merely because the attempted filesystem was bad.
    restore_block_rw_if_owned "$dev" || say_warn "$(t 'Mount thất bại và chưa trả thiết bị về read-write' 'Mount failed and the device could not be restored read-write'): $dev"
    say_warn "$dev ($fstype): $(t 'mount thất bại' 'mount failed')"
    return 1
}

auto_mount_sources() {
    clear
    banner "$(t 'CHUẨN BỊ NGUỒN DỮ LIỆU' 'PREPARING DATA SOURCES')"

    local line path fstype size label mp type disk
    local -a ext=() unv=() raid_members=() lvm_members=()

    # Discover candidates. Parsed with lsblk_field — no eval.
    while IFS= read -r line; do
        path=$(lsblk_field "$line" PATH);        fstype=$(lsblk_field "$line" FSTYPE)
        size=$(lsblk_field "$line" SIZE);        label=$(lsblk_field "$line" LABEL)
        mp=$(lsblk_field "$line" MOUNTPOINT);    type=$(lsblk_field "$line" TYPE)
        if [ -z "$fstype" ] || [ -n "$mp" ]; then continue; fi
        case "$type" in part|disk) ;; *) continue ;; esac
        case "$path" in /dev/loop*|/dev/sr*|/dev/zram*) continue ;; esac
        case "$fstype" in swap|crypto_LUKS|squashfs) continue ;; esac
        is_protected_disk "$path" && continue

        disk=$(parent_disks "$path" | head -1)
        if disk_is_external "$disk"; then
            case "$fstype" in
                linux_raid_member) raid_members+=("$path") ;;
                LVM2_member)       lvm_members+=("$path") ;;
                *)                 ext+=("${path}|${fstype}|${size}|${label}") ;;
            esac
        else
            unv+=("${path}|${fstype}|${size}|${label}")
        fi
    done < <(lsblk -P -o PATH,FSTYPE,SIZE,LABEL,MOUNTPOINT,TYPE 2>/dev/null)

    # Internal, non-system partitions are never mounted without consent.
    if [ ${#unv[@]} -gt 0 ]; then
        local -a items=()
        local p pd pf ps pl
        for p in "${unv[@]}"; do
            IFS='|' read -r pd pf ps pl <<< "$p"
            items+=("${pd}|${pf}" "$(printf '%-8s %-7s %s' "$pf" "$ps" "$pl")" "OFF")
        done
        local picked
        picked=$(whiptail --backtitle "$BACKTITLE" --title "$(t 'Ổ CHƯA XÁC ĐỊNH' 'UNVERIFIED DISKS')" --checklist \
"$(t 'Các phân vùng sau KHÔNG được nhận diện là ổ rời (USB/cắm nóng).
Chúng có thể là ổ nội bộ. Chỉ chọn nếu bạn chắc chắn đó là nguồn ảnh.' \
    'These partitions were NOT identified as external (USB/hot-plug).
They may be internal disks. Select only if you are sure they hold media.')\n\nSPACE: $(t 'chọn' 'select')" \
            20 80 8 "${items[@]}" 3>&1 1>&2 2>&3) || picked=""
        for p in $picked; do
            p="${p//\"/}"
            pd="${p%%|*}"; pf="${p#*|}"
            case "$pf" in
                linux_raid_member) raid_members+=("$pd") ;;
                LVM2_member)       lvm_members+=("$pd") ;;
                *)                 ext+=("${pd}|${pf}||") ;;
            esac
        done
        clear
        banner "$(t 'CHUẨN BỊ NGUỒN DỮ LIỆU' 'PREPARING DATA SOURCES')"
    fi

    # RAID first (it can expose LVM PVs or filesystems), then LVM.
    if [ ${#raid_members[@]} -gt 0 ]; then
        assemble_scoped "${raid_members[@]}"
        local md f
        for md in "${ACTIVATED_MD[@]:-}"; do
            [ -z "$md" ] && continue
            f=$(lsblk -no FSTYPE "$md" 2>/dev/null | head -1)
            case "$f" in
                LVM2_member) lvm_members+=("$md") ;;
                "")          ;;
                *)           ext+=("${md}|${f}||") ;;
            esac
        done
    fi
    if [ ${#lvm_members[@]} -gt 0 ]; then
        activate_scoped_lvm "${lvm_members[@]}"
        local vgu lv f
        for vgu in "${ACTIVATED_VG[@]:-}"; do
            [ -z "$vgu" ] && continue
            while read -r lv; do
                [ -z "$lv" ] && continue
                f=$(lsblk -no FSTYPE "$lv" 2>/dev/null | head -1)
                [ -n "$f" ] && ext+=("${lv}|${f}||")
            done < <(lvs --noheadings -o lv_path --select "vg_uuid=${vgu}" 2>/dev/null | tr -d ' ')
        done
    fi

    if [ ${#ext[@]} -eq 0 ]; then
        say_info "$(t 'Không có ổ ngoài nào cần mount' 'No external disks to mount')"
        sleep 2
        return 0
    fi

    # Install filesystem tools for what we actually found
    local p need_ntfs=false need_exfat=false need_apfs=false
    for p in "${ext[@]}"; do
        case "$(cut -d'|' -f2 <<< "$p")" in
            ntfs|ntfs3) need_ntfs=true ;; exfat) need_exfat=true ;; apfs) need_apfs=true ;;
        esac
    done
    [ "$need_ntfs" = true ]  && ! command -v ntfs-3g   >/dev/null 2>&1 && apt_install ntfs-3g
    [ "$need_exfat" = true ] && ! command -v fsck.exfat >/dev/null 2>&1 && apt_install exfatprogs
    [ "$need_apfs" = true ]  && ensure_apfs_tool

    # Everything READ-ONLY: the kernel then refuses writes to the originals
    # regardless of any bug in this script.
    for p in "${ext[@]}"; do
        IFS='|' read -r path fstype _ _ <<< "$p"
        mount_one "$path" "$fstype" || true
    done

    echo ""
    say_ok "$(t "Phiên này đang giữ ${#MOUNTED_LIST[@]} điểm mount" "This session holds ${#MOUNTED_LIST[@]} mount(s)")"
    sleep 2
}

# Release ONLY what this session created, in reverse order. A resource that
# cannot be released yet (still busy) STAYS tracked, so a later attempt — or
# the cleanup on exit — still knows about it.
release_sources() {
    local quiet="${1:-}" i mp vgu md dev left
    local -a keep_m=() keep_v=() keep_md=() keep_ro=()

    for (( i=${#MOUNTED_LIST[@]}-1; i>=0; i-- )); do
        mp="${MOUNTED_LIST[$i]}"
        [ -z "$mp" ] && continue
        if mountpoint -q "$mp" 2>/dev/null; then
            if umount "$mp" 2>/dev/null; then
                rmdir "$mp" 2>/dev/null
                unset 'MOUNT_DEV[$mp]'
                [ -z "$quiet" ] && say_ok "$(t 'Đã tháo' 'Unmounted') $mp"
            else
                keep_m=("$mp" ${keep_m[@]+"${keep_m[@]}"})
                say_warn "$(t 'Chưa tháo được (đang có tiến trình dùng)' 'Could not unmount yet (still in use)'): $mp"
            fi
        else
            rmdir "$mp" 2>/dev/null
            unset 'MOUNT_DEV[$mp]'
        fi
    done
    for vgu in ${ACTIVATED_VG[@]+"${ACTIVATED_VG[@]}"}; do
        if vgchange -an --select "vg_uuid=${vgu}" >>"$LOG_FILE" 2>&1; then
            [ -z "$quiet" ] && say_ok "$(t 'Đã tắt volume group' 'Deactivated volume group') $vgu"
        else
            keep_v+=("$vgu")
        fi
    done
    for md in ${ACTIVATED_MD[@]+"${ACTIVATED_MD[@]}"}; do
        if mdadm --stop "$md" >>"$LOG_FILE" 2>&1; then
            [ -z "$quiet" ] && say_ok "$(t 'Đã dừng mảng RAID' 'Stopped RAID array') $md"
        else
            keep_md+=("$md")
        fi
    done
    # Restore read-write only after every mount that uses the device is gone.
    # A busy mount must retain BOTH layers of read-only protection.
    local busy mdev
    for dev in ${RO_SET[@]+"${RO_SET[@]}"}; do
        [ -b "$dev" ] || continue
        busy=false
        for mp in ${keep_m[@]+"${keep_m[@]}"}; do
            mdev="${MOUNT_DEV[$mp]:-}"
            [ "$mdev" = "$dev" ] && { busy=true; break; }
        done
        if [ "$busy" = true ]; then
            keep_ro+=("$dev")
        elif ! blockdev --setrw "$dev" 2>/dev/null; then
            keep_ro+=("$dev")
        fi
    done

    MOUNTED_LIST=(${keep_m[@]+"${keep_m[@]}"})
    ACTIVATED_VG=(${keep_v[@]+"${keep_v[@]}"})
    ACTIVATED_MD=(${keep_md[@]+"${keep_md[@]}"})
    RO_SET=(${keep_ro[@]+"${keep_ro[@]}"})

    left=$(( ${#MOUNTED_LIST[@]} + ${#ACTIVATED_VG[@]} + ${#ACTIVATED_MD[@]} + ${#RO_SET[@]} ))
    if [ "$left" -eq 0 ]; then
        IMPORT_SESSION_ACTIVE=false
        return 0
    fi
    say_warn "$(t "Còn $left tài nguyên chưa giải phóng — đóng các cửa sổ đang mở ổ đó rồi thử lại." \
                  "$left resource(s) still held — close anything using that disk and try again.")"
    return 1
}

build_source_list() {
    SRC_ITEMS=()
    local seen=" " mp cnt
    for mp in "${MOUNTED_LIST[@]:-}"; do
        [ -z "$mp" ] && continue
        cnt=$(media_count_cached "$mp")
        SRC_ITEMS+=("$mp" "$(printf '%7s media  %s' "$cnt" "$(t 'phiên này' 'this session')")")
        seen="${seen}${mp} "
    done
    while read -r mp; do
        [ -z "$mp" ] && continue
        case "$seen" in *" $mp "*) continue ;; esac
        case "$mp" in "$BACKUP_MOUNT"*|"$APP_DIR"*) continue ;; esac
        cnt=$(media_count_cached "$mp")
        [ "$cnt" -eq 0 ] && continue
        SRC_ITEMS+=("$mp" "$(printf '%7s media  %s' "$cnt" "$(t 'đã mount sẵn' 'already mounted')")")
    done < <(findmnt -rno TARGET 2>/dev/null | grep -E "^/media/|^/mnt/")
}

# ---- API key: optional storage, never on the command line --------------------
get_api_key() {
    local saved=""
    [ -f "$API_KEY_FILE" ] && saved=$(<"$API_KEY_FILE")
    # A saved key is never passed to whiptail: command-line arguments are
    # readable by every local user through "ps".
    if [[ "$saved" =~ ^[A-Za-z0-9+/=_-]{8,}$ ]] \
       && ask "$(t "Dùng API key đã lưu (kết thúc bằng …${saved: -4})?\n\nChọn No để nhập key khác." \
                   "Use the saved API key (ending in …${saved: -4})?\n\nChoose No to enter another one.")" 11 70; then
        API_KEY="$saved"
        return 0
    fi
    # Typing is shown in clear text on purpose: a mistyped key is far more
    # likely than a shoulder-surfer, and hidden fields make typos invisible.
    API_KEY=$(whiptail --backtitle "$BACKTITLE" --title "API KEY" --inputbox \
        "$(t 'Nhập API Key của Immich:
(Web UI → Account Settings → API Keys → New API Key)

Key hiển thị rõ để bạn kiểm tra và sửa nếu gõ nhầm.' \
            'Enter your Immich API key:
(Web UI → Account Settings → API Keys → New API Key)

The key is shown so you can verify it and fix typos.')" 14 76 "" 3>&1 1>&2 2>&3) || return 1
    [ -z "$API_KEY" ] && return 1
    if ! [[ "$API_KEY" =~ ^[A-Za-z0-9+/=_-]+$ ]]; then
        msg "$(t 'API key chứa ký tự không hợp lệ' 'The API key contains invalid characters')" 8 62
        return 1
    fi
    if [ "$API_KEY" != "$saved" ]; then
        if ask "$(t "Lưu key để lần sau không phải nhập lại?

Lưu tại: $API_KEY_FILE (quyền 600, chỉ root đọc được).
Có thể xoá bất kỳ lúc nào trong menu phiên nhập." \
                    "Save the key so you do not have to type it again?

Stored at: $API_KEY_FILE (mode 600, root only).
It can be deleted any time from the import session menu.")" 13 74; then
            printf '%s' "$API_KEY" > "$API_KEY_FILE"
            chmod 600 "$API_KEY_FILE"
        fi
    fi
    return 0
}

# ---- immich-cli, hard-pinned by OCI digest -----------------------------------
# Prefer an already verified local image so Import also works offline after the
# image has been pulled/imported once. A local tag or image ID alone is NOT
# trusted: it must either resolve through the exact pinned reference, or expose
# the pinned digest in RepoDigests. Otherwise we pull the immutable reference.
cli_local_verified_ref() {  # prints a runnable local ref/id when verified
    local wanted_digest id rd
    wanted_digest="${IMMICH_CLI_IMAGE##*@}"

    # Fast path: Docker already knows the exact repo@digest reference.
    if docker image inspect "$IMMICH_CLI_IMAGE" >/dev/null 2>&1; then
        printf '%s' "$IMMICH_CLI_IMAGE"
        return 0
    fi

    # Air-gapped/manual import path: accept only a local image whose RepoDigests
    # proves the same immutable content digest. Do not trust tags or IDs alone.
    while IFS= read -r id; do
        [ -n "$id" ] || continue
        while IFS= read -r rd; do
            [ -n "$rd" ] || continue
            if [ "${rd##*@}" = "$wanted_digest" ]; then
                printf '%s' "$id"
                return 0
            fi
        done < <(docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "$id" 2>/dev/null || true)
    done < <(docker image ls -q --no-trunc 2>/dev/null | sort -u)
    return 1
}

cli_image_ref() {
    local ref
    if ref=$(cli_local_verified_ref); then
        printf '%s' "$ref"
        return 0
    fi

    # Identity could not be proven locally. Pull the exact immutable digest;
    # this intentionally fails on a fully air-gapped host rather than running
    # an unverifiable image that merely has a familiar tag/name.
    docker pull "$IMMICH_CLI_IMAGE" >>"$LOG_FILE" 2>&1 || {
        # cli_image_ref is normally called through command substitution; keep
        # stdout reserved for the returned image reference and send diagnostics
        # to stderr so the user can actually see them.
        say_bad "$(t 'Không có immich-cli đã xác minh trong máy và không tải được digest đã ghim. Với máy air-gapped, cách thực tế là cung cấp đúng digest qua registry/mirror nội bộ (hoặc image store hỗ trợ giữ manifest digest). docker save/load kiểu classic có thể không giữ RepoDigests nên không được dùng làm bằng chứng xác minh.' \
                    'No verified local immich-cli image is available and the pinned digest could not be pulled. For an air-gapped host, seed the exact digest through an internal registry/mirror (or an image store that preserves the manifest digest). Classic docker save/load may not preserve RepoDigests and is therefore not accepted as proof of identity.')" >&2
        return 1
    }
    docker image inspect "$IMMICH_CLI_IMAGE" >/dev/null 2>&1 || return 1
    printf '%s' "$IMMICH_CLI_IMAGE"
}

# Run one upload pass. The key is passed through a private env-file, not as a
# -e argument visible in the process list.
cli_upload_unlocked() {
    local dir="$1" port="$2" out="$3" ref ef rc
    ref=$(cli_image_ref) || { say_bad "$(t 'Không lấy được immich-cli' 'Could not obtain immich-cli')"; return 2; }
    ef="$WORK_DIR/cli.env"
    printf 'IMMICH_INSTANCE_URL=%s\nIMMICH_API_KEY=%s\n' "http://127.0.0.1:${port}/api" "$API_KEY" > "$ef"
    chmod 600 "$ef"
    IN_UPLOAD=true
    docker run --rm --net=host --env-file "$ef" -v "${dir}:/import:ro" \
        "$ref" upload --recursive /import 2>&1 | tee "$out" | tee -a "$LOG_FILE"
    rc=${PIPESTATUS[0]}
    IN_UPLOAD=false
    rm -f "$ef"
    return "$rc"
}


cli_upload() {
    # Import mutates both the Immich database and library. Hold OP_LOCK only
    # for the actual upload command, not while the user browses menus/disks.
    run_locked cli_upload_unlocked "$@"
}

# Returns the number of newly uploaded files, or FAILS when the output cannot
# be interpreted. "Could not parse" must never be read as "nothing left".
parse_upload_count() {
    local f="$1" n
    n=$(grep -ioE "successfully uploaded [0-9]+" "$f" 2>/dev/null | grep -oE "[0-9]+" | tail -1)
    if [ -n "$n" ]; then printf '%s' "$n"; return 0; fi
    if grep -qiE "all assets were already uploaded|no new (files|assets)|found 0 new|nothing to upload" "$f" 2>/dev/null; then
        printf '0'; return 0
    fi
    return 1
}

do_one_import() {
    local port="$1"
    build_source_list
    [ ${#SRC_ITEMS[@]} -eq 0 ] && { msg "$(t 'Không có nguồn nào chứa ảnh/video' 'No source containing media found')" 9 70; return; }

    local dir
    dir=$(whiptail --backtitle "$BACKTITLE" --title "$(t 'CHỌN NGUỒN' 'SELECT SOURCE')" \
        --menu "$(t 'Các nguồn sẵn sàng (số file đã quét):' 'Ready sources (media counts pre-scanned):')\n\n$(footer_msg)" 20 84 8 \
        "${SRC_ITEMS[@]}" "MANUAL" "✏️  $(t 'Nhập đường dẫn thủ công' 'Enter a path manually')" 3>&1 1>&2 2>&3) || return
    if [ "$dir" = "MANUAL" ]; then
        dir=$(whiptail --backtitle "$BACKTITLE" --inputbox "$(t 'Đường dẫn thư mục' 'Directory path'):" 10 72 "" 3>&1 1>&2 2>&3) || return
    fi
    [ -d "$dir" ] || { msg "$(t 'Không tìm thấy' 'Not found'): $dir" 8 62; return; }

    local -a sub_items=()
    local d n
    while read -r d; do
        [ -z "$d" ] && continue
        n=$(media_count_cached "$d")
        [ "$n" -gt 0 ] && sub_items+=("$d" "$(printf '%7s media' "$n")")
    done < <(find "$dir" -mindepth 1 -maxdepth 2 -type d 2>/dev/null | head -30)
    if [ ${#sub_items[@]} -gt 0 ]; then
        local pick
        pick=$(whiptail --backtitle "$BACKTITLE" --title "$(t 'THU HẸP PHẠM VI' 'NARROW DOWN')" \
            --menu "$(t 'Chọn thư mục con hoặc lấy toàn bộ:' 'Pick a subfolder or take everything:')\n\n$(footer_msg)" 20 84 8 \
            "$dir" "★ $(t 'TOÀN BỘ' 'EVERYTHING') ($(media_count_cached "$dir") media)" \
            "${sub_items[@]}" 3>&1 1>&2 2>&3) && dir="$pick"
    fi

    local count; count=$(media_count_cached "$dir")
    [ "$count" -eq 0 ] && { msg "$(t 'Không có ảnh/video trong' 'No media files in'):\n$dir" 10 72; return; }

    get_api_key || return

    clear
    banner "$(t 'ĐANG NHẬP' 'IMPORTING'): $count media"
    say "$dir → Immich :$port"
    say_info "$(t 'Ctrl+C để huỷ lần nhập này (ổ vẫn giữ mount)' 'Ctrl+C cancels this import (disks stay mounted)')"

    IMPORT_CANCELLED=false
    local out1="$WORK_DIR/pass1.log" out2="$WORK_DIR/pass2.log" rc rc2 newup
    cli_upload "$dir" "$port" "$out1"; rc=$?

    if [ "$IMPORT_CANCELLED" = true ]; then
        msg "$(t "ĐÃ HUỶ theo yêu cầu.

Phần đã tải lên vẫn nằm trên server; chạy lại sẽ tự
bỏ qua các file đã có. Ổ vẫn được giữ mount." \
                "CANCELLED at your request.

Files already uploaded remain on the server; a rerun
skips them automatically. Disks remain mounted.")" 13 70
        return
    fi

    # Second-pass verification: Immich CLI de-duplicates by content, so a
    # zero-upload second pass is useful evidence that the CLI sees nothing new.
    # It is NOT a per-file manifest/checksum proof that every source file exists
    # on the server. An unparsable
    # result is reported as UNKNOWN, never as complete.
    local integrity
    if [ "$rc" -ne 0 ]; then
        integrity="—"
    else
        echo ""
        say "$(t '=== KIỂM TRA LƯỢT 2 (theo immich-cli) ===' '=== SECOND PASS (per immich-cli) ===')"
        cli_upload "$dir" "$port" "$out2"; rc2=$?
        if [ "$IMPORT_CANCELLED" = true ]; then
            integrity="$(t 'CHƯA KIỂM TRA (đã huỷ)' 'NOT VERIFIED (cancelled)')"
        elif [ "$rc2" -ne 0 ]; then
            integrity="❌ $(t "KHÔNG XÁC ĐỊNH — lượt kiểm tra lỗi (mã $rc2)" "UNKNOWN — check pass failed (code $rc2)")"
        elif newup=$(parse_upload_count "$out2"); then
            if [ "$newup" -eq 0 ]; then
                integrity="✅ $(t 'CLI không còn file mới để tải (khử trùng lặp theo nội dung)' 'CLI finds nothing left to upload (content de-duplication)')"
            else
                integrity="⚠️  $(t "lượt 2 tải thêm $newup file — nên chạy lại" "second pass uploaded $newup more — run again")"
            fi
        else
            integrity="❓ $(t 'KHÔNG XÁC ĐỊNH — không đọc được kết quả của immich-cli' \
                             'UNKNOWN — could not interpret immich-cli output')"
        fi
        say "$integrity"
    fi

    echo ""
    if [ "$rc" -eq 0 ]; then
        msg "$(t "NHẬP XONG

Nguồn: $dir
Số file: $count
Kiểm tra lượt 2: $integrity

Ảnh cần thời gian xử lý nền (thumbnail, AI).
Theo dõi: Administration → Jobs" \
                "IMPORT COMPLETE

Source: $dir
Files: $count
Second-pass check: $integrity

Background processing (thumbnails, AI) takes time.
Monitor at: Administration → Jobs")" 16 78
    else
        msg "$(t "NHẬP LỖI (mã $rc)

Ổ vẫn được GIỮ MOUNT để bạn thử lại ngay.
Nhật ký: $LOG_FILE" \
                "IMPORT FAILED (code $rc)

Disks are kept MOUNTED so you can retry immediately.
Log: $LOG_FILE")" 13 72
    fi
}

module_import() {
    if [ "$IMMICH_INSTALLED" != true ]; then
        msg "$(t 'Chưa cài Immich — hãy chạy Cài đặt lần đầu trước.' 'Immich is not installed — run Initial Setup first.')" 9 64
        return
    fi
    if [ "$H_IMMICH" != "up" ]; then
        ask "$(t 'Immich chưa chạy đầy đủ — việc nhập có thể thất bại. Vẫn tiếp tục?' \
                  'Immich is not fully up — the import may fail. Continue anyway?')" 10 72 || return
    fi
    command -v docker >/dev/null 2>&1 || { msg "$(t 'Chưa có Docker' 'Docker not installed')" 8 60; return; }

    IMPORT_SESSION_ACTIVE=true
    if ask "$(t 'Bước 1: Tự động mount các ổ RỜI đang cắm (USB / cắm nóng)

Hỗ trợ: APFS (macOS), NTFS, exFAT, ext4, btrfs, ổ Synology (RAID+LVM).
Ổ nội bộ không được mount tự động — bạn sẽ được hỏi riêng.
Mọi thứ mount CHỈ ĐỌC.

Tiếp tục?' \
                'Step 1: Auto-mount attached EXTERNAL disks (USB / hot-plug)

Supports: APFS (macOS), NTFS, exFAT, ext4, btrfs, Synology (RAID+LVM).
Internal disks are never mounted automatically — you will be asked.
Everything is mounted READ-ONLY.

Continue?')" 19 76; then
        auto_mount_sources
    fi

    local port; port=$(get_current_port "$APP_DIR")
    while true; do
        local c
        c=$(whiptail --backtitle "$BACKTITLE" --title "$(t 'PHIÊN NHẬP DỮ LIỆU' 'IMPORT SESSION')" \
            --menu "$(t "Mount của phiên: ${#MOUNTED_LIST[@]}  |  RAID: ${#ACTIVATED_MD[@]}  |  LVM: ${#ACTIVATED_VG[@]}  |  Immich :$port

Mount và kết quả quét được GIỮ giữa các lần nhập." \
                        "Session mounts: ${#MOUNTED_LIST[@]}  |  RAID: ${#ACTIVATED_MD[@]}  |  LVM: ${#ACTIVATED_VG[@]}  |  Immich :$port

Mounts and scan results are KEPT between imports.")\n\n$(footer_msg)" 21 80 7 \
            "1" "📥 $(t 'Nhập một thư mục' 'Import a folder')" \
            "2" "🔄 $(t 'Quét lại số liệu' 'Rescan counts')" \
            "3" "💽 $(t 'Mount thêm ổ vừa cắm' 'Mount newly attached disks')" \
            "4" "📋 $(t 'Xem những gì phiên đang giữ' 'Show what this session holds')" \
            "5" "🔑 $(t 'Xoá API key đã lưu' 'Delete the saved API key')" \
            "6" "📦 $(t 'Xem phiên bản immich-cli đã ghim' 'Show hard-pinned immich-cli')" \
            "0" "🚪 $(t 'Thoát & giải phóng' 'Exit & release')" 3>&1 1>&2 2>&3) || c="0"
        case "$c" in
            1) do_one_import "$port" ;;
            2) MEDIA_CACHE=(); say_ok "$(t 'Sẽ quét lại' 'Will rescan')"; sleep 1 ;;
            3) auto_mount_sources ;;           # appends; never resets the lists
            4) clear; banner "$(t 'TÀI NGUYÊN CỦA PHIÊN' 'SESSION RESOURCES')"
               echo "Mounts:"; printf '  %s\n' "${MOUNTED_LIST[@]:-—}"
               echo "RAID:";   printf '  %s\n' "${ACTIVATED_MD[@]:-—}"
               echo "LVM:";    printf '  %s\n' "${ACTIVATED_VG[@]:-—}"
               pause_return ;;
            5) rm -f "$API_KEY_FILE"; say_ok "$(t 'Đã xoá API key' 'API key deleted')"; sleep 1 ;;
            6) clear; banner "immich-cli"
               echo "$IMMICH_CLI_IMAGE"
               say_info "$(t 'Pin được cố định trong source; cập nhật dependency cần một release izz-immich mới.'                                   'The pin is fixed in source; dependency updates require a new izz-immich release.')"
               pause_return ;;
            0) clear; release_sources; pause_return; return ;;
        esac
    done
}

# =============================================================================
#  MODULE: BACKUP & RESTORE
#
#  Layout on the backup disk:
#    sets/<timestamp>/immich-db.sql.gz   database dump
#    sets/<timestamp>/config/            .env, docker-compose.yml, hwaccel override
#    sets/<timestamp>/manifest           version, component results
#    library/                            media (shared, accumulates, never pruned)
#    .izz-last-status                    result of the last run (read by dashboard)
#
#  Consistency model — stated honestly: the database is dumped FIRST, then the
#  library is synced. This reduces one common mismatch, but concurrent user
#  uploads/deletes can still make DB and media represent different instants.
#  It is NOT a true point-in-time snapshot; the restore screen says so.
# =============================================================================

write_backup_script() {
    local app_dir="$1" uuid="$2"
    # Both values are embedded in a generated shell script: allow only
    # characters that cannot break its syntax.
    [[ "$app_dir" =~ ^/[A-Za-z0-9._/-]+$ ]] || { say_bad "write_backup_script: unsafe APP_DIR"; return 1; }
    [[ "$uuid" =~ ^[A-Za-z0-9-]+$ ]] || { say_bad "write_backup_script: invalid UUID"; return 1; }
    local out="$WORK_DIR/izz-immich-backup.sh.new"
    cat > "$out" <<BKS
#!/usr/bin/env bash
# Generated by izz-immich ${VERSION} — daily backup job (systemd timer).
set -uo pipefail
umask 077
APP_DIR="${app_dir}"
BACKUP_MOUNT="${BACKUP_MOUNT}"
BACKUP_UUID="${uuid}"
LOCK="${OP_LOCK}"
STATE_FILE="${STATE_FILE}"
KEEP_DAYS=14
MIN_OK=${MIN_OK_SETS}
LOG="\${BACKUP_MOUNT}/backup.log"
D=\$(date +%Y%m%d-%H%M%S)
SET="\${BACKUP_MOUNT}/sets/\${D}"

lg(){ echo "[\$(date '+%F %T')] \$1" >> "\$LOG"; echo "\$1"; }
status(){  # result db library config — written atomically and VERIFIED
    local tmp="\${BACKUP_MOUNT}/.izz-last-status.\$\$"
    printf 'time=%s\nset=%s\nresult=%s\ndb=%s\nlibrary=%s\nconfig=%s\nuuid=%s\n' \\
        "\$(date +%s)" "\$D" "\$1" "\$2" "\$3" "\$4" "\$BACKUP_UUID" > "\$tmp" \\
      && mv -f "\$tmp" "\${BACKUP_MOUNT}/.izz-last-status" \\
      && grep -q "^result=\$1\\\$" "\${BACKUP_MOUNT}/.izz-last-status"
}

# Shares the operation lock with Setup/Repair/Restore/Migration. When busy the
# run is skipped WITHOUT touching the last status (a skip is not a failure;
# the dashboard's staleness check still catches repeated skips).
exec 7>"\$LOCK"
flock -n 7 || { echo "another izz-immich operation is running — skipped"; exit 75; }

# An interrupted restore leaves an empty or half-loaded database. Saving that
# as a good set would push the real backups out through retention. The state
# file is only searched, never sourced. A skip leaves the last status as it is.
if [ -e "\$STATE_FILE" ]; then
    MARK=\$(grep -m1 '^RESTORE_IN_PROGRESS=' "\$STATE_FILE"); rc=\$?
    [ "\$rc" -le 1 ] || { echo "$(t 'Không đọc được' 'Cannot read') \$STATE_FILE"; exit 1; }
    if [ "\${MARK#*=}" = 1 ]; then
        echo "$(t 'Bỏ qua sao lưu: lần KHÔI PHỤC trước bị ngắt giữa chừng, database chưa đúng. Hãy mở izz-immich và vào Sửa lỗi.' 'Backup skipped: a previous RESTORE was interrupted and the database is not right. Open izz-immich and run Repair.')"
        exit 75
    fi
fi

# The right mountpoint is not enough: the RIGHT DISK must be mounted there.
[ "\$(findmnt -no UUID "\$BACKUP_MOUNT" 2>/dev/null)" = "\$BACKUP_UUID" ] \\
    || { echo "backup disk \$BACKUP_UUID is not mounted at \$BACKUP_MOUNT"; exit 1; }
[ -d "\$APP_DIR" ] || { lg "Immich not installed, skipping"; exit 0; }
command -v rsync >/dev/null 2>&1 || { lg "ERROR rsync not installed"; status failed skipped failed skipped; exit 1; }

# With the data disk missing, Docker may have started PostgreSQL on an empty
# folder. A dump of that would look perfect and push the real sets out.
# The tool's own checks, copied verbatim so that both always agree.
LANG_UI="${LANG_UI}"; LOG_FILE=/dev/null
$(declare -f t log say_bad env_get state_get data_paths fstab_mount_ancestor restore_expected_mount_ok pg_cluster_dir db_dir_has_cluster db_host_dir data_mount_missing)
if AT=\$(data_mount_missing "\$APP_DIR"); then
    lg "ERROR data disk not mounted: \$AT — nothing was backed up and no old set was removed"
    status failed failed skipped skipped; exit 1
fi
# A hand-edited Compose file can hide the database from these checks. Then it
# is still saved when it holds photos, but no old set is removed.
DOUBT=""
if ! AT=\$(db_host_dir "\$APP_DIR"); then DOUBT="database location unknown: \$AT"
elif ! db_dir_has_cluster "\$AT"; then DOUBT="no database in \$AT"
fi

# Keep our own log bounded.
if [ -f "\$LOG" ] && [ "\$(stat -c %s "\$LOG")" -gt 5242880 ]; then
    tail -n 5000 "\$LOG" > "\$LOG.tmp" && mv -f "\$LOG.tmp" "\$LOG"
fi

mkdir -p "\$SET/config" "\${BACKUP_MOUNT}/library" || { echo "cannot create \$SET"; exit 1; }
lg "=== backup \$D start ==="
envget(){ grep -m1 "^\$1=" "\$APP_DIR/.env" 2>/dev/null | cut -d= -f2- | sed -e "s/^[\\"']//" -e "s/[\\"']\\\$//"; }
DBU=\$(envget DB_USERNAME); DBU=\${DBU:-postgres}

# Containers are resolved through Compose SERVICES, not hard-coded names.
cid(){ local id; id=\$(cd "\$APP_DIR" && docker compose ps -q "\$1" 2>/dev/null); id=\${id%%\$'\\n'*}
       [ -z "\$id" ] && { id=\$(docker ps -q -f "name=^\$2\\\$" 2>/dev/null); id=\${id%%\$'\\n'*}; }
       printf '%s' "\$id"; }
PG=\$(cid database immich_postgres)
SRV=\$(cid immich-server immich_server)

DB=failed; LIB=failed; CFG=failed

# 1. Database. No '-t' on docker exec (a pty turns LF into CRLF). Every stage
#    of the pipeline must succeed. The header check deliberately avoids
#    "zcat | head | grep -q": under pipefail zcat gets SIGPIPE on any
#    real-size dump and the check would fail even for a perfect dump.
DUMP="\$SET/immich-db.sql.gz"
if [ -n "\$PG" ]; then
    # Immich rebuilds some tables right after it starts, and a table that goes away stops
    # the dump. So one more try, a minute later, before this counts as a failure.
    for f in 1 2; do
        docker exec "\$PG" pg_dumpall --clean --if-exists --username="\$DBU" 2>>"\$LOG" | gzip > "\$DUMP"
        st=("\${PIPESTATUS[@]}")
        HDR=\$( { zcat "\$DUMP" 2>/dev/null || true; } | head -c 4096 ) || true
        if [ "\${st[0]}" -eq 0 ] && [ "\${st[1]}" -eq 0 ] && gzip -t "\$DUMP" 2>/dev/null \\
           && grep -q "PostgreSQL database cluster dump" <<< "\$HDR"; then
            DB=ok; lg "OK database \$(du -h "\$DUMP" | cut -f1)"
            break
        else
            if [ "\$f" = 1 ]; then
                lg "WARN database dump (pg_dumpall=\${st[0]} gzip=\${st[1]}) or unreadable/invalid; trying once more"; sleep "\${IZZ_DUMP_WAIT:-60}"
            else lg "ERROR database dump (pg_dumpall=\${st[0]} gzip=\${st[1]}) or unreadable/invalid"; fi
        fi
    done
else
    lg "ERROR database container not found"
fi

# 2. Library. No --delete: files removed from Immich survive in the backup
#    (the dashboard warns when the backup disk runs low).
UPLOAD=\$(envget UPLOAD_LOCATION)
[ -n "\$UPLOAD" ] && [[ "\$UPLOAD" != /* ]] && UPLOAD="\$APP_DIR/\${UPLOAD#./}"
if [ -d "\$UPLOAD" ] && rsync -a --exclude='/backups/' "\$UPLOAD/" "\${BACKUP_MOUNT}/library/" 2>>"\$LOG"; then
    LIB=ok; lg "OK library (Immich internal database-backups excluded)"
else
    lg "ERROR library sync"
fi

# 3. Configuration of the SAME set: .env, the base compose and every file in
#    COMPOSE_FILE that exists. Any copy that does not verify fails the part.
CFG=ok
for f in .env docker-compose.yml \$(envget COMPOSE_FILE | tr ':' ' '); do
    case "\$f" in /*) src="\$f" ;; *) src="\$APP_DIR/\$f" ;; esac
    dst="\$SET/config/\$(basename "\$f")"
    [ -f "\$dst" ] && continue
    case "\$f" in .env|docker-compose.yml) ;; *) [ -f "\$src" ] || continue ;; esac
    if ! { cp -p "\$src" "\$dst" 2>>"\$LOG" && cmp -s "\$src" "\$dst"; }; then CFG=failed; lg "ERROR config: \$f"; fi
done
[ "\$CFG" = ok ] && lg "OK config"

# Photos in the database just saved. Unknown stays unknown, never 0.
ASSETS=unknown
if [ "\$DB" = ok ]; then
    DBN=\$(envget DB_DATABASE_NAME); DBN=\${DBN:-immich}
    for q in asset assets; do
        c=\$(docker exec "\$PG" psql -U "\$DBU" -d "\$DBN" -tAc "SELECT count(*) FROM \$q" 2>/dev/null | tr -d ' \\r\\n')
        [[ "\$c" =~ ^[0-9]+\$ ]] && { ASSETS=\$c; break; }
    done
fi
if [ -n "\$DOUBT" ]; then
    case "\$ASSETS" in 0|unknown) DB=failed; lg "ERROR \$DOUBT, and no photos were found in the running database" ;;
                       *) lg "NOTE \$DOUBT — saved from the running container" ;; esac
fi

VER=""
[ -n "\$SRV" ] && VER=\$(docker inspect "\$SRV" --format '{{index .Config.Labels "org.opencontainers.image.version"}}' 2>/dev/null | tr -d ' \\r\\n"')
case "\$VER" in ""|"<no value>") VER="unknown" ;; esac
MAN="\$SET/manifest"
if ! { printf 'set=%s\nimmich_version=%s\ndb=%s\nlibrary=%s\nconfig=%s\nassets=%s\n' "\$D" "\$VER" "\$DB" "\$LIB" "\$CFG" "\$ASSETS" > "\$MAN.tmp" \\
       && mv -f "\$MAN.tmp" "\$MAN" && grep -q "^set=\$D\\\$" "\$MAN"; }; then
    lg "ERROR manifest"; CFG=failed
fi
sync

# Retention by STATUS, not only by age: the newest MIN_OK valid sets are never
# deleted, however old — a long run of failures must not erase the last good
# backup. The set just taken is never touched.
KEEP_UPTO=\$(cat "\${BACKUP_MOUNT}/.izz-keep-upto" 2>/dev/null)
SINCE=\$(state_get BACKUP_KEEP_BEFORE)      # when this machine last created a new database
[[ "\$SINCE" > "\$KEEP_UPTO" ]] && KEEP_UPTO=\$SINCE
case "\$ASSETS" in
    ""|0|*[!0-9]*) KEEP_UPTO=99999999-999999
        lg "NOTE photos in the database: \$ASSETS — old backup sets are all kept" ;;
    *)  # Far fewer photos than an older set: maybe not the same database.
        MAXA=\$(cat "\${BACKUP_MOUNT}/sets/"*/manifest 2>/dev/null | grep -E '^assets=[0-9]+\$' | cut -d= -f2 | sort -n | tail -1)
        if [ -n "\$DOUBT" ] || [ "\$((ASSETS * 2))" -lt "\${MAXA:-0}" ]; then
            KEEP_UPTO=99999999-999999
            lg "NOTE \${DOUBT:-only \$ASSETS photos, an older set has \$MAXA} — old backup sets are all kept"
        fi ;;
esac
okc=0
for s in \$(ls -1d "\${BACKUP_MOUNT}/sets/"*/ 2>/dev/null | sort -r); do
    s="\${s%/}"
    valid=no
    grep -q '^db=ok' "\$s/manifest" 2>/dev/null \
      && grep -q '^config=ok' "\$s/manifest" 2>/dev/null \
      && grep -q '^library=ok' "\$s/manifest" 2>/dev/null && valid=yes
    if [ "\$s" = "\$SET" ]; then [ "\$valid" = yes ] && okc=\$((okc+1)); continue; fi
    if [ "\$valid" = yes ] && [ "\$okc" -lt "\$MIN_OK" ]; then okc=\$((okc+1)); continue; fi
    # Sets that were on the disk before this installation started using it may
    # be the only copy of an earlier library: never deleted here.
    { [ -z "\$KEEP_UPTO" ] || [[ "\${s##*/}" > "\$KEEP_UPTO" ]]; } || continue
    [ -n "\$(find "\$s" -maxdepth 0 -mtime "+\${KEEP_DAYS}" 2>/dev/null)" ] && rm -rf -- "\$s"
done

if [ "\$DB" = ok ] && [ "\$LIB" = ok ] && [ "\$CFG" = ok ]; then
    status ok "\$DB" "\$LIB" "\$CFG" || { echo "cannot write status"; exit 1; }
    lg "=== backup \$D OK ==="; exit 0
elif [ "\$DB" = ok ]; then
    status partial "\$DB" "\$LIB" "\$CFG" || { echo "cannot write status"; exit 1; }
    lg "=== backup \$D PARTIAL ==="; exit 76
else
    status failed "\$DB" "\$LIB" "\$CFG" || { echo "cannot write status"; exit 1; }
    lg "=== backup \$D FAILED ==="; exit 1
fi
BKS
    bash -n "$out" || { say_bad "backup script syntax"; rm -f "$out"; return 1; }
    install -m 700 "$out" /usr/local/bin/.izz-immich-backup.sh.new || return 1
    mv -f /usr/local/bin/.izz-immich-backup.sh.new /usr/local/bin/izz-immich-backup.sh || return 1
}

backup_candidates() {
    BK_ITEMS=()
    local line path size fstype uuid type
    while IFS= read -r line; do
        path=$(lsblk_field "$line" PATH);   size=$(lsblk_field "$line" SIZE)
        fstype=$(lsblk_field "$line" FSTYPE); uuid=$(lsblk_field "$line" UUID)
        type=$(lsblk_field "$line" TYPE)
        [ -z "$uuid" ] && continue
        case "$type" in part|disk|lvm|raid1|raid5|raid6|raid10) ;; *) continue ;; esac
        case "$fstype" in ext4|xfs|btrfs) ;; *) continue ;; esac
        # Neither the system disk NOR any disk holding Immich's own data.
        is_protected_disk "$path" && continue
        BK_ITEMS+=("$uuid" "$(printf '%-12s %-7s %s' "$(basename "$path")" "$size" "$fstype")")
    done < <(lsblk -P -o PATH,SIZE,FSTYPE,UUID,TYPE 2>/dev/null)
}


# Code 75 has two causes; naming the wrong one would send the user away.
backup_skipped_reason() {
    if [ "$(state_get RESTORE_IN_PROGRESS)" = 1 ]; then
        say_warn "$(t 'CHƯA sao lưu: lần KHÔI PHỤC trước bị ngắt giữa chừng. Hãy vào Sửa lỗi trước.' \
                      'NOT backed up: a previous RESTORE was interrupted. Open Repair first.')"
    else
        say_warn "$(t 'Đang có thao tác khác chạy — bỏ qua lần này' 'Another operation is running — skipped')"
    fi
}

backup_run_now() {
    [ -x /usr/local/bin/izz-immich-backup.sh ] || { say_bad "$(t 'Chưa thiết lập sao lưu' 'Backup not configured')"; return 1; }
    local rc
    /usr/local/bin/izz-immich-backup.sh 7>&- 9>&-; rc=$?
    echo ""
    case "$rc" in
        0)  say_ok "$(t 'Sao lưu THÀNH CÔNG (đủ database, thư viện, cấu hình)' 'Backup SUCCEEDED (database, library and config)')" ;;
        76) say_warn "$(t 'Sao lưu KHÔNG ĐẦY ĐỦ — database thành công nhưng library/config có lỗi' 'Backup INCOMPLETE — database succeeded but library/config had errors')"
            tail -15 "${BACKUP_MOUNT}/backup.log" 2>/dev/null ;;
        75) backup_skipped_reason ;;
        *)  say_bad "$(t 'Sao lưu THẤT BẠI — xem nhật ký' 'Backup FAILED — see the log')"
            tail -15 "${BACKUP_MOUNT}/backup.log" 2>/dev/null ;;
    esac
    return "$rc"
}

# ---- Restore ------------------------------------------------------------------

# Rewrite the published Immich port in a compose file, then CHECK it. Returns
# 1 when the expected mapping is not present afterwards (long syntax,
# variables...) — the caller must then not pretend the binding moved.
apply_port_binding() {
    local f="$1" port="$2" bind="$3"
    sed -i -E "s#- ['\"]?(127\.0\.0\.1:)?[0-9]+:2283['\"]?#- '${bind}${port}:2283'#" "$f"
    grep -qF -- "- '${bind}${port}:2283'" "$f"
}

restore_list_sets() {
    RS_ITEMS=()
    local d m v db lib cfg
    for d in $(ls -1d "${BACKUP_MOUNT}/sets/"*/ 2>/dev/null | sort -r); do
        # Count only USABLE sets: a run of failures must not hide a good one.
        [ ${#RS_ITEMS[@]} -ge 30 ] && break
        d="${d%/}"; m="$d/manifest"
        [ -f "$d/immich-db.sql.gz" ] || continue
        v=$(grep -m1 '^immich_version=' "$m" 2>/dev/null | cut -d= -f2)
        db=$(grep -m1 '^db=' "$m" 2>/dev/null | cut -d= -f2)
        lib=$(grep -m1 '^library=' "$m" 2>/dev/null | cut -d= -f2)
        cfg=$(grep -m1 '^config=' "$m" 2>/dev/null | cut -d= -f2)
        [ "$db" = ok ] || continue
        RS_ITEMS+=("$d" "$(printf '%s  %-10s cfg:%s lib:%s' "$(basename "$d")" "${v:-?}" "${cfg:-?}" "${lib:-?}")")
    done
}

# True when losing the SSH connection would kill this process: some ancestor is
# sshd, or tailscaled, which serves Tailscale SSH without any sshd. Under tmux or screen the parent chain ends at their server instead, so
# those are recognised without asking them. The chain also survives sudo, which
# strips SSH_CONNECTION and SSH_TTY.
dies_with_ssh() {
    local p="$$" name ppid n=0
    while [[ "$p" =~ ^[0-9]+$ ]] && [ "$p" -gt 1 ] && [ "$n" -lt 64 ]; do
        name=$(awk '/^Name:/{sub(/^Name:[[:space:]]*/, ""); print; exit}' "/proc/$p/status" 2>/dev/null) || return 1
        case "$name" in sshd*|tailscaled*) return 0 ;; esac
        ppid=$(awk '/^PPid:/{print $2; exit}' "/proc/$p/status" 2>/dev/null) || return 1
        p="$ppid"; n=$((n + 1))
    done
    return 1
}

# ---- Interrupted restore -----------------------------------------------------
# Between moving the old database aside and verifying the new one, a dropped
# connection or a power cut leaves an empty or half-loaded database directory.
# Starting Immich on it shows the "create admin" page as if all photos were
# gone. The marker is written BEFORE the move and cleared only once a database
# is verified in place, or once the user keeps the current one on purpose.
RI_DBDIR=""; RI_DBOLD=""; RI_RBDIR=""; RI_MARKED=false

# Identity of a PostgreSQL cluster: the system identifier, which initdb writes
# into the first 8 bytes of global/pg_control and which never changes. A path
# proves nothing: with the data disk not mounted, the same path can hold a new,
# empty database. Prints 16 hex digits, or nothing when it cannot be read.
restore_db_id() {  # restore_db_id <dir>
    local id c
    c=$(pg_cluster_dir "$1") && [ -r "$c/global/pg_control" ] || return 0
    id=$(od -An -v -tx1 -N8 "$c/global/pg_control" | tr -d ' \n')
    [[ "$id" =~ ^[0-9a-f]{16}$ ]] && [ "$id" != "0000000000000000" ] && printf '%s' "$id"
    return 0
}

restore_mark() {   # restore_mark <dbdir> <dbold> <rbdir>
    local id=""
    # <dbold> is empty when there is no old database (restore onto a new disk).
    if [ -n "$2" ]; then
        if [ -e "$2" ]; then id=$(restore_db_id "$2"); else id=$(restore_db_id "$1"); fi
    fi
    state_write_pairs RESTORE_DBDIR "$1" RESTORE_DBOLD "$2" RESTORE_RBDIR "$3" RESTORE_DBID "$id" RESTORE_IN_PROGRESS "1" \
        && [ "$(state_get RESTORE_IN_PROGRESS)" = "1" ] && [ "$(state_get RESTORE_DBOLD)" = "$2" ]
}
restore_unmark() {
    state_write_pairs RESTORE_IN_PROGRESS "" RESTORE_DBDIR "" RESTORE_DBOLD "" RESTORE_RBDIR "" RESTORE_DBID "" \
        && [ -z "$(state_get RESTORE_IN_PROGRESS)" ]
}

# True only when the marked old database itself is back at its place: nothing
# left at the rollback path, the disk mounted as fstab says, same identity.
# Anything that cannot be read counts as "not proven".
restore_old_db_home() {
    local want
    [ -n "$RI_DBOLD" ] && [ ! -e "$RI_DBOLD" ] && db_dir_has_cluster "$RI_DBDIR" || return 1
    want=$(state_get RESTORE_DBID)
    [ -n "$want" ] || return 1
    # Subshell: this runs on every dashboard refresh and must not fill the log.
    ( LOG_FILE=/dev/null; restore_expected_mount_ok "$RI_DBDIR" ) >/dev/null 2>&1 || return 1
    [ "$(restore_db_id "$RI_DBDIR")" = "$want" ]
}

# Sets RI_DBDIR, RI_DBOLD, RI_RBDIR, RI_MARKED. Returns 0 while a restore is
# unfinished. Also recognises a restore interrupted under v3.4.0 or older, which
# left no marker: no database, but a rollback copy (RI_MARKED=false). That copy
# may be older than the last restore, so callers must show its date.
restore_interrupted() {
    RI_DBDIR=""; RI_DBOLD=""; RI_RBDIR=""; RI_MARKED=false
    local db d
    if [ "$(state_get RESTORE_IN_PROGRESS)" = "1" ]; then
        RI_MARKED=true
        RI_DBDIR=$(state_get RESTORE_DBDIR); RI_DBOLD=$(state_get RESTORE_DBOLD); RI_RBDIR=$(state_get RESTORE_RBDIR)
        # Moved back by hand, or stopped before the move: nothing is pending.
        if restore_old_db_home; then
            if [ "$OP_LOCK_HELD" = true ]; then
                restore_unmark || log "restore marker could not be cleared (old database is in place)"
                return 1
            fi
            # Another process may be about to move this very database: decide only
            # while no other operation runs, and look again under the lock.
            if ( flock -n 6 && restore_old_db_home \
                 && { restore_unmark || log "restore marker could not be cleared (old database is in place)"; } ) 6>>"$OP_LOCK"; then
                return 1
            fi
        fi
        return 0
    fi
    db=$(env_get DB_DATA_LOCATION "${APP_DIR}/.env"); [ -n "$db" ] || return 1
    [[ "$db" == /* ]] || db="${APP_DIR}/${db#./}"
    db="${db%/}"
    db_dir_has_cluster "$db" && return 1
    [ -e "$db" ] && [ -n "$(ls -A "$db" 2>/dev/null)" ] && return 1
    # An empty directory on an unmounted disk says nothing about the database.
    ( LOG_FILE=/dev/null; restore_expected_mount_ok "$db" ) >/dev/null 2>&1 || return 1
    while IFS= read -r d; do
        db_dir_has_cluster "$d" || continue
        RI_DBDIR="$db"; RI_DBOLD="$d"; RI_RBDIR="${STATE_DIR}/restore-rollback-${d##*.rollback-}"
        return 0
    done < <(compgen -G "${db}.rollback-*" | sort -r)
    return 1
}

# When a rollback copy was set aside, read from its name.
restore_copy_date() {  # restore_copy_date <path>
    if [[ "${1##*.rollback-}" =~ ^([0-9]{4})([0-9]{2})([0-9]{2})-([0-9]{2})([0-9]{2})[0-9]{2}$ ]]; then
        t "${BASH_REMATCH[3]}/${BASH_REMATCH[2]}/${BASH_REMATCH[1]} ${BASH_REMATCH[4]}:${BASH_REMATCH[5]}" \
          "${BASH_REMATCH[1]}-${BASH_REMATCH[2]}-${BASH_REMATCH[3]} ${BASH_REMATCH[4]}:${BASH_REMATCH[5]}"
    else
        t 'không rõ ngày' 'unknown date'
    fi
}

# One sentence for the dashboard. Call after restore_interrupted returned 0.
restore_interrupted_hint() {
    if [ "$RI_MARKED" != true ]; then
        t "Database đang TRỐNG nhưng còn một bản cất riêng ($(restore_copy_date "$RI_DBOLD")). ĐỪNG tạo tài khoản mới trong Immich. Vào Sửa lỗi để xem" \
          "The database is EMPTY but a copy was set aside ($(restore_copy_date "$RI_DBOLD")). Do NOT create a new Immich account. Open Repair to look at it"
    elif [ -z "$RI_DBOLD" ]; then
        t 'Lần KHÔI PHỤC trước chưa xong. ĐỪNG tạo tài khoản mới trong Immich. Vào Sao lưu & khôi phục để chạy lại Khôi phục' \
          'The last RESTORE is not finished. Do NOT create a new Immich account. Open Backup & restore and run Restore again'
    elif ! db_dir_has_cluster "$RI_DBOLD"; then
        t 'Lần KHÔI PHỤC trước chưa xong và không thấy database cũ, có thể ổ đĩa chưa gắn. ĐỪNG tạo tài khoản mới trong Immich. Vào Sửa lỗi' \
          'The last RESTORE is not finished and the old database is not found, perhaps a disk is not attached. Do NOT create a new Immich account. Open Repair'
    else
        t 'Lần KHÔI PHỤC trước bị ngắt giữa chừng. ĐỪNG tạo tài khoản mới trong Immich. Vào Sửa lỗi để quay lại database cũ' \
          'A previous RESTORE was interrupted. Do NOT create a new Immich account. Open Repair to return to the old database'
    fi
}

refuse_if_restore_interrupted() {
    restore_interrupted || return 0
    msg "$(restore_interrupted_hint).

$(t 'Công cụ không xoá file ảnh nào khi khôi phục.' 'A restore never deletes photo files.')" 13 78
    return 1
}

# Going back to a backup ends any unverified Update. Keeping its marker would
# make Repair pin the newer target and upgrade the restored database again.
restore_end_update() {
    [ "$(state_get UPDATE_IN_PROGRESS)" = "1" ] || return 0
    state_write_pairs UPDATE_IN_PROGRESS "" UPDATE_STAGE "" UPDATE_FROM_VERSION "" \
                      UPDATE_TARGET_VERSION "" UPDATE_BACKUP_SET "" \
        || say_warn "$(t 'Không xoá được dấu Update cũ. Đừng chạy Sửa lỗi trước khi kiểm tra' 'Could not clear the old Update marker. Check before running Repair')"
}

# Photos counted by the RUNNING database, or nothing when that is not possible.
# The server must be the very cluster stored in <dbdir>: a container started
# while the disk was away would answer for another database.
restore_measure_photos() {  # restore_measure_photos <dbdir>
    local pg u d disk_id run_id
    pg=$(svc_cid database immich_postgres)
    [ -n "$pg" ] && [ -n "$(restore_db_id "$1")" ] || return 0
    u=$(env_get DB_USERNAME "${APP_DIR}/.env"); d=$(env_get DB_DATABASE_NAME "${APP_DIR}/.env")
    disk_id=$(od -An -v -tu8 -N8 "$(pg_cluster_dir "$1")/global/pg_control" | tr -d ' \n')
    run_id=$(docker exec "$pg" psql -X -U "${u:-postgres}" -d "${d:-immich}" -tAc 'SELECT system_identifier FROM pg_control_system()' 2>>"$LOG_FILE" | tr -d '[:space:]')
    [ -n "$run_id" ] && [ "$run_id" = "$disk_id" ] || return 0
    asset_count "$pg" "${u:-postgres}" "${d:-immich}"
}

# The user loaded or checked the current database and wants to keep it. Only the
# marker is removed: no file is moved or deleted.
restore_keep_current() {
    local n shown word ans was old=""
    word=$(t 'giu' 'keep')
    n=$(restore_measure_photos "$RI_DBDIR")
    if [ -z "$(restore_db_id "$RI_DBDIR")" ]; then
        shown=$(t '⚠️  Không đọc được thông tin database này. Có thể nó đã hỏng.' '⚠️  This database could not be read. It may be damaged.')
    elif [ -z "$n" ]; then
        shown=$(t '⚠️  Không đo được số ảnh, vì database này chưa chạy hoặc không trả lời.' '⚠️  Photos could not be counted: this database is not running or does not answer.')
    elif [ "$n" = 0 ]; then
        shown=$(t '⚠️  Database này KHÔNG có ảnh nào. Nếu bạn từng có ảnh thì đừng giữ nó.' '⚠️  This database holds NO photos. If you had photos, do not keep it.')
    else
        shown=$(t "Đo được $n ảnh/video trong database đang chạy." "$n photos/videos counted in the running database.")
    fi
    if [ -n "$RI_DBOLD" ] && [ -e "$RI_DBOLD" ]; then
        old=$(t "Database cũ vẫn được giữ tại:
$RI_DBOLD" "The old database stays at:
$RI_DBOLD")
    elif [ -n "$RI_DBOLD" ]; then
        old=$(t '⚠️  Không thấy database cũ. Có thể ổ chứa nó chưa được gắn.' '⚠️  The old database is not found. Its disk may not be attached.')
    fi
    ans=$(whiptail --backtitle "$BACKTITLE" --title "$(t 'GIỮ DATABASE HIỆN TẠI' 'KEEP THE CURRENT DATABASE')" --inputbox "$(t "Database hiện tại:
$RI_DBDIR

$shown

$old

Gõ  $word  để dùng database hiện tại từ nay về sau:" \
        "Current database:
$RI_DBDIR

$shown

$old

Type  $word  to use the current database from now on:")" 20 78 3>&1 1>&2 2>&3) || return 1
    ans="${ans//[[:space:]]/}"
    if [ "${ans,,}" != "$word" ]; then
        msg "$(t 'Chữ gõ vào không khớp. Chưa thay đổi gì.' 'The word does not match. Nothing changed.')" 8 60
        return 1
    fi
    # The answer may come much later: the database must still be there.
    if ! db_dir_has_cluster "$RI_DBDIR" || ! restore_expected_mount_ok "$RI_DBDIR"; then
        msg "$(t 'Database hiện tại không còn ở đó. Chưa thay đổi gì.' 'The current database is no longer there. Nothing changed.')" 9 66
        return 1
    fi
    was=$(state_get RESTORE_DBID)
    restore_unmark || {
        msg "$(t 'Không ghi được trạng thái (ổ đầy?). Chưa thay đổi gì.' 'Could not write the state (disk full?). Nothing changed.')" 9 66
        return 1
    }
    [ -n "$was" ] && [ "$(restore_db_id "$RI_DBDIR")" = "$was" ] || restore_end_update
    log "RESTORE: user kept the current database: $RI_DBDIR photos=${n:-unknown} old=${RI_DBOLD:-none}"
    msg "$(t "Từ nay dùng database hiện tại. Không có gì bị xoá.

$old

Nếu Immich chưa chạy, hãy mở Sửa lỗi một lần nữa." \
        "The current database is used from now on. Nothing was deleted.

$old

If Immich is not running, open Repair once more.")" 15 78
}

# Offered by Repair. Nothing is deleted: the unfinished database is renamed.
restore_recover_interrupted() {
    local have_old=false have_cur=false have_cfg=false c text
    # Files first, Docker last: starting the daemon also starts containers by
    # their restart policy, and PostgreSQL fills an empty folder with a new
    # database. db_start_state never starts anything.
    db_start_state "$APP_DIR"
    if [ "$DB_STATE" = mount ]; then refuse_unmounted_data "$APP_DIR"; return 1; fi
    if ! restore_expected_mount_ok "$RI_DBDIR"; then
        msg "$(t "Ổ đĩa chứa database CHƯA được gắn. Chưa thay đổi gì.

$RI_DBDIR

Hãy gắn ổ (hoặc khởi động lại máy), rồi mở lại Sửa lỗi." \
                 "The disk holding the database is NOT mounted. Nothing changed.

$RI_DBDIR

Attach the disk (or restart the machine), then open Repair again.")" 14 78
        return 1
    fi
    [ -n "$RI_DBOLD" ] && db_dir_has_cluster "$RI_DBOLD" && have_old=true
    db_dir_has_cluster "$RI_DBDIR" && have_cur=true
    [ -f "$RI_RBDIR/.env" ] && [ -f "$RI_RBDIR/docker-compose.yml" ] && have_cfg=true

    if [ "$have_cur" != true ] && [ -z "$RI_DBOLD" ]; then
        msg "$(t 'Lần khôi phục vào ổ mới chưa xong. Không có database cũ để quay lại.

Hãy vào Sao lưu & khôi phục và chạy lại Khôi phục.' \
                 'A restore onto a new disk is not finished. There is no old database to return to.

Open Backup & restore and run Restore again.')" 12 76
        return 1
    fi
    if [ "$have_cur" != true ] && { [ "$have_old" != true ] || [ "$have_cfg" != true ]; }; then
        clear
        restore_fatal "$RI_DBDIR" "$RI_DBOLD" "$RI_RBDIR" "$(t 'thiếu bản chụp cấu hình hoặc database cũ' 'the config snapshot or the old database is missing')"
        pause_return; return 1
    fi

    if [ "$have_cur" = true ]; then
        # A database is there, so nothing new can be created. Docker is needed to
        # count photos. With an empty folder, restore_rollback starts it later.
        ensure_docker_running || { restore_docker_down_msg "$RI_DBOLD"; return 1; }
        local -a items=()
        if [ "$have_old" = true ]; then
            text=$(t "Lần KHÔI PHỤC trước bị ngắt giữa chừng.

Database trước khi khôi phục vẫn còn tại:
$RI_DBOLD" "A previous RESTORE was interrupted.

The database from before the restore is still at:
$RI_DBOLD")
            items=("1" "$(t 'Quay lại database trước khi khôi phục (nên chọn)' 'Return to the database from before the restore (recommended)')")
        elif [ -n "$RI_DBOLD" ]; then
            text=$(t "Lần KHÔI PHỤC trước bị ngắt giữa chừng.

⚠️  Không thấy database cũ. Có thể ổ chứa nó chưa được gắn:
$RI_DBOLD" "A previous RESTORE was interrupted.

⚠️  The old database is not found. Its disk may not be attached:
$RI_DBOLD")
        else
            text=$(t "Lần khôi phục vào ổ mới chưa xong. Không có database cũ để quay lại.

Nên làm: vào Sao lưu & khôi phục và chạy lại Khôi phục." \
                     "A restore onto a new disk is not finished. There is no old database to return to.

Recommended: open Backup & restore and run Restore again.")
        fi
        items+=("2" "$(t 'Giữ database hiện tại (chỉ khi bạn đã tự nạp xong)' 'Keep the current database (only if you finished loading it)')" \
                "0" "$(t 'Chưa làm gì, quay lại menu' 'Do nothing, back to the menu')")
        c=$(whiptail --backtitle "$BACKTITLE" --title "$(t 'KHÔI PHỤC DỞ DANG' 'UNFINISHED RESTORE')" --menu "$text

$(t 'Không lựa chọn nào xoá dữ liệu.' 'None of the choices deletes data.')" 20 80 3 "${items[@]}" 3>&1 1>&2 2>&3) || return 1
        case "$c" in
            1) [ "$have_old" = true ] || return 1 ;;
            2) restore_keep_current; return ;;
            *) return 1 ;;
        esac
    elif [ "$RI_MARKED" = true ]; then
        ask "$(t "Lần KHÔI PHỤC trước bị ngắt giữa chừng.

Database trước khi khôi phục vẫn còn tại:
$RI_DBOLD

Quay lại database đó và khởi động Immich?
(Không xoá gì: phần khôi phục dở được đổi tên và giữ lại.)" \
                "A previous RESTORE was interrupted.

The database from before the restore is still at:
$RI_DBOLD

Return to it and start Immich?
(Nothing is deleted: the unfinished database is renamed and kept.)")" 17 80 || return 1
    else
        # No marker: the copy may be a leftover of a much older restore.
        ask "$(t "Thư mục database đang TRỐNG:
$RI_DBDIR

Có một bản database được cất riêng, ngày: $(restore_copy_date "$RI_DBOLD")
$RI_DBOLD

Không rõ đây có phải bản mới nhất của bạn không. Ảnh thêm sau ngày đó có thể không hiện trong Immich, nhưng file ảnh vẫn còn trên ổ.

Dùng bản này và khởi động Immich? (Không xoá gì.)" \
                "The database folder is EMPTY:
$RI_DBDIR

A database copy was set aside on: $(restore_copy_date "$RI_DBOLD")
$RI_DBOLD

It is not known whether this is your latest one. Photos added after that date may not appear in Immich, but the photo files are still on the disk.

Use this copy and start Immich? (Nothing is deleted.)")" 20 80 || return 1
    fi
    clear
    if [ "$have_cfg" != true ]; then
        restore_fatal "$RI_DBDIR" "$RI_DBOLD" "$RI_RBDIR" "$(t 'thiếu bản chụp cấu hình' 'the config snapshot is missing')"
        pause_return; return 1
    fi
    restore_rollback "$RI_DBDIR" "$RI_DBOLD" "$RI_RBDIR" "$(date +%Y%m%d-%H%M%S)" "$(get_current_port "$APP_DIR")"
    c=$?
    pause_return
    return "$c"
}

restore_run() {
    [ -f "${APP_DIR}/.env" ] || { msg "$(t 'Chưa cài Immich' 'Immich is not installed')" 8 60; return; }
    if dies_with_ssh; then
        msg "$(t "Bạn đang kết nối qua SSH. Nếu rớt mạng giữa lúc khôi phục, database sẽ bị bỏ dở, nên công cụ DỪNG ở đây.

Hãy thoát ra và mở lại trong tmux (vẫn chạy khi rớt mạng):

  sudo apt install tmux
  tmux new -s izz
  sudo $0

Rớt mạng thì SSH lại và gõ:  tmux attach -t izz" \
                 "You are connected over SSH. A dropped connection during a restore would leave the database half-loaded, so the tool STOPS here.

Quit and reopen it inside tmux (which survives disconnects):

  sudo apt install tmux
  tmux new -s izz
  sudo $0

After a disconnect, log in again and type:  tmux attach -t izz")" 19 78
        return 1
    fi
    # An unfinished restore onto a new disk (no old database) may simply be run
    # again. What it left behind is NOT an old database worth returning to.
    local unfinished="" unfinished_moves=false
    if restore_interrupted; then
        if [ -n "$RI_DBOLD" ]; then refuse_if_restore_interrupted; return 1; fi
        unfinished="$RI_DBDIR"
    fi
    restore_list_sets
    [ ${#RS_ITEMS[@]} -eq 0 ] && { msg "$(t 'Không có bộ sao lưu hợp lệ nào' 'No valid backup set found')" 8 64; return; }

    local set
    set=$(whiptail --backtitle "$BACKTITLE" --title "$(t 'CHỌN BỘ SAO LƯU' 'SELECT BACKUP SET')" \
        --menu "$(t 'Mỗi bộ gồm database + cấu hình + phiên bản cùng thời điểm.' \
                    'Each set holds database + config + version from the same moment.')\n\n$(footer_msg)" 20 84 8 \
        "${RS_ITEMS[@]}" 3>&1 1>&2 2>&3) || return

    local dump="$set/immich-db.sql.gz" cfgdir="$set/config" ver want_n dbu dbn hdr
    ver=$(grep -m1 '^immich_version=' "$set/manifest" 2>/dev/null | cut -d= -f2)
    dbu=$(env_get DB_USERNAME "$cfgdir/.env"); dbu="${dbu:-postgres}"
    dbn=$(env_get DB_DATABASE_NAME "$cfgdir/.env"); dbn="${dbn:-immich}"

    clear
    banner "$(t 'KIỂM TRA TRƯỚC KHI KHÔI PHỤC' 'PRE-RESTORE CHECKS')"
    ensure_json_parser || { pause_return; return; }
    local ok=true need free dbdir="" cur_up cur_db db_bound="" pg_before=""
    local db_had_data=false lib_had_data=false db_anchor="" lib_anchor=""
    local db_need_bytes=0 lib_need_bytes=0 db_free_bytes=0 lib_free_bytes=0 db_fs="" lib_fs="" lib_size_raw=""
    cur_db=$(env_get DB_DATA_LOCATION "${APP_DIR}/.env"); [[ -z "$cur_db" || "$cur_db" == /* ]] || cur_db="${APP_DIR}/${cur_db#./}"
    cur_up=$(env_get UPLOAD_LOCATION "${APP_DIR}/.env");  [[ -z "$cur_up" || "$cur_up" == /* ]] || cur_up="${APP_DIR}/${cur_up#./}"

    if validate_restore_data_path db "$cur_db"; then
        dbdir="$VALID_PATH"; db_had_data="$RESTORE_PATH_HAS_DATA"
        restore_expected_mount_ok "$dbdir" || ok=false
        if [ "$db_had_data" = true ] && [ "$unfinished" = "$dbdir" ]; then
            db_had_data=false; unfinished_moves=true
            say_warn "$(t 'Database dở của lần khôi phục trước sẽ được đổi tên và giữ lại' 'The unfinished database of the previous restore will be renamed and kept'): $dbdir"
        elif [ "$db_had_data" = true ]; then say_ok "$(t 'Database hiện tại được nhận dạng an toàn' 'Existing database was positively identified'): $dbdir"
        else say_warn "$(t 'Đích database mới/trống — chế độ disaster recovery' 'Database target is new/empty — disaster-recovery mode'): $dbdir"; fi
    else
        ok=false
        # Cut off before PostgreSQL wrote PG_VERSION: the folder is ours, but it
        # does not look like a database, so the check above refuses it.
        if [ -n "$unfinished" ] && [ "$unfinished" = "${cur_db%/}" ] && [ -d "$unfinished" ] && ! db_dir_has_cluster "$unfinished"; then
            say_info "$(t 'Đây là phần dở của lần khôi phục trước. Đổi tên nó rồi chạy lại Khôi phục:' 'This was left by the previous restore. Rename it, then run Restore again:')"
            echo "  1) sudo mv -T '$unfinished' '$(restore_aside_name "$unfinished" "$(date +%Y%m%d-%H%M%S)")'"
        fi
    fi

    if [ "$ok" = true ] && [ "$db_had_data" != true ]; then
        disaster_recovery_runtime_ok || ok=false
    fi

    if [ "$ok" = true ]; then
        pg_before=$(svc_cid_all database immich_postgres)
        db_bound=$(database_bound_source 2>/dev/null) || db_bound=""
        if [ -z "$db_bound" ]; then
            say_bad "$(t 'Không xác định được bind mount PostgreSQL từ container hoặc docker compose config.' \
                         'Could not resolve the PostgreSQL bind mount from either the container or docker compose config.')"
            ok=false
        elif [ "$(realpath -m "$dbdir")" != "$db_bound" ]; then
            say_bad "$(t "DB_DATA_LOCATION không khớp bind mount PostgreSQL đã resolve.\n.env: $dbdir\nCompose/Docker: $db_bound" \
                         "DB_DATA_LOCATION does not match the resolved PostgreSQL bind mount.\n.env: $dbdir\nCompose/Docker: $db_bound")"
            ok=false
        else
            say_ok "$(t 'Đã đối chiếu database với bind mount PostgreSQL' 'Database path matches the PostgreSQL bind mount')"
        fi
    fi

    if validate_restore_data_path lib "$cur_up"; then
        cur_up="$VALID_PATH"; lib_had_data="$RESTORE_PATH_HAS_DATA"
        restore_expected_mount_ok "$cur_up" || ok=false
        if [ "$lib_had_data" = true ]; then say_ok "$(t 'Thư viện hiện tại được nhận dạng an toàn' 'Existing library was positively identified'): $cur_up"
        else say_warn "$(t 'Đích thư viện mới/trống — chế độ disaster recovery' 'Library target is new/empty — disaster-recovery mode'): $cur_up"; fi
    else ok=false; fi

    if [ "$ok" = true ] && { [ "$db_had_data" != true ] || [ "$lib_had_data" != true ]; }; then
        db_anchor=$(existing_parent "$(dirname "$dbdir")")
        lib_anchor=$(existing_parent "$(dirname "$cur_up")")
        echo ""
        say_warn "$(t 'Một hoặc cả hai đích restore đang trống/chưa tồn tại. Hãy kiểm tra đúng ổ đã được mount.' \
                      'One or both restore targets are empty/missing. Verify that the intended disks are mounted.')"
        echo "  DB : $dbdir  -> $(findmnt -no SOURCE,TARGET,FSTYPE -T "${db_anchor:-/}" 2>/dev/null || echo '?')"
        echo "  LIB: $cur_up -> $(findmnt -no SOURCE,TARGET,FSTYPE -T "${lib_anchor:-/}" 2>/dev/null || echo '?')"
        ask "$(t 'Đúng các filesystem đích ở trên và tiếp tục disaster recovery?' \
                   'Are the destination filesystems above correct, and continue disaster recovery?')" 11 78 || ok=false
    fi
    if gzip -t "$dump" 2>/dev/null; then say_ok "$(t 'File dump đọc được' 'Dump is readable')"
    else say_bad "$(t 'File dump HỎNG' 'Dump is CORRUPT')"; ok=false; fi
    hdr=$(gz_head "$dump" 4096)
    if grep -q "PostgreSQL database cluster dump" <<< "$hdr"; then say_ok "$(t 'Đúng định dạng pg_dumpall' 'Valid pg_dumpall format')"
    else say_bad "$(t 'Không phải bản dump pg_dumpall' 'Not a pg_dumpall dump')"; ok=false; fi
    if [ -f "$cfgdir/.env" ] && [ -f "$cfgdir/docker-compose.yml" ]; then
        say_ok "$(t 'Có cấu hình đi kèm (mật khẩu DB khớp)' 'Matching config present (DB password)')"
    else
        say_bad "$(t 'Thiếu cấu hình đi kèm' 'Config missing from the set')"; ok=false
    fi
    if [ -n "$dbdir" ]; then
        db_anchor=$(existing_parent "$(dirname "$dbdir")"); db_anchor="${db_anchor:-/}"
        db_need_bytes=$(( $(stat -c %s "$dump") * 12 + 2 * 1073741824 ))
        db_free_bytes=$(to_int "$(df -B1 --output=avail "$db_anchor" 2>/dev/null | tail -1 | tr -dc '0-9')")
        need=$(( (db_need_bytes + 1073741823) / 1073741824 )); free=$(( db_free_bytes / 1073741824 ))
        if [ "$db_free_bytes" -ge "$db_need_bytes" ]; then say_ok "$(t "Dung lượng database đủ (${free}GB, cần ~${need}GB)" "Enough database space (${free}GB, ~${need}GB needed)")"
        else say_bad "$(t "Không đủ chỗ cho database (${free}GB, cần ~${need}GB)" "Not enough space for the database (${free}GB, ~${need}GB needed)")"; ok=false; fi
        db_fs=$(findmnt -rn -o MAJ:MIN -T "$db_anchor" 2>/dev/null | tr -d '[:space:]')
    fi

    # A new/empty library needs room for the whole retained backup library.
    # Existing libraries are additive and may already contain most files, so a
    # full-size requirement would create false refusals; rsync remains the gate.
    if [ "$lib_had_data" != true ] && [ -d "${BACKUP_MOUNT}/library" ]; then
        lib_anchor=$(existing_parent "$(dirname "$cur_up")"); lib_anchor="${lib_anchor:-/}"
        lib_size_raw=$(du -sb "${BACKUP_MOUNT}/library" 2>/dev/null | awk '{print $1}') || lib_size_raw=""
        if ! [[ "$lib_size_raw" =~ ^[0-9]+$ ]]; then
            say_bad "$(t 'Không đo được dung lượng thư viện sao lưu — dừng để tránh làm đầy ổ đích.' \
                         'Could not measure the backup library size — stopped to avoid filling the destination disk.')"
            ok=false
            lib_size_raw=0
        fi
        lib_need_bytes=$lib_size_raw
        # 1 GiB safety margin for metadata/temp growth.
        lib_need_bytes=$(( lib_need_bytes + 1073741824 ))
        lib_free_bytes=$(to_int "$(df -B1 --output=avail "$lib_anchor" 2>/dev/null | tail -1 | tr -dc '0-9')")
        need=$(( (lib_need_bytes + 1073741823) / 1073741824 )); free=$(( lib_free_bytes / 1073741824 ))
        if [ "$lib_free_bytes" -ge "$lib_need_bytes" ]; then say_ok "$(t "Dung lượng thư viện đủ (${free}GB, cần ~${need}GB)" "Enough library space (${free}GB, ~${need}GB needed)")"
        else say_bad "$(t "Không đủ chỗ cho thư viện (${free}GB, cần ~${need}GB)" "Not enough space for the library (${free}GB, ~${need}GB needed)")"; ok=false; fi
        lib_fs=$(findmnt -rn -o MAJ:MIN -T "$lib_anchor" 2>/dev/null | tr -d '[:space:]')
    fi

    # If the new database and new library share one filesystem, each individual
    # check can pass while their combined writes still fill it. MAJ:MIN is used
    # as filesystem identity so mapper aliases/btrfs source spelling cannot make
    # the same mounted filesystem appear different. Failure to resolve identity
    # is fail-closed; silently skipping this guard could fill the system disk.
    if [ "$lib_need_bytes" -gt 0 ]; then
        if [ -z "$db_fs" ] || [ -z "$lib_fs" ]; then
            say_bad "$(t 'Không xác định được filesystem chứa database/thư viện — dừng vì không thể kiểm tra an toàn tổng dung lượng.' \
                         'Could not identify the database/library filesystem — stopped because combined free-space safety cannot be verified.')"
            ok=false
        elif [ "$db_fs" = "$lib_fs" ]; then
            free=$(to_int "$(df -B1 --output=avail "$db_anchor" 2>/dev/null | tail -1 | tr -dc '0-9')")
            if [ "$free" -lt $(( db_need_bytes + lib_need_bytes )) ]; then
                say_bad "$(t 'Database và thư viện cùng filesystem nhưng tổng dung lượng trống không đủ cho cả hai.' \
                             'Database and library share one filesystem, but its free space is insufficient for their combined restore.')"
                ok=false
            else
                say_ok "$(t 'Đã xác minh tổng dung lượng khi database và thư viện dùng chung filesystem.' \
                           'Combined free space verified for the shared database/library filesystem.')"
            fi
        fi
    fi
    local pin=true
    if [[ "$ver" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        say_ok "$(t "Sẽ chạy đúng phiên bản của bộ sao lưu: $ver" "Will run the set's own version: $ver")"
    else
        pin=false
        say_warn "$(t 'Bộ sao lưu không ghi rõ phiên bản — KHÔNG tải image, chỉ dùng image sẵn có' \
                      'The set has no exact version — images will NOT be pulled, only local ones used')"
    fi
    if [ "$ok" = true ]; then
        say "$(t 'Đếm ảnh/video trong bản dump...' 'Counting assets inside the dump...')"
        want_n=$(dump_asset_count "$dump")
        if [[ "$want_n" =~ ^[0-9]+$ ]]; then
            say_ok "$(t "Bản dump chứa $want_n ảnh/video — sẽ đối chiếu sau khi nạp" "The dump holds $want_n assets — checked after loading")"
        else
            say_warn "$(t 'Không đếm được số ảnh trong dump — bỏ qua bước đối chiếu' 'Could not count assets in the dump — the count check is skipped')"
        fi
    fi
    if [ "$ok" != true ]; then
        echo ""; say_bad "$(t 'Dừng — database hiện tại không bị đụng tới.' 'Stopped — the current database was not touched.')"
        pause_return; return
    fi
    pause_return

    local note=""
    [ "$unfinished_moves" = true ] && note=$(t "
• Database dở của lần khôi phục trước được đổi tên và giữ lại. Nó không
  phải database cũ: nếu lần này lỗi, KHÔNG có database cũ để quay lại." "
• The unfinished database of the previous restore is renamed and kept. It
  is not an old database: if this fails, there is NONE to return to.")
    confirm_danger "$(t "Sẽ khôi phục bộ sao lưu: $(basename "$set")

• Nếu database hiện tại tồn tại, nó được CHUYỂN sang thư mục dự phòng.
  Nếu đích đang trống, database mới được tạo cho disaster recovery.${note}
• .env/base Compose lấy từ bộ sao lưu để mật khẩu DB khớp; các override
  phần cứng hiện tại (COMPOSE_FILE) được giữ có chủ đích.
• Thư viện ảnh được đồng bộ THÊM từ bản sao lưu.

⚠️  Không phải điểm khôi phục chính xác tuyệt đối: ảnh thêm sau thời
điểm sao lưu vẫn nằm trên đĩa nhưng database không biết tới; ảnh đã
xoá trước đó có thể xuất hiện lại; và một ảnh bị xoá đúng trong lúc
sao lưu đang chạy có thể thiếu file." \
                        "About to restore backup set: $(basename "$set")

• If a current database exists, it is MOVED to a rollback folder.
  If the target is empty, a new database is created for disaster recovery.${note}
• .env/base Compose come from the set so the DB password matches; this
  host's current hardware overrides (COMPOSE_FILE) are intentionally kept.
• The library is ADDITIVELY synced from the backup.

⚠️  Not an exact point-in-time restore: photos added after the backup
stay on disk but unknown to the database; photos deleted earlier may
reappear; a photo deleted while the backup was running may lack its
file.")" "$(t 'khoiphuc' 'restore')" || return

    local ts rbdir port bind="" dbold pg
    ts=$(date +%Y%m%d-%H%M%S)
    rbdir="${STATE_DIR}/restore-rollback-${ts}"
    mkdir -p "$rbdir"
    port=$(get_current_port "$APP_DIR")
    port_is_loopback_only "$port" && bind="127.0.0.1:"
    cp -p "${APP_DIR}/.env" "${APP_DIR}/docker-compose.yml" "$rbdir/" || { say_bad "config snapshot"; pause_return; return; }
    [ -f "${APP_DIR}/${HWACCEL_FILE}" ] && cp -p "${APP_DIR}/${HWACCEL_FILE}" "$rbdir/"

    # Mounts can disappear between preflight and confirmation. Re-check at the
    # last possible moment before stopping services or creating directories.
    restore_expected_mount_ok "$dbdir" || { pause_return; return; }
    restore_expected_mount_ok "$cur_up" || { pause_return; return; }

    cd "$APP_DIR" || return
    say "$(t 'Dừng Immich...' 'Stopping Immich...')"
    if ! docker compose down >>"$LOG_FILE" 2>&1; then
        say_bad "$(t 'docker compose down thất bại — database chưa bị đụng tới' 'docker compose down failed — database was not touched')"
        pause_return; return
    fi
    if ! docker info >/dev/null 2>&1; then
        say_bad "$(t 'Không xác minh được Docker daemon sau khi dừng — từ chối tiếp tục' 'Could not verify the Docker daemon after stopping — refusing to continue')"
        pause_return; return
    fi
    # The exact pre-stop DB container must no longer be running. An empty
    # discovery result is not treated as proof; the successful `down` + daemon
    # check above and inspection of the known ID form the fail-closed proof.
    if [ -n "$pg_before" ] && docker inspect "$pg_before" >/dev/null 2>&1 \
       && [ "$(docker inspect -f '{{.State.Running}}' "$pg_before" 2>/dev/null)" = "true" ]; then
        say_bad "$(t 'Postgres vẫn chạy — dừng khôi phục' 'Postgres is still running — aborting restore')"
        pause_return; return
    fi

    dbold=""
    [ "$db_had_data" = true ] && dbold="${dbdir}.rollback-${ts}"
    # Restore onto a new disk: re-check the destination before the first write so
    # a concurrent file cannot be overwritten. Nothing of ours is there yet, so
    # the marker (if any) stays exactly as it was.
    if [ "$db_had_data" != true ] && [ "$unfinished_moves" != true ] && [ -e "$dbdir" ] && [ -n "$(ls -A "$dbdir")" ]; then
        say_bad "$(t 'Đích database không còn trống. Dừng trước khi ghi dữ liệu, Immich đang dừng' 'Database target is no longer empty. Stopped before writing data, Immich is stopped')"
        pause_return; return 1
    fi
    if ! restore_mark "$dbdir" "$dbold" "$rbdir"; then
        if [ "$db_had_data" = true ]; then
            say_bad "$(t 'Không ghi được dấu phục hồi. Chưa thay đổi gì, khởi động lại Immich' 'Could not write the recovery marker. Nothing changed, starting Immich again')"
            docker compose up -d >>"$LOG_FILE" 2>&1
            verify_immich "$APP_DIR" "$port"
        else
            # No verified database here: starting would create an empty one.
            say_bad "$(t 'Không ghi được dấu phục hồi (ổ đầy?). Chưa thay đổi gì, Immich đang dừng' 'Could not write the recovery marker (disk full?). Nothing changed, Immich is stopped')"
        fi
        pause_return; return 1
    fi
    if [ "$db_had_data" = true ]; then
        if ! { mv -T "$dbdir" "$dbold" && db_dir_has_cluster "$dbold" && [ ! -e "$dbdir" ]; }; then
            say_bad "$(t 'Không chuyển được database cũ, đang trả lại như trước' 'Could not move the old database, putting things back')"
            restore_undo_move "$dbdir" "$dbold" "$rbdir" "$port"
            pause_return; return 1
        fi
        if ! mkdir -p "$dbdir" \
           || ! chown --reference="$dbold" "$dbdir" \
           || ! chmod --reference="$dbold" "$dbdir"; then
            say_bad "$(t 'Không tạo được thư mục database mới với quyền sở hữu cũ, đang trả lại như trước' \
                         'Could not create the new database directory with the original ownership, putting things back')"
            restore_undo_move "$dbdir" "$dbold" "$rbdir" "$port"
            pause_return; return 1
        fi
        say_ok "$(t 'Database cũ giữ tại' 'Old database kept at'): $dbold"
    else
        if [ "$unfinished_moves" = true ]; then
            local aside; aside=$(restore_aside_name "$dbdir" "$ts")
            if ! { mv -T "$dbdir" "$aside" && [ -e "$aside" ] && [ ! -e "$dbdir" ]; }; then
                say_bad "$(t 'Không đổi tên được database dở. Immich đang dừng, chưa nạp gì' 'Could not rename the unfinished database. Immich is stopped, nothing was loaded')"
                pause_return; return 1
            fi
            say_info "$(t 'Database dở của lần trước được giữ tại' 'The previous unfinished database is kept at'): $aside"
        fi
        mkdir -p "$dbdir" || { say_bad "mkdir $dbdir"; pause_return; return 1; }
        chmod 700 "$dbdir" || say_warn "chmod 700 $dbdir"
        say_ok "$(t 'Đã tạo đích database mới cho disaster recovery' 'Created a new database target for disaster recovery'): $dbdir"
    fi

    local restore_ok=true
    # The set's config, keeping this host's data paths, COMPOSE_FILE and port.
    { cp -p "$cfgdir/.env" "${APP_DIR}/.env" && cp -p "$cfgdir/docker-compose.yml" "${APP_DIR}/docker-compose.yml"; } || restore_ok=false
    env_set UPLOAD_LOCATION "$cur_up" "${APP_DIR}/.env" || restore_ok=false
    env_set DB_DATA_LOCATION "$dbdir" "${APP_DIR}/.env" || restore_ok=false
    if grep -q '^COMPOSE_FILE=' "$rbdir/.env"; then env_copy_raw COMPOSE_FILE "$rbdir/.env" "${APP_DIR}/.env" || restore_ok=false
    else sed -i '/^COMPOSE_FILE=/d' "${APP_DIR}/.env"; fi
    if [ "$pin" = true ]; then env_set IMMICH_VERSION "$ver" "${APP_DIR}/.env" || restore_ok=false; fi
    apply_port_binding "${APP_DIR}/docker-compose.yml" "$port" "$bind" \
        || say_warn "$(t 'Không áp được cổng hiện tại vào compose của bộ sao lưu — dùng cổng trong bộ sao lưu' \
                         'Could not apply the current port to the set compose — using the set port')"
    chmod 600 "${APP_DIR}/.env"

    # The restored Compose graph may differ from the pre-restore one. Resolve it
    # again before creating any container and prove PostgreSQL will still bind
    # the exact database directory that was validated above.
    if [ "$restore_ok" = true ]; then
        local restored_bound
        restored_bound=$(database_bound_source 2>/dev/null) || restored_bound=""
        if [ -z "$restored_bound" ] || [ "$restored_bound" != "$(realpath -m "$dbdir")" ]; then
            say_bad "$(t 'Compose của bộ sao lưu trỏ PostgreSQL sang đường dẫn khác — dừng trước khi tạo container.' \
                         'The restored Compose graph points PostgreSQL at a different path — stopping before container creation.')"
            restore_ok=false
        fi
    fi

    if [ "$restore_ok" = true ] && [ -d "${BACKUP_MOUNT}/library" ]; then
        mkdir -p "$cur_up" || restore_ok=false
        if [ "$restore_ok" = true ]; then
            say "$(t 'Đồng bộ thư viện...' 'Syncing library...')"
            rsync -a --info=progress2 "${BACKUP_MOUNT}/library/" "${cur_up}/" || restore_ok=false
        fi
    fi
    # Pull ONLY a pinned version: a newer "release" image would immediately
    # migrate the old database and remove any way back.
    if [ "$restore_ok" = true ] && [ "$pin" = true ]; then pull_guarded "$APP_DIR" || restore_ok=false; fi
    if [ "$restore_ok" = true ]; then
        docker compose create || restore_ok=false
        [ "$restore_ok" = true ] && firewall_sync_after_compose || true
    fi
    pg=$(svc_cid_all database immich_postgres)
    if [ -z "$pg" ]; then restore_ok=false
    elif [ "$restore_ok" = true ]; then docker start "$pg" >/dev/null 2>&1 || restore_ok=false; fi

    local k ready=false
    if [ "$restore_ok" = true ]; then
        for k in $(seq 1 30); do
            docker exec "$pg" pg_isready -U "$dbu" >/dev/null 2>&1 && { ready=true; break; }
            sleep 2
        done
        [ "$ready" = true ] || restore_ok=false
    fi

    local rlog="$WORK_DIR/restore-psql.log" unexpected got_n
    local -a st=()
    if [ "$restore_ok" = true ]; then
        say "$(t 'Nạp database...' 'Loading database...')"
        gunzip < "$dump" \
          | sed "s/SELECT pg_catalog.set_config('search_path', '', false);/SELECT pg_catalog.set_config('search_path', 'public, pg_catalog', true);/g" \
          | docker exec -i "$pg" psql -X --username="$dbu" --dbname=postgres > "$rlog" 2>&1
        st=("${PIPESTATUS[@]}")
        cat "$rlog" >> "$LOG_FILE"
        # EVERY stage must succeed: an I/O error in gunzip mid-stream could
        # otherwise end in a psql exit 0 with half a database.
        if [ "${st[0]}" -ne 0 ] || [ "${st[1]}" -ne 0 ] || [ "${st[2]}" -ne 0 ]; then
            say_bad "$(t "Nạp dữ liệu lỗi (gunzip=${st[0]} sed=${st[1]} psql=${st[2]})" "Load failed (gunzip=${st[0]} sed=${st[1]} psql=${st[2]})")"
            restore_ok=false
        fi
    fi
    if [ "$restore_ok" = true ] && [[ "${want_n:-}" =~ ^[0-9]+$ ]]; then
        got_n=$(asset_count "$pg" "$dbu" "$dbn")
        if [ "$got_n" = "$want_n" ]; then
            say_ok "$(t "Số ảnh/video khớp bản dump: $got_n" "Asset count matches the dump: $got_n")"
        else
            say_bad "$(t "Số ảnh/video KHÔNG khớp: dump $want_n, sau nạp ${got_n:-?}" "Asset count MISMATCH: dump $want_n, restored ${got_n:-?}")"
            restore_ok=false
        fi
    fi
    if [ "$restore_ok" = true ]; then
        unexpected=$(restore_unexpected_errors "$rlog")
        if [ -n "$unexpected" ]; then
            say_warn "$(t 'Có lỗi SQL ngoài các lỗi vô hại đã biết:' 'SQL errors beyond the known-harmless ones:')"
            printf '%s\n' "$unexpected" | head -10 | sed 's/^/    /'
            ask "$(t 'Số ảnh đã khớp nhưng có lỗi SQL bất thường (xem màn hình).
Vẫn giữ bản khôi phục? (No = quay về trạng thái cũ)' \
                      'Asset count matches but unusual SQL errors appeared (see screen).
Keep the restored database? (No = roll back)')" 12 76 || restore_ok=false
        fi
    fi
    if [ "$restore_ok" = true ]; then
        docker compose up -d
        firewall_sync_after_compose || true
        verify_immich "$APP_DIR" "$port" || restore_ok=false
    fi

    if [ "$restore_ok" = true ]; then
        restore_unmark || say_warn "$(t 'Khôi phục xong nhưng không xoá được dấu phục hồi (ổ đầy?). Dọn ổ, rồi vào Sửa lỗi và chọn Giữ database hiện tại' 'Restore finished but the recovery marker could not be cleared (disk full?). Free some space, then open Repair and choose Keep the current database')"
        restore_end_update
        if [ -n "$dbold" ]; then
            msg "$(t "✅ KHÔI PHỤC THÀNH CÔNG (đã xác minh)

Đăng nhập bằng tài khoản CŨ tại $(best_immich_url "$port")
Database trước khi khôi phục vẫn giữ tại:
$dbold" \
                    "✅ RESTORE VERIFIED

Log in with your OLD account at $(best_immich_url "$port")
The pre-restore database is still kept at:
$dbold")" 19 76
            if ask "$(t 'Mọi thứ ổn? Xoá bản database dự phòng để giải phóng chỗ?' 'Everything fine? Delete the rollback database to free space?')" 10 72; then
                if validate_data_path db "$dbold" >/dev/null 2>&1; then
                    rm -rf -- "$dbold" "$rbdir" && say_ok "$(t 'Đã xoá bản dự phòng' 'Rollback copy deleted')"
                fi
            fi
        else
            msg "$(t "✅ DISASTER RECOVERY THÀNH CÔNG (đã xác minh)

Dữ liệu đã được khôi phục vào đích mới tại $(best_immich_url "$port")." \
                    "✅ DISASTER RECOVERY VERIFIED

Data was restored to the new target at $(best_immich_url "$port").")" 16 76
            rm -rf -- "$rbdir" 2>/dev/null || true
        fi
        pause_return; return
    fi
    say_bad "$(t 'KHÔI PHỤC THẤT BẠI' 'RESTORE FAILED')"
    restore_rollback "$dbdir" "$dbold" "$rbdir" "$ts" "$port"
    pause_return
}

module_backup() {
    [ -f "${APP_DIR}/.env" ] || { msg "$(t 'Chưa cài Immich' 'Immich is not installed')" 8 62; return; }
    local c
    c=$(whiptail --backtitle "$BACKTITLE" --title "$(t 'SAO LƯU' 'BACKUP')" \
        --menu "$(t 'Database + thư viện ảnh + cấu hình, theo từng bộ cùng thời điểm.' \
                    'Database + library + config, as sets taken at the same moment.')\n\n$(footer_msg)" 18 78 5 \
        "1" "⚙️  $(t 'Thiết lập sao lưu hằng ngày' 'Set up daily backup')" \
        "2" "▶️  $(t 'Chạy sao lưu ngay' 'Run a backup now')" \
        "3" "📋 $(t 'Trạng thái & nhật ký' 'Status & log')" \
        "4" "♻️  $(t 'Khôi phục từ một bộ sao lưu' 'Restore from a backup set')" \
        "5" "🩺 $(t 'Kiểm tra, khôi phục thử, bản rút khỏi máy' 'Check, restore test, offline copy')" 3>&1 1>&2 2>&3) || return
    case "$c" in
        1) if run_locked backup_setup_core; then
               echo ""
               ask "$(t 'Chạy thử một lần ngay bây giờ?' 'Run a test backup now?')" 9 62 && backup_run_now
               pause_return
           fi ;;
        2) clear; backup_run_now; pause_return ;;
        3) clear
           banner "$(t 'TRẠNG THÁI SAO LƯU' 'BACKUP STATUS')"
           systemctl list-timers izz-immich-backup.timer --no-pager 2>/dev/null
           echo "timer: enabled=$(systemctl is-enabled izz-immich-backup.timer 2>/dev/null) active=$(systemctl is-active izz-immich-backup.timer 2>/dev/null)"
           echo ""
           echo "systemd Result: $(systemctl show -p Result --value izz-immich-backup.service 2>/dev/null || echo '?')"
           echo ""
           local bu; bu=$(state_get BACKUP_UUID)
           if [ -n "$bu" ] && [ "$(findmnt -no UUID "$BACKUP_MOUNT" 2>/dev/null)" = "$bu" ]; then
               echo "$(t 'Kết quả lần chạy gần nhất:' 'Last run result:')"
               if [ "$(backup_status_get uuid)" = "$bu" ] || [ -z "$(backup_status_get uuid)" ]; then
                   sed 's/^/  /' "${BACKUP_MOUNT}/.izz-last-status" 2>/dev/null || say_info "$(t 'Chưa có' 'None yet')"
               else
                   say_warn "$(t 'File trạng thái không thuộc UUID đã cấu hình — bỏ qua' 'Status file does not belong to the configured UUID — ignored')"
               fi
               echo ""; df -h "$BACKUP_MOUNT"; echo ""; tail -20 "${BACKUP_MOUNT}/backup.log" 2>/dev/null
           else
               say_warn "$(t 'Ổ sao lưu đã cấu hình KHÔNG đang được mount đúng UUID — không đọc status/log ở mountpoint này.' \
                              'The configured backup disk is NOT mounted with the expected UUID — status/log at this mountpoint will not be read.')"
           fi
           pause_return ;;
        4) run_locked restore_run ;;
        5) module_backup_care ;;
    esac
}

# =============================================================================
#  MODULE: DISK CLEANUP
#
#  safe_purge is only ever called with the fixed, curated package list in
#  module_cleanup (an allowlist). PROTECTED_RE is a SECOND layer that catches
#  apt dragging in essential packages as dependencies; the apt simulation is
#  the third.
# =============================================================================
PROTECTED_RE='docker|containerd|tailscale|^systemd|coreutils|^bash$|^sudo$|nvidia|gdm3|gnome-shell|nautilus|gnome-terminal|gnome-control-center|gnome-session|ubuntu-desktop|network-manager$|^apt$|^dpkg$|linux-image|linux-generic|grub|openssh'

real_user_home() { getent passwd "${SUDO_USER:-root}" 2>/dev/null | cut -d: -f6; }

cleanup_report() {
    clear
    banner "$(t 'RÀ SOÁT DUNG LƯỢNG (chỉ đọc)' 'DISK AUDIT (read-only)')"
    echo "$(t 'Các filesystem chứa dữ liệu Immich:' 'Filesystems holding Immich data:')"
    local p
    local -a dpaths=(); mapfile -t dpaths < <(data_paths 2>/dev/null)
    for p in "$APP_DIR" ${dpaths[@]+"${dpaths[@]}"}; do [ -e "$p" ] && df -h "$p" | tail -1; done | sort -u
    echo ""
    hr; echo " $(t 'Thư mục lớn nhất' 'Largest directories')"; hr
    du -xh --max-depth=1 / 2>/dev/null | sort -rh | head -12
    echo ""
    hr; echo " Docker"; hr
    docker system df 2>/dev/null || say_info "$(t 'Docker không chạy' 'Docker not running')"
    echo ""
    hr; echo " $(t 'Nhật ký hệ thống' 'System logs')"; hr
    journalctl --disk-usage 2>/dev/null
    [ -f /etc/systemd/journald.conf.d/size-limit.conf ] \
        && say_ok "$(t 'Đã giới hạn' 'Limited'): $(grep SystemMaxUse /etc/systemd/journald.conf.d/size-limit.conf)" \
        || say_warn "$(t 'CHƯA giới hạn — log sẽ phình dần' 'NOT limited — logs grow without bound')"
    echo ""
    local h; h=$(real_user_home)
    hr; echo " $(t 'Thư mục tạm' 'Temporary folders')"; hr
    for p in /tmp /var/tmp "${h}/.cache"; do
        [ -d "$p" ] && printf "  %-46s %s\n" "$p" "$(du -sh "$p" 2>/dev/null | cut -f1)"
    done
    echo ""
    hr; echo " 🔴 $(t 'DỮ LIỆU THẬT — KHÔNG XOÁ' 'REAL DATA — DO NOT DELETE')"; hr
    for p in ${dpaths[@]+"${dpaths[@]}"} /opt/beszel /opt/dockhand; do
        [ -d "$p" ] && printf "  🔴 %-40s %s\n" "$p" "$(du -sh "$p" 2>/dev/null | cut -f1)"
    done
    pause_return
}

safe_purge() {
    local pkg_list="$1" installed="" p sim simrc cnt danger c
    local -a removed=() failed_pk=()
    for p in $pkg_list; do pkg_installed "$p" && installed="$installed $p"; done
    installed=$(echo "$installed" | xargs)
    [ -z "$installed" ] && { say_info "$(t 'chưa cài — bỏ qua' 'not installed — skipping')"; return 0; }

    apt_wait || return 1
    # The simulation must SUCCEED: a failed simulation yields an empty list,
    # which used to read as "nothing dangerous would be removed".
    # shellcheck disable=SC2086  # word splitting intended: several packages
    sim=$(apt-get -s purge $installed 2>&1); simrc=$?
    if [ "$simrc" -ne 0 ]; then
        say_bad "$(t "Mô phỏng apt thất bại (mã $simrc) — không gỡ gì" "apt simulation failed (code $simrc) — nothing removed")"
        return 1
    fi
    sim=$(grep -E "^Remv " <<< "$sim" | awk '{print $2}') || sim=""
    cnt=$(printf '%s\n' "$sim" | count_matches .)
    echo "   $(t 'apt sẽ gỡ' 'apt would remove') $cnt $(t 'gói' 'packages'):"
    printf '%s\n' "$sim" | head -15 | sed 's/^/      /'
    [ "$cnt" -gt 15 ] && echo "      ... +$((cnt - 15))"
    danger=$(printf '%s\n' "$sim" | grep -E "$PROTECTED_RE" || true)
    if [ -n "$danger" ]; then
        say_bad "$(t 'NGUY HIỂM — kéo theo gói được bảo vệ:' 'DANGEROUS — would remove protected packages:')"
        printf '%s\n' "$danger" | sed 's/^/      ⛔ /'
        say_bad "$(t 'BỎ QUA mục này' 'SKIPPING this item')"
        return 1
    fi
    [ "$cnt" -gt 50 ] && say_warn "$(t "Số lượng bất thường ($cnt gói)" "Unusual count ($cnt packages)")"

    read -rp "   $(t 'Xác nhận gỡ? (y/N): ' 'Confirm removal? (y/N): ')" c < /dev/tty
    [[ "$c" =~ ^[Yy]$ ]] || return 0
    # shellcheck disable=SC2086
    apt_get purge -y $installed 2>&1 | tee -a "$LOG_FILE" | tail -3
    local purge_rc=${PIPESTATUS[0]}
    # Log ONLY what is really gone, and report partial results honestly.
    for p in $installed; do
        if pkg_installed "$p"; then failed_pk+=("$p"); else removed+=("$p"); fi
    done
    if [ ${#removed[@]} -gt 0 ]; then
        mkdir -p /var/log/izz-cleanup
        printf '%s\n' "${removed[@]}" >> "/var/log/izz-cleanup/removed-$(date +%Y%m%d-%H%M%S).txt"
        say_ok "$(t 'Đã gỡ' 'Removed'): ${removed[*]}"
    fi
    if [ ${#failed_pk[@]} -gt 0 ]; then say_bad "$(t 'Gỡ thất bại' 'Removal failed'): ${failed_pk[*]}"; return 1; fi
    if [ "$purge_rc" -ne 0 ]; then
        say_bad "$(t "apt purge trả mã lỗi $purge_rc dù các gói đích có thể đã biến mất — hãy chạy apt/dpkg kiểm tra." \
                     "apt purge returned code $purge_rc even though target packages may be gone — inspect apt/dpkg state.")"
        return "$purge_rc"
    fi
    return 0
}

module_cleanup() {
    local c
    c=$(whiptail --backtitle "$BACKTITLE" --title "$(t 'DỌN DẸP' 'CLEANUP')" \
        --menu "$(t 'Mặc định là RÀ SOÁT — chỉ xem, không xoá gì.' 'The default is AUDIT — read-only.')\n\n$(footer_msg)" 18 78 4 \
        "1" "👁  $(t 'Rà soát dung lượng (chỉ đọc)' 'Audit disk usage (read-only)')" \
        "2" "🧹 $(t 'Dọn an toàn: cache Docker, apt, log' 'Safe clean: Docker cache, apt, logs')" \
        "3" "📦 $(t 'Gỡ dịch vụ không dùng (có giải thích)' 'Remove unused services (explained)')" \
        "4" "↩️  $(t 'Cài lại gói đã gỡ' 'Reinstall removed packages')" 3>&1 1>&2 2>&3) || return

    case "$c" in
      1) cleanup_report ;;
      2) clear
         banner "$(t 'DỌN AN TOÀN' 'SAFE CLEAN')"
         if ask "$(t 'Dọn cache build Docker, image lơ lửng (không tên), cache apt và giới hạn log 500MB?' \
                     'Clean Docker build cache, dangling (untagged) images, apt cache and cap logs at 500MB?')" 10 76; then
            docker builder prune -af 2>&1 | tail -2
            docker image prune -f 2>&1 | tail -2
            if [ "$PLATFORM_CAN_MUTATE" = true ]; then apt_get clean || say_warn "apt clean failed"; fi
            mkdir -p /etc/systemd/journald.conf.d
            printf '[Journal]\nSystemMaxUse=500M\n' > /etc/systemd/journald.conf.d/size-limit.conf
            chmod 644 /etc/systemd/journald.conf.d/size-limit.conf
            systemctl restart systemd-journald
            journalctl --vacuum-size=500M >/dev/null 2>&1
            say_ok "$(t 'Đã dọn' 'Cleaned')"
         fi
         echo ""
         say_warn "$(t 'Lệnh tiếp theo áp dụng cho TOÀN BỘ Docker trên máy, không riêng Immich: nó xoá mọi
   image không có container nào dùng — kể cả image của ứng dụng khác và image
   Immich cũ dùng để quay lui sau nâng cấp.' \
                       'The next command applies to ALL of Docker on this machine, not just Immich: it
   deletes every image not used by a container — including other apps and old
   Immich images kept for rolling back an upgrade.')"
         if ask "$(t 'Xoá MỌI image Docker không dùng trên máy?' 'Delete ALL unused Docker images on this machine?')" 9 66; then
            docker image prune -a -f 2>&1 | tail -3
         fi
         echo ""; df -h /
         pause_return ;;
      3) clear
         banner "$(t 'GỠ DỊCH VỤ KHÔNG DÙNG' 'REMOVE UNUSED SERVICES')"
         say_info "$(t 'Chỉ các gói trong danh sách cố định; mỗi mục được MÔ PHỎNG trước.' \
                       'Only packages from a fixed list; every item is SIMULATED first.')"
         local grp pk why a s
         for grp in \
            "cups-browsed cups|$(t 'In ấn — máy chủ không nối máy in' 'Printing — a server has no printer')" \
            "modemmanager|$(t 'Modem 3G/4G — không dùng' '3G/4G modem — unused')" \
            "avahi-daemon|$(t 'mDNS — không cần dò thiết bị LAN' 'mDNS — no LAN discovery needed')" \
            "gnome-power-manager|$(t 'Thống kê pin — máy bàn không có pin' 'Battery stats — desktops have no battery')" \
         ; do
            pk="${grp%%|*}"; why="${grp#*|}"
            echo ""; hr; echo " $pk"; echo " $why"; hr
            read -rp "   $(t 'Xử lý mục này? (y/N): ' 'Handle this item? (y/N): ')" a < /dev/tty
            [[ "$a" =~ ^[Yy]$ ]] && safe_purge "$pk"
         done
         echo ""
         for s in docker ssh tailscaled; do
            if systemctl is-active --quiet "$s"; then say_ok "$s"; else say_warn "$s $(t 'không chạy' 'not running')"; fi
         done
         pause_return ;;
      4) clear
         local files latest
         files=$(ls -1t /var/log/izz-cleanup/ 2>/dev/null | head -10)
         [ -z "$files" ] && { msg "$(t 'Chưa gỡ gói nào' 'No packages removed yet')" 8 62; return; }
         printf '%s\n' "$files" | nl
         latest=$(printf '%s\n' "$files" | head -1)
         if ask "$(t "Cài lại các gói trong: $latest ?" "Reinstall packages from: $latest ?")" 10 70; then
            local -a pk_arr=()
            mapfile -t pk_arr < "/var/log/izz-cleanup/$latest"
            if apt_install "${pk_arr[@]}"; then say_ok "$(t 'Đã cài lại' 'Reinstalled')"; fi
         fi
         pause_return ;;
    esac
}

# =============================================================================
#  MODULE: REMOTE ACCESS (Tailscale serve)
# =============================================================================
ts_require() {
    [ "$TS_OK" = true ] && return 0
    msg "$(t "TAILSCALE CHƯA SẴN SÀNG

Cài và đăng nhập Tailscale trước:
  curl -fsSL https://tailscale.com/install.sh | sh
  sudo tailscale up

Rồi bật MagicDNS + HTTPS Certificates tại:
  https://login.tailscale.com/admin/dns" \
                "TAILSCALE NOT READY

Install and sign in to Tailscale first:
  curl -fsSL https://tailscale.com/install.sh | sh
  sudo tailscale up

Then enable MagicDNS + HTTPS Certificates at:
  https://login.tailscale.com/admin/dns")" 17 76
    return 1
}

module_remote() {
    ts_require || return
    # HTTPS certificates are issued for the MagicDNS name only; a URL built
    # from the 100.x IP would always show a certificate error.
    if [ -z "$TS_HOST" ]; then
        msg "$(t "Chưa lấy được tên máy trong tailnet (MagicDNS).

Không thể tạo đường dẫn HTTPS hợp lệ — chứng chỉ chỉ cấp cho tên máy.
Bật MagicDNS + HTTPS Certificates tại:
  https://login.tailscale.com/admin/dns" \
                 "Could not obtain the tailnet hostname (MagicDNS).

A valid HTTPS URL is impossible — certificates are issued for names only.
Enable MagicDNS + HTTPS Certificates at:
  https://login.tailscale.com/admin/dns")" 14 76
        return
    fi
    local host="$TS_HOST" c
    c=$(whiptail --backtitle "$BACKTITLE" --title "$(t 'TRUY CẬP TỪ XA' 'REMOTE ACCESS')" \
        --menu "$(t "Tên máy trong tailnet: $host" "Tailnet hostname: $host")\n\n$(footer_msg)" 19 80 5 \
        "1" "📋 $(t 'Xem các dịch vụ đã mở' 'List published services')" \
        "2" "➕ $(t 'Mở một dịch vụ qua cổng HTTPS riêng' 'Publish a service on its own HTTPS port')" \
        "3" "🧪 $(t 'Thử truy cập tất cả' 'Test all endpoints')" \
        "4" "🌐 $(t 'Mở Immich ở đường dẫn gốc (khuyến nghị)' 'Publish Immich at the root path (recommended)')" \
        "5" "➖ $(t 'Gỡ một dịch vụ' 'Unpublish a service')" 3>&1 1>&2 2>&3) || return
    case "$c" in
      1) clear; banner "$(t 'DỊCH VỤ ĐÃ MỞ' 'PUBLISHED SERVICES')"
         quick 10 tailscale serve status 2>/dev/null || say_info "$(t 'Chưa có' 'None')"
         pause_return ;;
      2) local svc hp code
         svc=$(whiptail --backtitle "$BACKTITLE" --inputbox "$(t 'Cổng dịch vụ trên máy (ví dụ 8888):' 'Local service port (e.g. 8888):')" 10 70 "" 3>&1 1>&2 2>&3) || return
         hp=$(whiptail --backtitle "$BACKTITLE" --inputbox \
            "$(t 'Cổng HTTPS công khai (ví dụ 8443).
⚠️  KHÔNG được trùng cổng dịch vụ.' 'Public HTTPS port (e.g. 8443).
⚠️  Must NOT equal the service port.')" 11 76 "" 3>&1 1>&2 2>&3) || return
         clear
         for code in "$svc" "$hp"; do
            if ! [[ "$code" =~ ^[0-9]+$ ]] || [ "$code" -lt 1 ] || [ "$code" -gt 65535 ]; then
                msg "$(t 'Cổng không hợp lệ (1–65535)' 'Invalid port (1–65535)'): $code" 8 60; return
            fi
         done
         [ "$svc" = "$hp" ] && { msg "$(t 'Hai cổng trùng nhau — không hợp lệ' 'The two ports are identical — invalid')" 9 68; return; }
         local existing; existing=$(serve_https_target "$hp") || { msg "$(t 'Không rõ Tailscale đang mở những gì, vì nó không trả lời. Chưa thay đổi gì.' 'It is not known what Tailscale publishes: it does not answer. Nothing was changed.')" 9 72; return; }
         if [ -n "$existing" ] && [ "$existing" != "http://127.0.0.1:${svc}" ] && [ "$existing" != "http://localhost:${svc}" ]; then
             msg "$(t "HTTPS :$hp đang thuộc dịch vụ khác: $existing\nizz-immich sẽ không ghi đè." \
                       "HTTPS :$hp already belongs to another service: $existing\nizz-immich will not overwrite it.")" 10 74
             return
         fi
         http_status "http://127.0.0.1:${svc}" 5 >/dev/null \
            || { msg "$(t "Cổng $svc không phản hồi — dịch vụ chưa chạy?" "Port $svc does not answer — is the service running?")" 9 70; return; }
         tailscale serve --bg --https="$hp" "$svc" || { msg "$(t 'Thất bại — đã bật HTTPS Certificates chưa?' 'Failed — is HTTPS Certificates enabled?')" 10 74; return; }
         sleep 2
         open_url "https://${host}:${hp}" "$(t 'Dịch vụ' 'Service') :$svc"
         pause_return ;;
      3) clear; banner "$(t 'THỬ TRUY CẬP' 'ENDPOINT TEST')"
         local base
         while read -r base; do
            [ -z "$base" ] && continue
            if code=$(http_status "$base" 8); then
                case "$code" in
                    2*|3*|401|403) printf "  ✅ %s %s\n" "$code" "$base" ;;
                    502|503|504)   printf "  ❌ %s %s  ← %s\n" "$code" "$base" "$(t 'dịch vụ đích không chạy' 'target service is down')" ;;
                    *)             printf "  ⚠️  %s %s\n" "$code" "$base" ;;
                esac
            else
                printf "  ❌ ---  %s  ← %s\n" "$base" "$(t 'không kết nối được' 'no connection')"
            fi
         done < <(quick 10 tailscale serve status 2>/dev/null | grep -oE "https://[^ ]+" | sort -u)
         echo ""
         say_info "$(t 'Mã HTTP chưa chắc trang hiển thị đúng — hãy mở thử trên trình duyệt.' \
                       'An HTTP code does not prove the page renders — open it in a browser.')"
         pause_return ;;
      4) clear
         local port root_target; port=$(get_current_port "$APP_DIR"); root_target=$(serve_root_target) || { msg "$(t 'Không rõ Tailscale đang mở những gì, vì nó không trả lời. Chưa thay đổi gì.' 'It is not known what Tailscale publishes: it does not answer. Nothing was changed.')" 9 72; return; }
         if [ -n "$root_target" ] && [ "$root_target" != "http://127.0.0.1:${port}" ]; then
             msg "$(t "Đường dẫn gốc :443 đang thuộc DỊCH VỤ KHÁC:\n  $root_target\n\nizz-immich sẽ không ghi đè. Hãy gỡ/chuyển mapping đó trước." \
                       "Root :443 already belongs to ANOTHER service:\n  $root_target\n\nizz-immich will not overwrite it. Remove/move that mapping first.")" 13 76
             return
         fi
         tailscale serve --bg "$port" || { msg "$(t 'Thất bại — kiểm tra MagicDNS + HTTPS Certificates' 'Failed — check MagicDNS + HTTPS Certificates')" 10 74; return; }
         sleep 2
         if immich_http_ok "https://${host}" 15; then say_ok "$(t 'Immich trả lời qua HTTPS' 'Immich answers over HTTPS')"
         else say_warn "$(t 'Chưa xác minh được Immich qua HTTPS (lần đầu có thể mất 30 giây để cấp chứng chỉ)' 'Immich over HTTPS not verified yet (the first certificate can take 30s)')"; fi
         open_url "https://${host}" "Immich"
         pause_return ;;
      5) local tgt
         tgt=$(whiptail --backtitle "$BACKTITLE" --inputbox "$(t 'Cổng HTTPS cần gỡ (ví dụ 8443):' 'HTTPS port to unpublish (e.g. 8443):')" 10 70 "" 3>&1 1>&2 2>&3) || return
         [[ "$tgt" =~ ^[0-9]+$ ]] || return
         tailscale serve --https="$tgt" off && say_ok "$(t 'Đã gỡ' 'Unpublished') :$tgt"
         pause_return ;;
    esac
}

# =============================================================================
#  MODULE: NETWORK SECURITY — handled as a TRANSACTION
#
#  "Tailscale-only" changes three things at once: the UFW ruleset, Immich's
#  bind address and the Tailscale Serve configuration. All three are
#  snapshotted first, and the rollback — whether triggered by the dead-man
#  timer, by the user, by a failure or by a signal — restores all three.
#  Merely disabling UFW is NOT a rollback: it would leave Immich bound to
#  loopback and discard any firewall rules the machine had before.
# =============================================================================
FW_SNAP="${STATE_DIR}/fw-snapshot"

# ---- Where is the administrator connected from? ------------------------------
# Prints an address, "local" or "unknown". "local" needs proof (a console, or a
# desktop seat of this machine); everything unproven is "unknown", because a
# wrong "local" lets a LAN session lock itself out. The proof is the chain of
# parent processes, which survives sudo, plus the kernel's socket table. The
# environment is never believed on its own: sudo strips it, tmux keeps an old one.
PROC_DIR="/proc"             # a variable only so that the tests can describe a machine

proc_field() { awk -v k="$2:" '$1 == k { sub(/^[^:]*:[[:space:]]*/, ""); print; exit }' "$PROC_DIR/$1/status" 2>/dev/null; }
proc_tty()   { ps -o tty= -p "$1" 2>/dev/null | tr -d ' '; }
# "[::ffff:192.168.1.5]:22" -> 192.168.1.5     "[fe80::9]%eth0:22" -> fe80::9
addr_only() {
    local a="${1%:*}"
    a="${a%%\%*}"; a="${a#[}"; a="${a%]}"; printf '%s' "${a#::ffff:}"
}
is_ip_literal() { [[ "$1" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ || "$1" =~ ^[0-9A-Fa-f:]*:[0-9A-Fa-f:]+$ ]]; }
# Tailscale hands out 100.64.0.0/10 and fd7a:115c:a1e0::/48. The rest of 100.*
# is ordinary Internet.
is_tailnet_addr() {
    [[ "${1,,}" =~ ^fd7a:115c:a1e0:[0-9a-f:]+$ ]] && return 0
    [[ "$1" =~ ^100\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
    [ "${BASH_REMATCH[1]}" -ge 64 ] && [ "${BASH_REMATCH[1]}" -le 127 ] \
        && [ "${BASH_REMATCH[2]}" -le 255 ] && [ "${BASH_REMATCH[3]}" -le 255 ]
}

ssh_origin() { origin_of_pid "$$" 0; }

# origin_of_pid <pid> [depth] — climb to whatever started this session.
origin_of_pid() {
    local p="$1" depth="${2:-0}" n=0 name child="" emulator=""
    while [[ "$p" =~ ^[0-9]+$ ]] && [ "$p" -gt 1 ] && [ "$n" -lt 64 ]; do
        name=$(proc_field "$p" Name)
        case "$name" in
            "")         echo unknown; return ;;
            sshd*)      origin_from_sshd "$p" "$child"; return ;;
            tailscaled) origin_from_tailscaled "$p" "$child"; return ;;
            "tmux: server") origin_of_clients "$p" "$depth"; return ;;
            screen)     # client and server share the name; the server calls itself SCREEN
                if [[ "$(tr '\0' ' ' 2>/dev/null < "$PROC_DIR/$p/cmdline")" == SCREEN* ]]; then
                    origin_of_clients "$p" "$depth"; return
                fi ;;
            mosh-server|etserver|ttyd|cockpit*) echo unknown; return ;;
            login)
                # A pseudo terminal here would mean telnet or Tailscale SSH.
                case "$(proc_tty "$p")" in tty[0-9]*|ttyS*|ttyAMA*|ttyUSB*|hvc*) echo local; return ;; esac ;;
            gnome-terminal-|ptyxis*|kgx|konsole|xterm|xfce4-terminal|mate-terminal|lxterminal|qterminal|tilix|terminator|alacritty|kitty|foot|ghostty)
                emulator="$p" ;;
        esac
        child="$p"; p=$(proc_field "$p" PPid); n=$((n + 1))
    done
    if [ -n "$emulator" ] && desktop_is_local "$emulator"; then echo local; else echo unknown; fi
}

# The peer of the connection that the sshd processes above us really hold.
origin_from_sshd() {
    local p="$1" child="$2" socks="" all env_c a found="" tty n=0
    all=$(ss -Htnp state established 2>/dev/null)
    while [ "$n" -lt 8 ] && [[ "$(proc_field "$p" Name)" == sshd* ]]; do
        socks+=$(awk -v m="pid=$p," 'index($0, m) { print $4 }' <<< "$all")$'\n'
        p=$(proc_field "$p" PPid); n=$((n + 1))
    done
    socks=$(sort -u <<< "$socks" | sed '/^$/d')
    if [ "$(count_matches . <<< "$socks")" -gt 1 ]; then
        # Port forwardings add sockets. The login shell's environment may only
        # choose AMONG the real ones.
        env_c=$(tr '\0' '\n' 2>/dev/null < "$PROC_DIR/$child/environ" | sed -n 's/^SSH_CONNECTION=//p' | head -1)
        while read -r a; do
            [ "$(addr_only "$a") ${a##*:}" = "$(awk '{ sub(/^::ffff:/, "", $1); print $1, $2 }' <<< "$env_c")" ] && found="$a"
        done <<< "$socks"
        socks="$found"
        [ -n "$socks" ] || { echo unknown; return; }
    fi
    if [ -n "$socks" ]; then a=$(addr_only "$socks")
    else
        # Written by sshd itself, as root, when the session was opened.
        tty=$(proc_tty "$child")
        a=$(who 2>/dev/null | awk -v t="$tty" 't != "" && $2 == t { print $NF; exit }' | tr -d '()')
    fi
    # Loopback is the near end of some tunnel: the far end is not visible here.
    case "$a" in 127.*|::1) a="" ;; esac
    if is_ip_literal "$a"; then echo "$a"; else echo unknown; fi
}

# Tailscale SSH: no sshd and no TCP socket; tailscaled passes the address on.
origin_from_tailscaled() {
    local p a
    for p in "$1" "$2"; do
        [ -n "$p" ] || continue
        a=$(tr '\0' '\n' 2>/dev/null < "$PROC_DIR/$p/cmdline" \
            | awk '/^--remote-ip=/ { sub(/^--remote-ip=/, ""); print; exit } prev == "-h" { print; exit } { prev = $0 }')
        if is_tailnet_addr "$a"; then echo "$a"; return; fi
    done
    a=$(tr '\0' '\n' 2>/dev/null < "$PROC_DIR/$2/environ" | sed -n 's/^SSH_CONNECTION=\([^ ]*\).*/\1/p' | head -1)
    # Usable here: the parent process already proves the path is Tailscale.
    if is_tailnet_addr "$a"; then echo "$a"; else echo unknown; fi
}

# tmux and screen outlive connections. The server keeps the terminal of every
# attached client open; the least safe client decides.
origin_of_clients() {
    local server="$1" depth="$2" f tty pid o best="" rank r=0
    [ "$depth" -lt 4 ] || { echo unknown; return; }
    for f in "$PROC_DIR/$server/fd/"*; do
        tty=$(readlink "$f" 2>/dev/null) || continue
        case "$tty" in /dev/pts/[0-9]*|/dev/tty[0-9]*|/dev/ttyS*|/dev/ttyAMA*|/dev/hvc*) ;; *) continue ;; esac
        pid=$(ps -t "${tty#/dev/}" -o pid= --sort=start_time 2>/dev/null | awk 'NR == 1 { print $1 }')
        o=unknown; [ -n "$pid" ] && o=$(origin_of_pid "$pid" $((depth + 1)))
        case "$o" in local) rank=1 ;; unknown) rank=3 ;; *) if is_tailnet_addr "$o"; then rank=2; else rank=4; fi ;; esac
        [ "$rank" -gt "$r" ] && { r="$rank"; best="$o"; }
    done
    echo "${best:-unknown}"
}

# A terminal window proves nothing by itself: the desktop may be shown over
# RDP, VNC or X forwarding. Every session of its owner must sit at this
# machine's seat, and nobody may be connected to a remote desktop port.
desktop_is_local() {
    local uid s props graphical=false
    uid=$(proc_field "$1" Uid | awk '{print $1}')
    [ -n "$uid" ] || return 1
    for s in $(loginctl show-user "$uid" -p Sessions --value 2>/dev/null); do
        props=$(loginctl show-session "$s" -p Remote -p Seat -p Type -p Class -p State 2>/dev/null) || return 1
        grep -q '^Class=manager' <<< "$props" && continue
        grep -qx 'Remote=no' <<< "$props" && grep -q '^Seat=.' <<< "$props" || return 1
        grep -qxE 'Type=(x11|wayland|mir)' <<< "$props" && grep -qx 'State=active' <<< "$props" && graphical=true
    done
    [ "$graphical" = true ] || return 1
    s=$(ss -Htn state established 2>/dev/null) || return 1
    ! awk '{print $3}' <<< "$s" | grep -qE ':(3389|3390|59[0-9][0-9])$'
}

origin_label() {
    case "$1" in
        local)   t 'tại chính máy này' 'this machine itself' ;;
        unknown) t 'không rõ' 'unknown' ;;
        *)       if is_tailnet_addr "$1"; then printf '%s (Tailscale)' "$1"; else printf '%s' "$1"; fi ;;
    esac
}

fw_snapshot() {
    local tmp="${FW_SNAP}.new.$$" old="${FW_SNAP}.old.$$"
    rm -rf "$tmp" "$old"
    mkdir -p "$tmp" || return 1

    # Preserve package state AND any residual UFW configuration. A package in
    # dpkg "config-files" state is not installed, but purge must not erase files
    # that existed before this transaction.
    if [ -d /etc/ufw ]; then
        echo yes > "$tmp/ufw-dir-had" || { rm -rf "$tmp"; return 1; }
        cp -a /etc/ufw "$tmp/ufw" || { rm -rf "$tmp"; return 1; }
    else
        echo no > "$tmp/ufw-dir-had" || { rm -rf "$tmp"; return 1; }
    fi
    if [ -f /etc/default/ufw ]; then
        echo yes > "$tmp/default-ufw-had" || { rm -rf "$tmp"; return 1; }
        cp -p /etc/default/ufw "$tmp/default-ufw" || { rm -rf "$tmp"; return 1; }
    else
        echo no > "$tmp/default-ufw-had" || { rm -rf "$tmp"; return 1; }
    fi
    if pkg_installed ufw; then
        [ "$(cat "$tmp/ufw-dir-had")" = yes ] && [ "$(cat "$tmp/default-ufw-had")" = yes ] \
            || { rm -rf "$tmp"; return 1; }
        echo yes > "$tmp/ufw-installed" || { rm -rf "$tmp"; return 1; }
        ufw_state_word > "$tmp/ufw-state" || { rm -rf "$tmp"; return 1; }
    else
        printf 'no\n' > "$tmp/ufw-installed" || { rm -rf "$tmp"; return 1; }
        printf 'inactive\n' > "$tmp/ufw-state" || { rm -rf "$tmp"; return 1; }
    fi

    if [ -f /usr/local/bin/ufw-docker ]; then
        echo yes > "$tmp/ufw-docker-had"
        cp -p /usr/local/bin/ufw-docker "$tmp/ufw-docker" || { rm -rf "$tmp"; return 1; }
    else
        echo no > "$tmp/ufw-docker-had"
    fi
    cp -p "${APP_DIR}/docker-compose.yml" "$tmp/compose.yml" || { rm -rf "$tmp"; return 1; }
    serve_root_target > "$tmp/serve-root-before" || { rm -rf "$tmp"; return 1; }
    echo no > "$tmp/serve-added" || { rm -rf "$tmp"; return 1; }

    # Commit only a complete snapshot. Keep any previous one if commit fails.
    [ -d "$FW_SNAP" ] && mv "$FW_SNAP" "$old" || true
    if mv "$tmp" "$FW_SNAP"; then
        rm -rf "$old"
        return 0
    fi
    [ -d "$old" ] && mv "$old" "$FW_SNAP" || true
    rm -rf "$tmp"
    return 1
}

# The rollback records a per-component result; the caller then verifies the
# real state and only then may claim a full restore.
write_fw_rollback() {
    local out="$WORK_DIR/izz-firewall-rollback.sh.new"
    cat > "$out" <<RB
#!/usr/bin/env bash
# Generated by izz-immich ${VERSION} — restores the pre-change network state.
set -u
umask 077
SNAP="${FW_SNAP}"
APP_DIR="${APP_DIR}"
STATE_FILE="${STATE_FILE}"
LOG_FILE="${LOG_FILE}"
LANG_UI="${LANG_UI}"
R="\$SNAP/rollback-result"
: > "\$R" || exit 1
fail=0
logger -t izz-immich "network rollback started"
# Stop/remove izz-immich's subnet refresh job before touching UFW.
systemctl disable --now izz-immich-firewall-sync.timer >/dev/null 2>&1 || true
systemctl stop izz-immich-firewall-sync.service >/dev/null 2>&1 || true
rm -f "${FW_SYNC_TIMER}" "${FW_SYNC_SERVICE}" "${FW_SYNC_SCRIPT}" "${FW_SUBNET_HASH_FILE}"
systemctl daemon-reload >/dev/null 2>&1 || true
pkg_installed(){ [ "\$(dpkg-query -W -f='\${Status}' "\$1" 2>/dev/null)" = "install ok installed" ]; }
# The tool's own database checks, copied verbatim so that both always agree.
$(declare -f t log say_bad env_get state_get data_paths fstab_mount_ancestor restore_expected_mount_ok pg_cluster_dir db_dir_has_cluster db_host_dir data_mount_missing)
# Why PostgreSQL must not be started now; prints nothing when it may.
db_unsafe(){
    local at
    if at=\$(data_mount_missing "\$APP_DIR"); then echo "data disk not mounted: \$at"
    elif [ "\$(state_get RESTORE_IN_PROGRESS)" = 1 ]; then echo "a restore is unfinished"
    elif ! at=\$(db_host_dir "\$APP_DIR"); then echo "database location unknown"
    elif ! db_dir_has_cluster "\$at"; then echo "no database in \$at"
    fi
}
mark(){ echo "\$1=\$2" >> "\$R"; [ "\$2" = ok ] || fail=1; }

# UFW/package state. Snapshot was validated before the transaction.
if [ "\$(cat "\$SNAP/ufw-installed" 2>/dev/null)" = yes ]; then
    stage="/etc/ufw.izz-stage.\$\$"; old="/etc/ufw.izz-old.\$\$"
    rm -rf "\$stage" "\$old"
    if cp -a "\$SNAP/ufw" "\$stage" && cp -p "\$SNAP/default-ufw" "/etc/default/ufw.izz-new.\$\$"; then
        ufw --force disable >/dev/null 2>&1 || true
        [ -d /etc/ufw ] && mv /etc/ufw "\$old" || true
        if mv "\$stage" /etc/ufw && mv "/etc/default/ufw.izz-new.\$\$" /etc/default/ufw; then
            if [ "\$(cat "\$SNAP/ufw-state")" = active ]; then
                ufw --force enable >/dev/null 2>&1 && mark ufw ok || mark ufw failed
            else
                ufw --force disable >/dev/null 2>&1 && mark ufw ok || mark ufw failed
            fi
            rm -rf "\$old"
        else
            rm -rf /etc/ufw
            [ -d "\$old" ] && mv "\$old" /etc/ufw || true
            mark ufw failed
        fi
    else
        mark ufw failed
    fi
else
    [ -x /usr/local/bin/ufw-docker ] && /usr/local/bin/ufw-docker uninstall >/dev/null 2>&1 || true
    command -v ufw >/dev/null 2>&1 && ufw --force disable >/dev/null 2>&1 || true
    if pkg_installed ufw; then
        DEBIAN_FRONTEND=noninteractive apt-get -y purge ufw >/dev/null 2>&1 || true
    fi
    if ! pkg_installed ufw; then
        # Recreate exactly the residual pre-transaction config state, if any.
        if [ "\$(cat "\$SNAP/ufw-dir-had" 2>/dev/null)" = yes ]; then
            rm -rf /etc/ufw
            cp -a "\$SNAP/ufw" /etc/ufw || fail=1
        else
            rm -rf /etc/ufw
        fi
        if [ "\$(cat "\$SNAP/default-ufw-had" 2>/dev/null)" = yes ]; then
            cp -p "\$SNAP/default-ufw" /etc/default/ufw || fail=1
        else
            rm -f /etc/default/ufw
        fi
    fi
    if pkg_installed ufw || [ "\$fail" -ne 0 ]; then mark ufw failed; else mark ufw ok; fi
fi

# Restore the pre-existing ufw-docker binary exactly (or remove ours).
if [ "\$(cat "\$SNAP/ufw-docker-had" 2>/dev/null)" = yes ]; then
    install -m 700 "\$SNAP/ufw-docker" /usr/local/bin/.ufw-docker.restore.\$\$ \
      && mv -f /usr/local/bin/.ufw-docker.restore.\$\$ /usr/local/bin/ufw-docker \
      && mark ufwdocker ok || mark ufwdocker failed
else
    rm -f /usr/local/bin/ufw-docker && mark ufwdocker ok || mark ufwdocker failed
fi

# Compose is staged then atomically replaced; never truncate the live file.
stagec="\$APP_DIR/.docker-compose.yml.izz-restore.\$\$"
if cp -p "\$SNAP/compose.yml" "\$stagec" && cmp -s "\$SNAP/compose.yml" "\$stagec" \
   && mv -f "\$stagec" "\$APP_DIR/docker-compose.yml"; then
    # Nobody may be watching: undo the network change in any case, but never let
    # PostgreSQL create an empty database. Not a rollback failure, so not marked.
    why=\$(db_unsafe)
    if [ -n "\$why" ]; then
        mark compose ok; echo "start=skipped" >> "\$R"
        logger -t izz-immich "network rollback: containers NOT started (\$why)"
        log "WARN: network rollback: containers NOT started (\$why)"
        echo "⚠️  \$(t 'Đã trả lại cấu hình mạng nhưng KHÔNG khởi động Immich. Hãy vào Sửa lỗi.' 'Network settings are back but Immich was NOT started. Open Repair.') (\$why)"
    elif (cd "\$APP_DIR" && docker compose up -d >/dev/null 2>&1); then mark compose ok
    else mark compose failed
    fi
else
    rm -f "\$stagec"; mark compose failed
fi

if [ "\$(cat "\$SNAP/serve-added" 2>/dev/null)" = yes ]; then
    # A second run after a power cut finds nothing to switch off: that is fine.
    if timeout -k 5 30 tailscale serve --https=443 off >/dev/null 2>&1 \
       || { st=\$(timeout -k 5 10 tailscale serve status 2>/dev/null) && ! grep -qE '^https://[^ :/]+(:443)?([ /]|\$)' <<< "\$st"; }; then
        mark serve ok
    else mark serve failed; fi
else
    mark serve ok
fi
# Done: nothing is waiting any more. After a failure the switch stays armed.
if [ "\$fail" -eq 0 ]; then
    rm -f "${FW_DEADMAN_FILE}"
    systemctl disable --now izz-rollback.timer >/dev/null 2>&1 || true   # harmless without the file
fi
logger -t izz-immich "network rollback finished (fail=\$fail)"
exit \$fail
RB
    bash -n "$out" || { say_bad "firewall rollback script syntax"; return 1; }
    install -m 700 "$out" "${FW_ROLLBACK_SCRIPT}.new" || return 1
    mv -f "${FW_ROLLBACK_SCRIPT}.new" "$FW_ROLLBACK_SCRIPT" || return 1
}

# ---- Dead-man switch ----------------------------------------------------------
# While a network change is unconfirmed, FW_DEADMAN_FILE exists. A PERSISTENT
# timer reads it: a transient one would be lost in a reboot while the new UFW
# rules survive it, locking the user out for good. After a reboot nobody can
# confirm any more (the asking process is gone), so the change is undone at
# once. Within one boot the uptime decides, never the clock, which may jump.
FW_LOCK_HELD=false
# Serialises confirming, undoing by hand and undoing by timer. Waits, because
# an automatic rollback may be running right now.
fw_lock() {
    [ "$FW_LOCK_HELD" = true ] && return 0
    exec 6>"$FW_ROLLBACK_LOCK" || return 1
    if ! flock -n 6; then
        say_info "$(t 'Đang có một lượt hoàn tác tự động, vui lòng chờ...' 'An automatic rollback is running, please wait...')"
        flock -w 900 6 || { exec 6>&-; return 1; }
    fi
    FW_LOCK_HELD=true
}
fw_unlock() { [ "$FW_LOCK_HELD" = true ] && exec 6>&-; FW_LOCK_HELD=false; }

write_deadman_job() {
    local d="$WORK_DIR/deadman"
    mkdir -p "$d" || return 1
    cat > "$d/job" <<DM
#!/usr/bin/env bash
# Generated by izz-immich ${VERSION} — undoes a network change nobody confirmed.
set -u
umask 077
PENDING="${FW_DEADMAN_FILE}"
LAST="${FW_DEADMAN_LAST}"
SNAP="${FW_SNAP}"
STATE_FILE="${STATE_FILE}"
exec 5>"${FW_ROLLBACK_LOCK}" || exit 1
flock -w 900 5 || exit 1          # the tool is confirming or undoing right now
off() { systemctl disable --now izz-rollback.timer >/dev/null 2>&1; }
[ -f "\$PENDING" ] || { off; exit 0; }
get() { grep -m1 "^\$1=" "\$PENDING" | cut -d= -f2-; }
num() { [[ "\$1" =~ ^[0-9]+\$ ]] && echo "\$1" || echo "\$2"; }
boot=\$(cat "${PROC_DIR}/sys/kernel/random/boot_id" 2>/dev/null)
up=\$(cut -d. -f1 "${PROC_DIR}/uptime" 2>/dev/null)
# An unreadable file counts as due: undoing is the safe side.
if [ -z "\$boot" ] || [ "\$(get boot)" != "\$boot" ]; then reason=reboot
elif [ "\$(num "\$up" 999999999)" -lt "\$(num "\$(get due_uptime)" 0)" ]; then exit 0
else reason=timeout; fi
if [ "\$reason" = reboot ]; then
    # Compose needs Docker, but a Docker that never starts must not block this.
    for _ in \$(seq 1 30); do timeout 5 docker info >/dev/null 2>&1 && break; sleep 2; done
fi
tries=\$(( \$(num "\$(get tries)" 0) + 1 ))
sed -i '/^tries=/d' "\$PENDING" && echo "tries=\$tries" >> "\$PENDING"
logger -t izz-immich "unconfirmed network change: rolling back (\$reason, try \$tries)"
"${FW_ROLLBACK_SCRIPT}" 5>&-; rc=\$?
result=failed; [ "\$rc" -eq 0 ] && result=ok
used="\$SNAP"
if [ "\$result" = ok ]; then
    # Retire the snapshot: a later undo must not bring this old state back.
    used="\$SNAP.used-\$(date +%s)"; mv -T "\$SNAP" "\$used" || used="\$SNAP"
    (   flock -x 8 || exit 1
        grep -q '^FW_MODE=tailscale-only\$' "\$STATE_FILE" 2>/dev/null || exit 0
        tmp=\$(mktemp "\$STATE_FILE.XXXXXX") || exit 1
        sed 's/^FW_MODE=.*/FW_MODE=/' "\$STATE_FILE" > "\$tmp" && mv -f "\$tmp" "\$STATE_FILE"
    ) 8>"${STATE_LOCK}"
fi
printf 'time=%s\nreason=%s\nresult=%s\nsnap=%s\n' "\$(date +%s)" "\$reason" "\$result" "\$used" > "\$LAST.new" && mv -f "\$LAST.new" "\$LAST"
if [ "\$result" = ok ]; then rm -f "\$PENDING"; off
elif [ "\$tries" -ge 5 ]; then
    : > "\$SNAP/incomplete"; rm -f "\$PENDING"; off
    logger -t izz-immich "network rollback failed \$tries times, giving up; snapshot: \$SNAP"
fi                                 # otherwise the timer tries again in a minute
exit "\$rc"
DM
    cat > "$d/service" <<EOF2
[Unit]
Description=izz-immich: undo an unconfirmed network change
After=local-fs.target ufw.service
[Service]
Type=oneshot
ExecStart=${FW_DEADMAN_SCRIPT}
TimeoutStartSec=20min
EOF2
    # OnBootSec fires at once when armed later than that; the job then sees
    # that nothing is due. OnUnitInactiveSec repeats after a failed rollback.
    cat > "$d/timer" <<EOF2
[Unit]
Description=izz-immich: dead-man switch for network changes
[Timer]
OnActiveSec=${ROLLBACK_MIN}min
OnBootSec=20s
OnUnitInactiveSec=1min
AccuracySec=1s
[Install]
WantedBy=timers.target
EOF2
    bash -n "$d/job" || return 1
    install -m 700 "$d/job" "${FW_DEADMAN_SCRIPT}.new" && mv -f "${FW_DEADMAN_SCRIPT}.new" "$FW_DEADMAN_SCRIPT" || return 1
    install -m 644 "$d/service" "${FW_DEADMAN_SERVICE}.new" && mv -f "${FW_DEADMAN_SERVICE}.new" "$FW_DEADMAN_SERVICE" || return 1
    install -m 644 "$d/timer" "${FW_DEADMAN_TIMER}.new" && mv -f "${FW_DEADMAN_TIMER}.new" "$FW_DEADMAN_TIMER"
}

deadman_alive() {
    [ -s "$FW_DEADMAN_FILE" ] && [ -x "$FW_DEADMAN_SCRIPT" ] && [ -x "$FW_ROLLBACK_SCRIPT" ] \
        && systemctl is-enabled --quiet izz-rollback.timer 2>/dev/null \
        && systemctl is-active --quiet izz-rollback.timer 2>/dev/null
}

# Arm the switch and PROVE it is armed, on disk too, before any change is made.
deadman_setup() {
    local boot up
    disarm_deadman || return 1
    boot=$(cat "$PROC_DIR/sys/kernel/random/boot_id" 2>/dev/null)
    up=$(cut -d. -f1 "$PROC_DIR/uptime" 2>/dev/null)
    [ -n "$boot" ] && [[ "$up" =~ ^[0-9]+$ ]] || return 1
    write_deadman_job || return 1
    rm -f "$FW_DEADMAN_LAST" || return 1
    printf 'boot=%s\ndue_uptime=%s\ntries=0\n' "$boot" "$((up + ROLLBACK_MIN * 60))" > "${FW_DEADMAN_FILE}.new" \
        && mv -f "${FW_DEADMAN_FILE}.new" "$FW_DEADMAN_FILE" || return 1
    systemctl daemon-reload >>"$LOG_FILE" 2>&1 || return 1
    systemctl enable --now izz-rollback.timer >>"$LOG_FILE" 2>&1 || return 1
    sync -f "$FW_DEADMAN_FILE" "$FW_DEADMAN_SCRIPT" "$FW_DEADMAN_TIMER" "$FW_ROLLBACK_SCRIPT" || return 1
    deadman_alive
}
arm_deadman() {
    if ! deadman_setup; then
        disarm_deadman
        say_bad "$(t 'KHÔNG tạo được công tắc an toàn — huỷ thao tác, không thay đổi gì' \
                     'Could NOT arm the dead-man switch — aborting, nothing changed')"
        return 1
    fi
    say_ok "$(t "Công tắc an toàn đã bật: tự hoàn tác sau ${ROLLBACK_MIN} phút nếu không xác nhận, kể cả khi máy khởi động lại" \
                "Dead-man switch armed: automatic rollback in ${ROLLBACK_MIN} minutes unless confirmed, reboot included")"
}
# Removing the file is what disarms: without it the job does nothing. It is
# flushed so that a power cut cannot bring it back and undo a confirmed change.
disarm_deadman() {
    rm -f "$FW_DEADMAN_FILE"
    [ ! -e "$FW_DEADMAN_FILE" ] || return 1
    sync -f "$STATE_DIR" 2>/dev/null || sync
    systemctl disable --now izz-rollback.timer >/dev/null 2>&1
    systemctl reset-failed izz-rollback.timer izz-rollback.service >/dev/null 2>&1
    return 0
}
deadman_last() { grep -m1 "^$1=" "$FW_DEADMAN_LAST" 2>/dev/null | cut -d= -f2-; }
# The timer has already undone the change (and retired the snapshot).
fw_undone_by_timer() {
    [ ! -e "$FW_DEADMAN_FILE" ] && [ ! -e "$FW_SNAP" ] && [ "$(deadman_last result)" = ok ]
}
fw_undone_text() {
    local at; at=$(date -d "@$(deadman_last time)" '+%F %H:%M' 2>/dev/null)
    if [ "$(deadman_last reason)" = reboot ]; then
        t "Máy đã TỰ HOÀN TÁC lúc ${at:-?} vì khởi động lại khi chưa xác nhận." "The machine ROLLED BACK by itself at ${at:-?}: it was rebooted before confirmation."
    else
        t "Máy đã TỰ HOÀN TÁC lúc ${at:-?} vì hết giờ xác nhận." "The machine ROLLED BACK by itself at ${at:-?}: the time to confirm had run out."
    fi
}

# Compare every component with the snapshot in FW_SNAP.
fw_verify_restored() {
    local ok=true want pre_inst pre_ud
    want=$(cat "$FW_SNAP/ufw-state" 2>/dev/null); pre_inst=$(cat "$FW_SNAP/ufw-installed" 2>/dev/null); pre_ud=$(cat "$FW_SNAP/ufw-docker-had" 2>/dev/null)
    if [ "$pre_inst" = yes ]; then
        pkg_installed ufw || ok=false
        [ -d "$FW_SNAP/ufw" ] && diff -qr "$FW_SNAP/ufw" /etc/ufw >/dev/null 2>&1 || ok=false
        if [ "$want" = active ]; then cmd_has '^Status: active' ufw_status || ok=false
        elif cmd_has '^Status: active' ufw_status; then ok=false; fi
    else
        pkg_installed ufw && ok=false
        if [ "$(cat "$FW_SNAP/ufw-dir-had" 2>/dev/null)" = yes ]; then
            diff -qr "$FW_SNAP/ufw" /etc/ufw >/dev/null 2>&1 || ok=false
        else
            [ ! -e /etc/ufw ] || ok=false
        fi
        if [ "$(cat "$FW_SNAP/default-ufw-had" 2>/dev/null)" = yes ]; then
            cmp -s "$FW_SNAP/default-ufw" /etc/default/ufw || ok=false
        else
            [ ! -e /etc/default/ufw ] || ok=false
        fi
    fi
    if [ "$pre_ud" = yes ]; then cmp -s "$FW_SNAP/ufw-docker" /usr/local/bin/ufw-docker || ok=false
    else [ ! -e /usr/local/bin/ufw-docker ] || ok=false; fi
    systemctl is-active --quiet izz-immich-firewall-sync.timer 2>/dev/null && ok=false
    [ ! -e "$FW_SYNC_TIMER" ] && [ ! -e "$FW_SYNC_SERVICE" ] && [ ! -e "$FW_SYNC_SCRIPT" ] || ok=false
    cmp -s "$FW_SNAP/compose.yml" "${APP_DIR}/docker-compose.yml" || ok=false
    if [ "$(cat "$FW_SNAP/serve-added" 2>/dev/null)" = yes ]; then
        local left; left=$(serve_root_target) && [ -z "$left" ] || ok=false
    fi
    [ "$ok" = true ]
}

# Undo for an interrupted run (signal, exit). On failure the switch stays armed.
fw_undo_interrupted() {
    fw_lock || return 1
    if ! fw_undone_by_timer; then
        "$FW_ROLLBACK_SCRIPT" >>"$LOG_FILE" 2>&1 6>&- || { fw_unlock; return 1; }
        disarm_deadman
    fi
    fw_unlock
}

# Run the rollback, then VERIFY every component against the snapshot.
fw_rollback_now() {
    local ok=true
    fw_lock || { say_bad "$(t 'Không khoá được thao tác hoàn tác' 'Could not lock the rollback')"; return 1; }
    if fw_undone_by_timer; then
        say_info "$(fw_undone_text)"
        FW_SNAP="$(deadman_last snap)" fw_verify_restored || ok=false
        FW_TXN_ACTIVE=false; fw_unlock
        if [ "$ok" = true ]; then say_ok "$(t 'Đã kiểm lại: cấu hình mạng cũ đang có hiệu lực.' 'Verified: the previous network configuration is in force.')"; return 0; fi
        say_bad "$(t 'Trạng thái mạng hiện tại KHÁC bản chụp cũ. Hãy xem lại:' 'The current network state DIFFERS from the old snapshot. Review:') $(deadman_last snap)"
        return 1
    fi
    # Still armed while this runs: a power cut half-way is finished at boot.
    "$FW_ROLLBACK_SCRIPT" 6>&- || ok=false
    fw_verify_restored || ok=false
    # Only a proven undo switches the timer off; otherwise it tries again.
    if [ "$ok" = true ]; then disarm_deadman || ok=false; fi
    if [ "$ok" = true ]; then
        FW_TXN_ACTIVE=false
        # Used up: undoing again later would bring back an outdated Compose file.
        mv -T "$FW_SNAP" "${FW_SNAP}.used-$(date +%s)" || say_warn "$(t 'Không cất được bản chụp cũ' 'Could not retire the old snapshot'): $FW_SNAP"
        fw_unlock
        say_ok "$(t 'Đã khôi phục và xác minh đầy đủ trạng thái mạng/package do giao dịch thay đổi.' \
                    'The network/package state changed by the transaction was fully restored and verified.')"
        return 0
    fi
    FW_TXN_ACTIVE=true
    : > "$FW_SNAP/incomplete"
    fw_unlock
    say_bad "$(t 'Khôi phục CHƯA đầy đủ — KHÔNG xoá snapshot:' 'Restore INCOMPLETE — snapshot is being kept:') $FW_SNAP"
    sed 's/^/    /' "$FW_SNAP/rollback-result" 2>/dev/null
    say_info "$(t 'Máy sẽ tự thử hoàn tác lại trong vài phút (tối đa 5 lần). Hãy chờ, đừng tự sửa tường lửa lúc này. Giữ nguyên phiên SSH.' \
                  'The machine will try the undo again within minutes (at most 5 times). Wait, and do not change the firewall by hand now. Keep this SSH session open.')"
    return 1
}

# The user says the new configuration works. "Kept" is claimed only when the
# switch was still armed and firewall, socket and stored state are all right.
# 0 kept, 1 not kept (already undone, or undone here).
fw_confirm_keep() {
    local port="$1" why=""
    fw_lock || why="lock"
    if [ -z "$why" ] && fw_undone_by_timer; then
        fw_rollback_now              # reports what happened, changes nothing
        say_warn "$(t 'Xác nhận đến MUỘN: chế độ chỉ-Tailscale KHÔNG được bật. Muốn dùng, hãy làm lại từ đầu.' \
                      'Confirmed too LATE: Tailscale-only mode is NOT active. Start again if you want it.')"
        return 1
    fi
    if [ -z "$why" ] && ! deadman_alive; then why="$(t 'hẹn giờ hoàn tác không còn chạy' 'the rollback timer is no longer running')"; fi
    if [ -z "$why" ] && ! fw_live_check "$port"; then why="$FW_LIVE_WHY"; fi
    if [ -z "$why" ]; then
        if ! state_set FW_MODE tailscale-only || ! install_fw_subnet_sync; then
            why="$(t 'không lưu hoặc không giám sát được trạng thái tường lửa' 'could not store or monitor the firewall state')"
        elif ! fw_live_check "$port"; then why="$FW_LIVE_WHY"
        elif ! disarm_deadman; then why="$(t 'không tắt được hẹn giờ hoàn tác' 'could not disarm the rollback timer')"
        fi
    fi
    if [ -z "$why" ]; then fw_unlock; FW_TXN_ACTIVE=false; return 0; fi
    say_bad "$(t 'KHÔNG giữ cấu hình mới' 'The new configuration is NOT kept'): $why"
    if fw_rollback_now; then state_set FW_MODE "" || true; fi
    return 1
}

# ufw translates its output, so under a French or German locale "Status: active"
# never appears. Python's gettext looks at LANGUAGE before LC_ALL.
ufw_status() { LC_ALL=C LANGUAGE=C ufw status "$@" 2>/dev/null; }
# Unreadable is not "inactive": undo would then leave the firewall off.
ufw_state_word() {
    local st; st=$(ufw_status)
    case "${st%%$'\n'*}" in "Status: active") echo active ;; "Status: inactive") echo inactive ;; *) return 1 ;; esac
}

# fw_live_check [port] — is Tailscale-only mode REALLY in force, whatever the
# stored flag says? 0 yes, 1 no, 2 not measurable. FW_LIVE_WHY names the reason.
# Without a port the socket is not looked at.
fw_live_check() {
    local port="${1:-}" st chain rc=0
    FW_LIVE_WHY=""
    if ! command -v ufw >/dev/null 2>&1; then
        FW_LIVE_WHY="$(t 'không còn UFW trên máy' 'UFW is not installed')"; return 1
    fi
    st=$(ufw_status verbose)
    if grep -q '^Status: inactive' <<< "$st"; then FW_LIVE_WHY="$(t 'UFW đang TẮT' 'UFW is OFF')"; return 1; fi
    if ! grep -q '^Status: active' <<< "$st"; then
        FW_LIVE_WHY="$(t 'không đọc được trạng thái UFW' 'the UFW status cannot be read')"; return 2
    fi
    if ! grep -qE '^Default: (deny|reject) \(incoming\)' <<< "$st"; then
        FW_LIVE_WHY="$(t 'UFW không chặn kết nối đến' 'UFW does not block incoming connections')"; return 1
    fi
    if ! grep -qE '^Anywhere on tailscale0 +ALLOW IN' <<< "$st"; then
        FW_LIVE_WHY="$(t 'UFW thiếu quy tắc cho Tailscale' 'UFW lacks the Tailscale rule')"; return 1
    fi
    # Docker opens its ports past UFW unless this chain hands them back.
    if ! command -v iptables >/dev/null 2>&1; then
        FW_LIVE_WHY="$(t 'không đọc được iptables' 'iptables cannot be read')"; rc=2
    else
        chain=$(LC_ALL=C iptables -S DOCKER-USER 2>&1)
        if ! grep -q -- '-j ufw-user-forward' <<< "$chain" || ! grep -q -- '-j ufw-docker-logging-deny' <<< "$chain"; then
            if grep -qE '^-[NA] DOCKER-USER|No chain' <<< "$chain"; then
                FW_LIVE_WHY="$(t 'mất quy tắc chặn cổng Docker (ufw-docker)' 'the rules for Docker ports (ufw-docker) are missing')"; return 1
            fi
            FW_LIVE_WHY="$(t 'không đọc được iptables' 'iptables cannot be read')"; rc=2
        fi
    fi
    if [ -n "$port" ] && ! port_is_loopback_only "$port"; then
        if [ -n "$(port_local_addrs "$port")" ]; then
            FW_LIVE_WHY="$(t "cổng $port vẫn mở ra ngoài máy" "port $port is open beyond this machine")"; return 1
        fi
        FW_LIVE_WHY="$(t "không thấy gì nghe ở cổng $port" "nothing listens on port $port")"; rc=2
    fi
    return "$rc"
}

# A change that is waiting for confirmation or was only half undone. Starting
# over would snapshot the locked-down state and lose the way back.
fw_unfinished() { [ -e "$FW_DEADMAN_FILE" ] || [ -e "$FW_SNAP/incomplete" ]; }

fw_mode_label() {
    if fw_unfinished; then t 'đang dở, cần hoàn tác' 'unfinished, undo needed'
    elif [ "$(state_get FW_MODE)" != tailscale-only ]; then t 'bình thường' 'normal'
    elif fw_live_check; then t 'chỉ Tailscale' 'Tailscale only'
    else printf '%s: %s' "$(t 'chỉ Tailscale nhưng CẦN XEM' 'Tailscale only but CHECK')" "$FW_LIVE_WHY"; fi
}

# Current Docker network CIDRs. ufw-docker --docker-subnets snapshots this
# list into /etc/ufw/after*.rules, so it must be refreshed when networks change.
docker_subnets() {
    local ids
    ids=$(docker network ls -q 2>/dev/null) || return 1
    [ -n "$ids" ] || return 1
    # shellcheck disable=SC2086  # one network ID per argument
    docker network inspect $ids --format '{{range .IPAM.Config}}{{if .Subnet}}{{.Subnet}}{{"\n"}}{{end}}{{end}}' 2>/dev/null \
      | sed '/^$/d' | sort -u
}
docker_subnet_hash() {
    local x
    x=$(docker_subnets) || return 1
    [ -n "$x" ] || return 1
    printf '%s\n' "$x" | sha256sum | awk '{print $1}'
}

# Compose may create a new bridge/subnet immediately. When tailscale-only mode
# is active, refresh its UFW/Docker snapshot synchronously instead of waiting
# for the periodic safety-net timer. A failure is reported but does not undo a
# successful application workflow; the dashboard/timer will keep flagging it.
firewall_sync_after_compose() {
    [ "$(state_get FW_MODE)" = "tailscale-only" ] || return 0
    if [ ! -x "$FW_SYNC_SCRIPT" ]; then
        say_warn "$(t 'Thiếu tác vụ đồng bộ firewall; vào Bảo mật mạng để sửa.' \
                     'Firewall sync helper is missing; open Network Security to repair it.')"
        return 1
    fi
    if "$FW_SYNC_SCRIPT"; then
        return 0
    fi
    say_warn "$(t 'Chưa đồng bộ được firewall với Docker network mới; timer sẽ thử lại.' \
                 'Could not refresh firewall for the new Docker network; the timer will retry.')"
    return 1
}

install_fw_subnet_sync() {
    local td="$WORK_DIR/fw-sync" script="$WORK_DIR/fw-sync.sh" hash
    mkdir -p "$td" || return 1
    cat > "$script" <<SYNC
#!/usr/bin/env bash
set -uo pipefail
umask 077
STATE_FILE="${STATE_FILE}"
HASH_FILE="${FW_SUBNET_HASH_FILE}"
LOG_FILE="${LOG_FILE}"
LOCK="/run/izz-immich-fw-sync.lock"
exec 8>"\$LOCK" || exit 1
flock -n 8 || exit 0
mode=\$(grep -m1 '^FW_MODE=' "\$STATE_FILE" 2>/dev/null | cut -d= -f2-)
[ "\$mode" = tailscale-only ] || exit 0
command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1 || exit 1
[ -x /usr/local/bin/ufw-docker ] || exit 1
ids=\$(docker network ls -q 2>/dev/null) || exit 1
[ -n "\$ids" ] || exit 1
# shellcheck disable=SC2086
subnets=\$(docker network inspect \$ids --format '{{range .IPAM.Config}}{{if .Subnet}}{{.Subnet}}{{"\n"}}{{end}}{{end}}' 2>/dev/null | sed '/^$/d' | sort -u) || exit 1
[ -n "\$subnets" ] || exit 1
hash=\$(printf '%s\n' "\$subnets" | sha256sum | awk '{print \$1}')
old=\$(cat "\$HASH_FILE" 2>/dev/null || true)
[ "\$hash" = "\$old" ] && exit 0
{
  echo "[\$(date '+%F %T')] Docker subnet set changed; refreshing ufw-docker rules"
  printf '  %s\n' "\$subnets"
} >> "\$LOG_FILE"
/usr/local/bin/ufw-docker install --docker-subnets >>"\$LOG_FILE" 2>&1 || exit 1
systemctl restart ufw >>"\$LOG_FILE" 2>&1 || exit 1
tmp="\${HASH_FILE}.\$\$"
printf '%s\n' "\$hash" > "\$tmp" && mv -f "\$tmp" "\$HASH_FILE"
SYNC
    bash -n "$script" || return 1
    install -m 700 "$script" "${FW_SYNC_SCRIPT}.new" || return 1
    mv -f "${FW_SYNC_SCRIPT}.new" "$FW_SYNC_SCRIPT" || return 1
    cat > "$td/service" <<EOF
[Unit]
Description=izz-immich refresh Docker/UFW subnet rules
After=docker.service ufw.service
Requires=docker.service
[Service]
Type=oneshot
ExecStart=${FW_SYNC_SCRIPT}
EOF
    cat > "$td/timer" <<'EOF'
[Unit]
Description=Check Docker subnet changes for izz-immich firewall
[Timer]
OnBootSec=15s
OnUnitActiveSec=5min
AccuracySec=30s
Persistent=true
[Install]
WantedBy=timers.target
EOF
    install -m 644 "$td/service" "${FW_SYNC_SERVICE}.new" || return 1
    mv -f "${FW_SYNC_SERVICE}.new" "$FW_SYNC_SERVICE" || return 1
    install -m 644 "$td/timer" "${FW_SYNC_TIMER}.new" || return 1
    mv -f "${FW_SYNC_TIMER}.new" "$FW_SYNC_TIMER" || return 1
    systemctl daemon-reload || return 1
    systemctl enable --now izz-immich-firewall-sync.timer >/dev/null 2>&1 || return 1
    systemctl start izz-immich-firewall-sync.service >/dev/null 2>&1 || return 1
    hash=$(docker_subnet_hash) || return 1
    [ "$(cat "$FW_SUBNET_HASH_FILE" 2>/dev/null)" = "$hash" ] || return 1
    systemctl is-active --quiet izz-immich-firewall-sync.timer
}

# ufw-docker runs as root. Its checksum is part of this source, so neither the
# first download nor the installed copy is trusted on its own word.
install_ufw_docker() {
    local bin="$UFW_DOCKER_BIN" tmp="$WORK_DIR/ufw-docker" sum
    if [ -f "$bin" ] && [ "$(sha256sum "$bin" 2>/dev/null | awk '{print $1}')" = "$UFW_DOCKER_SHA256" ]; then
        say_info "$(t 'Dùng lại ufw-docker đã xác minh trên máy' 'Reusing the locally verified ufw-docker') @ ${UFW_DOCKER_COMMIT:0:12}"
    else
        curl -fsSL --connect-timeout 15 --max-time 120 -o "$tmp" "$UFW_DOCKER_URL" && [ -s "$tmp" ] || {
            say_bad "$(t 'Không tải được ufw-docker' 'Could not download ufw-docker')"; return 1; }
        sum=$(sha256sum "$tmp" | awk '{print $1}')
        if [ "$sum" != "$UFW_DOCKER_SHA256" ]; then
            say_bad "$(t 'ufw-docker tải về SAI mã băm, không dùng' 'The downloaded ufw-docker has the WRONG checksum, not used'): ${sum:-?}"
            return 1
        fi
        install -m 700 "$tmp" "${bin}.new" && mv -f "${bin}.new" "$bin" || return 1
    fi

    # Without --docker-subnets upstream deliberately trusts all RFC1918/fd00
    # source networks. Tailscale-only must instead allow only Docker's own
    # internal subnets, so published containers remain blocked from the LAN.
    "$bin" install --docker-subnets >>"$LOG_FILE" 2>&1 || return 1
    systemctl restart ufw || return 1
    say_ok "ufw-docker @ ${UFW_DOCKER_COMMIT:0:12}"
}
security_tailscale_only() {
    ts_require || return
    local port origin rules foreign target
    port=$(get_current_port "$APP_DIR")

    if fw_unfinished; then
        msg "$(t 'Lần thay đổi mạng trước còn DỞ DANG. Hãy chọn mục 3 (Hoàn tác) trước, rồi làm lại.' \
                 'The previous network change is UNFINISHED. Choose item 3 (Undo) first, then start again.')" 9 72
        return 1
    fi
    # A second run would snapshot the ALREADY locked-down state and lose the
    # way back to the original configuration.
    if [ "$(state_get FW_MODE)" = "tailscale-only" ]; then
        local curhash savedhash
        curhash=$(docker_subnet_hash 2>/dev/null) || curhash=""
        savedhash=$(cat "$FW_SUBNET_HASH_FILE" 2>/dev/null || true)
        if [ -x /usr/local/bin/ufw-docker ] && [ -n "$curhash" ] \
           && { [ "$curhash" != "$savedhash" ] || ! systemctl is-active --quiet izz-immich-firewall-sync.timer 2>/dev/null; }; then
            if install_ufw_docker && install_fw_subnet_sync && fw_live_check "$port"; then
                say_ok "$(t 'Đã đồng bộ lại firewall theo Docker network hiện tại.' \
                            'Firewall rules were refreshed for the current Docker networks.')"
                pause_return; return
            fi
            say_bad "$(t 'Không sửa được đồng bộ firewall — nên Hoàn tác rồi bật lại chế độ chỉ-Tailscale.' \
                         'Could not repair firewall synchronization — undo and re-enable Tailscale-only mode.')"
            pause_return; return 1
        fi
        if ! fw_live_check "$port"; then
            msg "$(t "Công cụ ghi nhận chế độ chỉ-Tailscale, nhưng thực tế CHƯA đúng: ${FW_LIVE_WHY}.

Hãy chọn mục 3 (Hoàn tác), rồi bật lại chế độ này." \
                     "Tailscale-only mode is recorded, but reality DIFFERS: ${FW_LIVE_WHY}.

Choose item 3 (Undo), then enable this mode again.")" 12 74
            return 1
        fi
        msg "$(t 'Chế độ chỉ-Tailscale ĐANG bật và rule Docker đang đồng bộ.' \
                 'Tailscale-only mode is ALREADY active and Docker firewall rules are synchronized.')" 9 72
        return
    fi
    [ -z "$TS_HOST" ] && { msg "$(t 'Chưa có tên máy MagicDNS — không thể xác minh HTTPS. Bật MagicDNS trước.' \
                                   'No MagicDNS hostname — HTTPS cannot be verified. Enable MagicDNS first.')" 9 74; return; }

    origin=$(ssh_origin)
    if [ "$origin" = local ]; then
        say_ok "$(t 'Bạn đang ngồi tại chính máy này' 'You are at the machine itself')"
    elif is_tailnet_addr "$origin"; then
        say_ok "$(t "Bạn đang kết nối qua Tailscale ($origin)" "You are connected via Tailscale ($origin)")"
    elif is_ip_literal "$origin"; then
        msg "$(t "Bạn đang SSH từ $origin — KHÔNG phải qua Tailscale.
Bật chế độ này sẽ NGẮT phiên của bạn ngay lập tức.

Hãy kết nối lại: ssh ${SUDO_USER:-user}@${TS_HOST}" \
                 "You are connected over SSH from $origin — NOT via Tailscale.
Enabling this mode would CUT your session immediately.

Reconnect with: ssh ${SUDO_USER:-user}@${TS_HOST}")" 14 76
        return 1
    else
        msg "$(t "Không xác định được bạn đang kết nối từ đâu.
Bật chế độ này có thể ngắt phiên của bạn, nên công cụ dừng lại.
Chưa có gì thay đổi.

Hãy làm một trong hai cách, rồi mở lại công cụ:
 • Vào bằng Tailscale: ssh ${SUDO_USER:-user}@${TS_HOST}
 • Ngồi tại máy, dùng màn hình và bàn phím của máy

Đang dùng tmux hoặc screen: hãy đóng các cửa sổ kết nối cũ trước." \
                 "Could not tell where you are connected from.
This mode might cut your session, so the tool stops here.
Nothing was changed.

Do one of these, then open the tool again:
 • Connect via Tailscale: ssh ${SUDO_USER:-user}@${TS_HOST}
 • Use the screen and keyboard of the machine itself

Using tmux or screen: detach old connections first.")" 19 76
        return 1
    fi

    foreign=$(foreign_firewall)
    if grep -qx firewalld <<< "$foreign"; then
        msg "$(t 'Máy đang dùng firewalld. Công cụ chỉ quản lý được UFW — dừng.' \
                 'This machine uses firewalld. This tool only manages UFW — stopping.')" 9 70
        return
    fi
    if [ -n "$foreign" ]; then
        msg "$(t "Phát hiện chain tường lửa không thuộc phạm vi rollback của izz-immich:
$(head -5 <<< "$foreign")

ĐÃ DỪNG. Hãy quản lý/xoá các rule ngoại lai bằng công cụ đã tạo chúng trước." \
                 "Firewall chains outside izz-immich's rollback scope were found:
$(head -5 <<< "$foreign")

STOPPED. Manage/remove those foreign rules with the tool that owns them first.")" 18 78
        return
    fi

    target=$(serve_root_target) || { msg "$(t 'Không rõ Tailscale đang mở những gì, vì nó không trả lời. Chưa thay đổi gì.' 'It is not known what Tailscale publishes: it does not answer. Nothing was changed.')" 9 72; return 1; }
    if [ -n "$target" ] && [ "$target" != "http://127.0.0.1:${port}" ]; then
        msg "$(t "Tailscale Serve ở đường dẫn gốc đang trỏ tới DỊCH VỤ KHÁC:
  $target
Gỡ mapping đó trước (Truy cập từ xa → Gỡ) rồi thử lại." \
                 "Tailscale Serve at the root path points to ANOTHER service:
  $target
Remove that mapping first (Remote access → Unpublish) and retry.")" 12 76
        return
    fi

    # This transaction recreates containers; refuse while nothing is changed yet.
    refuse_unsafe_db_start "$APP_DIR" || return 1

    # What this mode does NOT do must be said plainly: since Tailscale 1.64
    # tailscaled installs its own rule accepting everything on tailscale0
    # ahead of UFW (tailscale/tailscale#11717), so per-port UFW rules on that
    # interface have no effect. Restricting tailnet devices needs ACLs.
    rules=$(ufw_status | count_matches -E "ALLOW|DENY|REJECT|LIMIT")
    ask "$(t "CHẾ ĐỘ CHỈ TAILSCALE — một GIAO DỊCH:
 • Tường lửa: chặn mọi kết nối đến từ LAN/Internet
   (${rules} quy tắc UFW hiện có được lưu và khôi phục khi hoàn tác)
 • Immich: chỉ nghe 127.0.0.1 — kiểm tra bằng socket thật
 • Tailscale Serve: phục vụ Immich qua HTTPS, kiểm tra bằng /api/server/ping

ℹ️  Thiết bị TRONG tailnet vẫn vào được mọi dịch vụ trên máy — Tailscale tự
   mở giao diện tailscale0, UFW không chặn được. Muốn giới hạn, dùng ACL:
   https://login.tailscale.com/admin/acls

Tự HOÀN TÁC sau ${ROLLBACK_MIN} phút, hoặc khi khởi động lại, nếu chưa xác nhận.
Tiếp tục?" \
            "TAILSCALE-ONLY MODE — one TRANSACTION:
 • Firewall: block all inbound from the LAN/Internet
   (${rules} existing UFW rules are saved and restored on undo)
 • Immich: 127.0.0.1 only — verified on the real socket
 • Tailscale Serve: Immich over HTTPS, verified via /api/server/ping

ℹ️  Devices INSIDE your tailnet can still reach every service on this host —
   Tailscale opens tailscale0 itself and UFW cannot restrict it. To limit
   them, use ACLs: https://login.tailscale.com/admin/acls

Auto ROLLBACK in ${ROLLBACK_MIN} minutes, or at a reboot, unless confirmed.
Continue?")" 24 80 || return

    clear
    banner "$(t 'ÁP DỤNG GIAO DỊCH MẠNG' 'APPLYING NETWORK TRANSACTION')"
    # Snapshot MUST precede installing UFW; otherwise a machine that originally
    # had no UFW could never be returned to package-absent state.
    fw_snapshot || { say_bad "$(t 'Không chụp ĐẦY ĐỦ trạng thái hiện tại — huỷ, chưa thay đổi gì' 'Could not take a COMPLETE snapshot — aborting before any change')"; pause_return; return; }
    write_fw_rollback || { say_bad "$(t 'Không tạo được rollback script — huỷ, chưa thay đổi gì' 'Could not create the rollback script — aborting before any change')"; pause_return; return; }
    FW_TXN_ACTIVE=true
    if ! pkg_installed ufw; then
        if ! apt_install ufw; then
            say_bad "$(t 'Không cài được UFW — đang hoàn nguyên mọi thay đổi chuẩn bị' 'Could not install UFW — reverting preparation changes')"
            fw_rollback_now || true; pause_return; return
        fi
    fi
    if ! arm_deadman; then
        say_bad "$(t 'Không bật được dead-man — hoàn nguyên trước khi đổi rule mạng' 'Could not arm the dead-man switch — reverting before changing network rules')"
        fw_rollback_now || true; pause_return; return
    fi

    local failed=false why=""
    ufw --force reset >>"$LOG_FILE" 2>&1
    ufw default deny incoming >>"$LOG_FILE" 2>&1 || { failed=true; why="ufw default"; }
    ufw default allow outgoing >>"$LOG_FILE" 2>&1 || { failed=true; why="ufw default"; }
    ufw allow in on tailscale0 >>"$LOG_FILE" 2>&1 || { failed=true; why="ufw tailscale0"; }
    # Direct WireGuard connections (otherwise traffic falls back to relays).
    ufw allow 41641/udp >>"$LOG_FILE" 2>&1 || { failed=true; why="ufw 41641"; }
    ufw --force enable >>"$LOG_FILE" 2>&1 || { failed=true; why="ufw enable"; }
    if [ "$failed" = false ]; then install_ufw_docker || { failed=true; why="ufw-docker"; }; fi

    if [ "$failed" = false ]; then
        if ! apply_port_binding "${APP_DIR}/docker-compose.yml" "$port" "127.0.0.1:"; then
            failed=true
            why="$(t 'không đổi được cổng trong docker-compose.yml (cú pháp dài/biến?) — hãy tự đặt host_ip: 127.0.0.1' \
                     'could not change the port in docker-compose.yml (long syntax/variables?) — set host_ip: 127.0.0.1 yourself')"
        elif ! db_start_state "$APP_DIR"; then
            failed=true; why="$(t 'không thấy database hoặc ổ dữ liệu' 'the database or the data disk is missing'): $DB_STATE_AT"
        elif ! (cd "$APP_DIR" && docker compose config >/dev/null 2>&1 && docker compose up -d >>"$LOG_FILE" 2>&1); then
            failed=true; why="docker compose up"
        elif ! install_ufw_docker; then
            # compose up may create/recreate a Docker network after the first
            # ufw-docker install; refresh rules against the final subnet set.
            failed=true; why="ufw-docker subnet refresh"
        else
            sleep 3
            # Ground truth: the actual listening socket, not the file.
            if port_is_loopback_only "$port"; then
                say_ok "$(t "Đã kiểm tra socket: Immich chỉ nghe 127.0.0.1:${port}" "Socket verified: Immich listens on 127.0.0.1:${port} only")"
            else
                failed=true; why="$(t "cổng $port vẫn mở ra ngoài loopback" "port $port still listens beyond loopback")"
            fi
        fi
    fi

    if [ "$failed" = false ]; then
        if [ -z "$target" ]; then
            # Without HTTPS in the tailnet it waits for a click nobody is told about.
            if quick 60 tailscale serve --bg "$port" >>"$LOG_FILE" 2>&1; then echo yes > "$FW_SNAP/serve-added"
            else
                failed=true; why="tailscale serve"
                # Cut off, yet it may have taken effect: then the way back must remove it.
                [ "$(serve_root_target)" = "http://127.0.0.1:${port}" ] && echo yes > "$FW_SNAP/serve-added"
            fi
        fi
        sleep 3
        if [ "$failed" = false ]; then
            [ "$(serve_root_target)" = "http://127.0.0.1:${port}" ] || { failed=true; why="serve mapping"; }
            immich_http_ok "https://${TS_HOST}" 15 || { failed=true; why="$(t 'Immich không trả lời qua HTTPS' 'Immich does not answer over HTTPS')"; }
        fi
    fi

    if [ "$failed" = true ]; then
        say_bad "$(t 'Bước thất bại' 'Failed step'): $why"
        say_bad "$(t 'Hoàn tác TOÀN BỘ ngay' 'Rolling back EVERYTHING now')"
        fw_rollback_now
        pause_return; return
    fi

    echo ""
    if ask "$(t "KIỂM TRA NGAY — còn ${ROLLBACK_MIN} phút

Từ MỘT THIẾT BỊ KHÁC trong tailnet, thử:
  ssh ${SUDO_USER:-user}@${TS_HOST}
  https://${TS_HOST}

CẢ HAI đều vào được?  (No → hoàn tác ngay)" \
                "TEST NOW — ${ROLLBACK_MIN} minutes remaining

From ANOTHER DEVICE in your tailnet, try:
  ssh ${SUDO_USER:-user}@${TS_HOST}
  https://${TS_HOST}

Do BOTH work?  (No → roll back now)")" 17 76; then
        if fw_confirm_keep "$port"; then
            say_ok "$(t 'Đã giữ cấu hình và bật đồng bộ rule khi Docker network thay đổi. Bản chụp trạng thái cũ được giữ cho lần hoàn tác sau.' \
                        'Configuration kept; Docker-network firewall rules will be refreshed automatically. The original snapshot is kept for a later undo.')"
        fi
    else
        fw_rollback_now
    fi
    pause_return
}

module_security() {
    local port c
    port=$(get_current_port "$APP_DIR")
    c=$(whiptail --backtitle "$BACKTITLE" --title "$(t 'BẢO MẬT MẠNG' 'NETWORK SECURITY')" \
        --menu "Tailscale: ${TS_IP}  |  Immich: :${port}  |  $(t 'chế độ' 'mode'): $(fw_mode_label)\n\n$(footer_msg)" 20 80 5 \
        "1" "👁  $(t 'Xem trạng thái (không sửa gì)' 'Show status (read-only)')" \
        "2" "🔒 $(t 'Chỉ cho truy cập qua Tailscale' 'Allow access only via Tailscale')" \
        "3" "↩️  $(t 'Hoàn tác về trạng thái trước đó' 'Undo — restore the previous state')" \
        "4" "🛡  $(t 'Bật cập nhật bảo mật tự động' 'Enable automatic security updates')" \
        "5" "📦 $(t 'Xem pin ufw-docker' 'Show ufw-docker pin')" 3>&1 1>&2 2>&3) || return
    case "$c" in
      1) clear; banner "$(t 'TRẠNG THÁI BẢO MẬT' 'SECURITY STATUS')"
         echo "$(t 'Bạn đang kết nối từ' 'You are connected from'): $(origin_label "$(ssh_origin)")"
         echo ""
         ss -Htlnp 2>/dev/null | grep -E ":(22|${port}|3000|8888) " || say_info "—"
         port_is_loopback_only "$port" && say_ok "$(t 'Immich chỉ nghe loopback' 'Immich listens on loopback only')"
         port_is_lan_open "$port" && say_warn "$(t 'Immich mở ra LAN' 'Immich is open to the LAN')"
         echo ""
         ufw_status verbose || say_info "$(t 'Chưa cài ufw' 'ufw not installed')"
         echo ""
         quick 10 tailscale serve status 2>/dev/null
         echo ""
         echo "$(t 'Chế độ mạng' 'Network mode'): $(fw_mode_label)"
         [ -s "$FW_DEADMAN_LAST" ] && [ "$(deadman_last result)" = ok ] && say_info "$(fw_undone_text)"
         pause_return ;;
      2) run_locked security_tailscale_only ;;
      3) clear
         if [ -f "$FW_SNAP/compose.yml" ] && [ -x "$FW_ROLLBACK_SCRIPT" ]; then
            if run_locked fw_rollback_now; then
                state_set FW_MODE "" || say_warn "$(t 'Mạng đã hoàn tác nhưng không xoá được cờ trạng thái.' \
                                                      'Network was restored but the state flag could not be cleared.')"
            fi
         elif fw_undone_by_timer && [ "$(state_get FW_MODE)" != tailscale-only ]; then
            say_info "$(fw_undone_text) $(t 'Không còn gì để hoàn tác.' 'There is nothing left to undo.')"
         else
            say_bad "$(t 'Không có snapshot mạng hợp lệ — TỪ CHỐI tự tắt UFW hoặc sửa Compose vì không biết trạng thái gốc.' \
                         'No valid network snapshot exists — REFUSING to disable UFW or edit Compose because the original state is unknown.')"
            say_info "$(t 'Hãy kiểm tra thủ công: ufw status, docker compose và tailscale serve status.' \
                          'Inspect manually: ufw status, docker compose, and tailscale serve status.')"
         fi
         pause_return ;;
      4) clear
         if apt_install unattended-upgrades && dpkg-reconfigure -f noninteractive unattended-upgrades; then say_ok "unattended-upgrades"; fi
         pause_return ;;
      5) clear
         echo "ufw-docker commit: $UFW_DOCKER_COMMIT"
         echo "URL: $UFW_DOCKER_URL"
         echo "SHA-256: $UFW_DOCKER_SHA256"
         say_info "$(t 'Pin chỉ thay đổi khi phát hành bản izz-immich mới.' 'The pin changes only in a new izz-immich release.')"
         pause_return ;;
    esac
}

# =============================================================================
#  MODULE: IMMICH UPDATE
#
#  Repair/Reinstall preserve the installed version. Update is the ONLY managed
#  workflow that intentionally moves Immich to a newer version.
#
#  Upstream does not support downgrade and a new server may migrate PostgreSQL.
#  Therefore TARGET is pinned immediately BEFORE target containers are started
#  (after a verified backup and successful image pull). If verification fails,
#  the target pin and recovery marker remain so later Repair cannot downgrade.
# =============================================================================

update_backup_set_valid() {
    local set="$1" expect_ver="$2" base man v db lib cfg root
    root=$(realpath -m "${BACKUP_MOUNT}/sets")
    [ "$(realpath -m "$(dirname "$set")")" = "$root" ] || return 1
    base=$(basename "$set")
    [[ "$base" =~ ^[0-9]{8}-[0-9]{6}$ ]] || return 1
    man="$set/manifest"
    [ -f "$set/immich-db.sql.gz" ] && [ -f "$set/config/.env" ] \
      && [ -f "$set/config/docker-compose.yml" ] && [ -f "$man" ] || return 1
    gzip -t "$set/immich-db.sql.gz" >/dev/null 2>&1 || return 1
    db=$(grep -m1 '^db=' "$man" 2>/dev/null | cut -d= -f2-)
    lib=$(grep -m1 '^library=' "$man" 2>/dev/null | cut -d= -f2-)
    cfg=$(grep -m1 '^config=' "$man" 2>/dev/null | cut -d= -f2-)
    [ "$db" = ok ] && [ "$lib" = ok ] && [ "$cfg" = ok ] || return 1
    v=$(grep -m1 '^immich_version=' "$man" 2>/dev/null | cut -d= -f2-)
    [[ "$v" == v* ]] || v="v${v}"
    [ "$v" = "$expect_ver" ]
}

update_preupgrade_backup() {
    local current="$1" uuid mounted start rc result set ts stat_uuid
    UPDATE_BACKUP_SET=""
    [ -x /usr/local/bin/izz-immich-backup.sh ] || {
        msg "$(t 'Chưa thiết lập sao lưu. Update Immich yêu cầu một bản sao lưu đầy đủ ngay trước khi nâng cấp.

Hãy vào Sao lưu & khôi phục → Thiết lập sao lưu hằng ngày trước.' \
                 'Backup is not configured. Immich Update requires a complete fresh backup immediately before upgrading.

Open Backup & restore → Set up daily backup first.')" 13 78
        return 1
    }
    uuid=$(state_get BACKUP_UUID)
    mounted=$(findmnt -no UUID "$BACKUP_MOUNT" 2>/dev/null || true)
    if [ -z "$uuid" ] || [ "$mounted" != "$uuid" ]; then
        msg "$(t 'Ổ sao lưu không được mount đúng UUID — từ chối nâng cấp.' \
                 'The backup disk is not mounted with the expected UUID — update refused.')" 9 72
        return 1
    fi

    clear
    banner "$(t 'BACKUP TRƯỚC KHI NÂNG CẤP' 'PRE-UPGRADE BACKUP')"
    say_info "$(t 'Bắt buộc tạo một recovery point mới và đầy đủ trước khi chạy database migration.' \
                  'A fresh, complete recovery point is required before any database migration can run.')"
    start=$(date +%s)
    backup_run_now; rc=$?
    [ "$rc" -eq 0 ] || return 1

    result=$(backup_status_get result)
    set=$(backup_status_get set)
    ts=$(to_int "$(backup_status_get time)")
    stat_uuid=$(backup_status_get uuid)
    if [ "$result" != ok ] || [ "$stat_uuid" != "$uuid" ] || [ "$ts" -lt "$start" ] \
       || ! [[ "$set" =~ ^[0-9]{8}-[0-9]{6}$ ]]; then
        say_bad "$(t 'Không chứng minh được một backup OK vừa được tạo — dừng nâng cấp.' \
                     'Could not prove that a fresh OK backup was just created — update stopped.')"
        return 1
    fi

    UPDATE_BACKUP_SET="${BACKUP_MOUNT}/sets/${set}"
    if ! update_backup_set_valid "$UPDATE_BACKUP_SET" "$current"; then
        say_bad "$(t 'Recovery point vừa tạo không khớp đầy đủ với phiên bản đang chạy — dừng.' \
                     'The newly created recovery point does not fully match the running version — stopped.')"
        UPDATE_BACKUP_SET=""
        return 1
    fi
    say_ok "$(t 'Recovery point trước nâng cấp' 'Pre-upgrade recovery point'): $UPDATE_BACKUP_SET"
    return 0
}

update_finish_state() {
    local from="$1" target="$2" set="$3"
    state_write_pairs \
        UPDATE_IN_PROGRESS "" UPDATE_STAGE "" UPDATE_FROM_VERSION "" \
        UPDATE_TARGET_VERSION "" UPDATE_BACKUP_SET "" \
        LAST_UPDATE_FROM "$from" LAST_UPDATE_TO "$target" \
        LAST_UPDATE_BACKUP_SET "$set" LAST_UPDATE_TIME "$(date +%s)"
}

update_confirm() {
    local current="$1" target="$2" set="$3" cmaj tmaj ans i
    cmaj="${current#v}"; cmaj="${cmaj%%.*}"
    tmaj="${target#v}";  tmaj="${tmaj%%.*}"
    clear
    banner "$(t 'CẬP NHẬT IMMICH' 'UPDATE IMMICH')"
    echo ""
    echo "  $(t 'Hiện tại' 'Current'):  $current"
    echo "  $(t 'Mục tiêu' 'Target'):   $target"
    echo "  $(t 'Backup' 'Backup'):     $set"
    echo ""
    echo "  $(t 'Release notes' 'Release notes'): ${IMMICH_UPSTREAM_REPO}/releases/tag/${target}"
    echo "  $(t 'Hướng dẫn chính thức' 'Official guide'): https://docs.immich.app/install/upgrading/"
    echo ""
    if [ "$cmaj" != "$tmaj" ]; then
        say_warn "$(t 'ĐÂY LÀ NÂNG CẤP MAJOR — phải đọc breaking changes trước khi tiếp tục.' \
                      'THIS IS A MAJOR UPGRADE — read all breaking changes before continuing.')"
        echo ""
    fi
    say_warn "$(t 'Database migration có thể là một chiều. izz-immich sẽ KHÔNG tự downgrade nếu bản mới lỗi.' \
                  'Database migrations may be one-way. izz-immich will NOT auto-downgrade if the new version fails.')"
    say_info "$(t 'Nên cập nhật ứng dụng Immich trên điện thoại trước khi nâng server.' \
                  'Update Immich mobile clients before upgrading the server.')"
    echo ""
    if ! ask "$(t 'Bạn đã đọc release notes/breaking changes và muốn tiếp tục?' \
                  'Have you read the release notes/breaking changes and want to continue?')" 10 76; then
        return 1
    fi
    clear
    echo "$(t 'Gõ chính xác phiên bản mục tiêu để xác nhận:' 'Type the exact target version to confirm:')"
    read -rp "  ${target}: " ans < /dev/tty
    [ "$ans" = "$target" ] || { say_bad "$(t 'Không khớp — HUỶ' 'Mismatch — CANCELLED')"; return 1; }
    for i in 5 4 3 2 1; do
        printf "\r  $(t 'Bắt đầu sau %s giây... (Ctrl+C để huỷ) ' 'Starting in %s seconds... (Ctrl+C to cancel) ')" "$i"
        sleep 1
    done
    echo ""
    return 0
}

update_apply() {
    local current="$1" target="$2" set="$3" now port actual
    now=$(get_running_version "$APP_DIR" 2>/dev/null) || now=""
    if [ "$now" != "$current" ]; then
        say_bad "$(t "Phiên bản đang chạy đã thay đổi ($current → ${now:-?}) trước khi lấy operation lock — dừng." \
                     "The running version changed ($current → ${now:-?}) before the operation lock was acquired — stopped.")"
        return 1
    fi
    if ! update_backup_set_valid "$set" "$current"; then
        say_bad "$(t 'Recovery point không còn hợp lệ — dừng trước khi thay đổi hệ thống.' \
                     'The recovery point is no longer valid — stopped before changing the system.')"
        return 1
    fi

    port=$(get_current_port "$APP_DIR")
    if ! (cd "$APP_DIR" && IMMICH_VERSION="$target" docker compose config >/dev/null 2>&1); then
        say_bad "$(t 'Compose hiện tại không resolve được với phiên bản mục tiêu — dừng.' \
                     'The current Compose graph does not resolve with the target version — stopped.')"
        return 1
    fi

    clear
    banner "$(t 'TẢI PHIÊN BẢN MỤC TIÊU' 'PULL TARGET VERSION')"
    IMMICH_VERSION="$target" pull_guarded "$APP_DIR" || {
        say_bad "$(t 'Pull thất bại — phiên bản đang chạy và .env chưa thay đổi.' \
                     'Pull failed — the running version and .env are unchanged.')"
        return 1
    }
    # A download can take long: is the database still where it was?
    refuse_unsafe_db_start "$APP_DIR" || return 1

    state_write_pairs \
        UPDATE_IN_PROGRESS "1" UPDATE_STAGE "prepared" \
        UPDATE_FROM_VERSION "$current" UPDATE_TARGET_VERSION "$target" \
        UPDATE_BACKUP_SET "$set" || {
            say_bad "$(t 'Không lưu được recovery marker — từ chối khởi động phiên bản mới.' \
                         'Could not persist the recovery marker — refusing to start the new version.')"
            return 1
        }

    # Persist TARGET immediately before the first potentially migrating start.
    if ! env_set IMMICH_VERSION "$target" "${APP_DIR}/.env"; then
        state_write_pairs UPDATE_IN_PROGRESS "" UPDATE_STAGE "" UPDATE_FROM_VERSION "" \
                          UPDATE_TARGET_VERSION "" UPDATE_BACKUP_SET "" || true
        say_bad "$(t 'Không ghi được target pin — phiên bản mới CHƯA được khởi động.' \
                     'Could not persist the target pin — the new version was NOT started.')"
        return 1
    fi

    state_set UPDATE_STAGE "starting" || true
    clear
    banner "$(t 'NÂNG CẤP & DATABASE MIGRATION' 'UPGRADE & DATABASE MIGRATION')"
    if ! (cd "$APP_DIR" && docker compose up -d) >>"$LOG_FILE" 2>&1; then
        say_bad "$(t 'docker compose up thất bại. KHÔNG tự downgrade.' \
                     'docker compose up failed. No automatic downgrade will be attempted.')"
    else
        firewall_sync_after_compose || true
        state_set UPDATE_STAGE "verifying" || true
        if verify_immich "$APP_DIR" "$port"; then
            actual=$(get_running_version "$APP_DIR" 2>/dev/null) || actual=""
            if [ "$actual" = "$target" ]; then
                if update_finish_state "$current" "$target" "$set"; then
                    msg "$(t "✅ CẬP NHẬT IMMICH THÀNH CÔNG

$current  →  $target

Recovery point trước nâng cấp:
$set" \
                             "✅ IMMICH UPDATE VERIFIED

$current  →  $target

Pre-upgrade recovery point:
$set")" 14 78
                    return 0
                fi
                say_warn "$(t 'Immich đã nâng cấp thành công nhưng không ghi được trạng thái hoàn tất. Target pin vẫn an toàn.' \
                              'Immich upgraded successfully but completion state could not be written. The target pin remains safe.')"
                return 1
            fi
            say_bad "$(t "Immich phản hồi nhưng image thực chạy là '${actual:-?}', không phải '$target'." \
                         "Immich responds, but the running image is '${actual:-?}', not '$target'.")"
        fi
    fi

    state_set UPDATE_STAGE "verify_failed" || true
    msg "$(t "⚠️ NÂNG CẤP CHƯA ĐƯỢC XÁC MINH

Target $target vẫn được GHIM có chủ đích để tránh downgrade database.

KHÔNG đổi IMMICH_VERSION về $current và không chạy image cũ.

Bạn có thể:
1. chạy Sửa lỗi / Repair — nó sẽ GIỮ target $target; hoặc
2. nếu cần quay lại, dùng Sao lưu & khôi phục với recovery point:
$set

Xem log:
$LOG_FILE" \
             "⚠️ UPDATE NOT VERIFIED

Target $target remains PINNED intentionally to avoid a database downgrade.

DO NOT change IMMICH_VERSION back to $current or start the old image.

You can:
1. run Repair — it will KEEP target $target; or
2. if rollback is required, use Backup & restore with recovery point:
$set

Log:
$LOG_FILE")" 22 82
    return 1
}

module_update() {
    [ -f "${APP_DIR}/.env" ] || {
        msg "$(t 'Chưa cài Immich' 'Immich is not installed')" 8 60
        return 1
    }
    refuse_if_restore_interrupted || return 1
    refuse_unsafe_db_start "$APP_DIR" || return 1

    # A database move that was cut off: finish it or go back, before anything else.
    if [ "$(state_get PG19_IN_PROGRESS)" = 1 ]; then pg19_upgrade; return; fi

    if [ "$(state_get UPDATE_IN_PROGRESS)" = "1" ]; then
        local ut ub us
        ut=$(state_get UPDATE_TARGET_VERSION)
        ub=$(state_get UPDATE_BACKUP_SET)
        us=$(state_get UPDATE_STAGE)
        msg "$(t "Có một lần Update chưa hoàn tất/xác minh.

Target đang giữ: ${ut:-?}
Giai đoạn: ${us:-?}
Recovery point: ${ub:-?}

Để tránh downgrade database, không bắt đầu Update mới.
Hãy chạy Sửa lỗi / Repair trước; nếu cần quay lại, dùng Backup & Restore." \
                 "A previous Update is incomplete/unverified.

Pinned target: ${ut:-?}
Stage: ${us:-?}
Recovery point: ${ub:-?}

To avoid a database downgrade, a new Update will not start.
Run Repair first; if rollback is required, use Backup & Restore.")" 18 82
        return 1
    fi

    clear
    banner "$(t 'KIỂM TRA CẬP NHẬT IMMICH' 'CHECK IMMICH UPDATE')"
    verify_docker || { pause_return; return 1; }

    local current latest relation choice target input_ver
    current=$(get_running_version "$APP_DIR" 2>/dev/null) || current=""
    if ! is_exact_immich_version "$current"; then
        msg "$(t 'Không xác định được chính xác phiên bản Immich đang chạy. Update từ chối đoán phiên bản — hãy sửa hệ thống trước.' \
                 'Could not determine the exact running Immich version. Update refuses to guess — repair the installation first.')" 11 78
        return 1
    fi
    if ! immich_service_state "$APP_DIR" || ! immich_http_ok "http://127.0.0.1:$(get_current_port "$APP_DIR")" 5; then
        msg "$(t 'Immich hiện chưa khỏe/không phản hồi. Hãy dùng Sửa lỗi trước khi nâng cấp.' \
                 'Immich is not currently healthy/responding. Run Repair before upgrading.')" 10 76
        return 1
    fi

    local cmaj nmaj next=""
    cmaj=$(immich_major "$current")
    if [ "$cmaj" -gt "$IMMICH_MAX_MAJOR" ]; then
        msg "$(t "Bạn đang chạy Immich $current. Bản izz-immich này mới được thử tới Immich v${IMMICH_MAX_MAJOR}, nên không cập nhật giúp được.

Hãy cập nhật izz-immich, hoặc làm theo hướng dẫn chính thức:
https://docs.immich.app/install/upgrading/" \
                 "You are running Immich $current. This izz-immich release is only tested up to Immich v${IMMICH_MAX_MAJOR} and cannot update it.

Update izz-immich, or follow the official guide:
https://docs.immich.app/install/upgrading/")" 13 78
        return 1
    fi

    say_info "$(t 'Đang tìm phiên bản mới...' 'Looking for new versions...')"
    latest=$(immich_latest_in_major "$cmaj") || latest=""
    # The move to v4 starts from v3 only: anything older goes to v3 first.
    nmaj=$IMMICH_MAX_MAJOR; [ "$cmaj" -ge 3 ] || nmaj=3
    [ "$cmaj" -lt "$nmaj" ] && { next=$(immich_latest_in_major "$nmaj") || next=""; }
    local -a items=()
    # Never recommend a version without the known security fix: all of v2 lacks it.
    local note floor_note=""
    if [ -n "$latest" ]; then
        if has_security_floor "$latest"; then note="$(t '(nên chọn)' '(recommended)')"
        else note="$(t '(CHƯA có bản vá bảo mật)' '(NO security fix)')"; fi
        items+=("1" "$(t "Bản mới nhất của Immich v${cmaj}: $latest" "Newest Immich v${cmaj}: $latest") $note")
    fi
    if [ -n "$next" ]; then
        if has_security_floor "$next"; then note="$(t '(CÓ bản vá, đọc kỹ thay đổi)' '(HAS the fix, read the changes)')"
        else note="$(t '(CHƯA có bản vá bảo mật)' '(NO security fix)')"; fi
        items+=("3" "$(t "Lên thế hệ mới v${nmaj}: $next" "Next generation v${nmaj}: $next") $note")
    fi
    has_security_floor "$current" || floor_note="$(t "Bản vá lỗi bảo mật nghiêm trọng chỉ có từ $IMMICH_SECURITY_FLOOR trở lên." \
                                                    "Only $IMMICH_SECURITY_FLOOR and later have the critical security fix.")
"
    items+=("2" "$(t 'Nhập một phiên bản stable cụ thể' 'Enter an exact stable version')")
    local pgm; pgm=$(v4_pg_major) || pgm=""
    [ "$cmaj" -ge 4 ] && [ "${pgm:-99}" -lt 19 ] \
        && items+=("4" "$(t "Nâng database từ PostgreSQL $pgm lên 19 (không bắt buộc)" "Move the database from PostgreSQL $pgm to 19 (optional)")")

    choice=$(whiptail --backtitle "$BACKTITLE" --title "$(t 'CẬP NHẬT IMMICH' 'UPDATE IMMICH')" \
        --menu "$(t "Đang chạy: $current
${floor_note}
Chỉ nhận phiên bản chính xác dạng v3.4.3.
Immich v$((IMMICH_MAX_MAJOR + 1)) trở lên CHƯA được hỗ trợ trong bản izz-immich này." \
                    "Running: $current
${floor_note}
Only an exact version such as v3.4.3 is accepted.
Immich v$((IMMICH_MAX_MAJOR + 1)) and later are NOT supported by this izz-immich release.")\n\n$(footer_msg)" 20 82 $((${#items[@]} / 2)) \
        "${items[@]}" 3>&1 1>&2 2>&3) || return

    case "$choice" in
        1)
            [ -n "$latest" ] || {
                msg "$(t 'Không lấy được danh sách phiên bản từ GitHub.' \
                         'Could not read the version list from GitHub.')" 9 70
                return 1
            }
            target="$latest"
            ;;
        3) target="$next" ;;
        4) pg19_upgrade; return ;;
        2)
            input_ver=$(whiptail --backtitle "$BACKTITLE" --title "$(t 'PHIÊN BẢN MỤC TIÊU' 'TARGET VERSION')" \
                --inputbox "$(t 'Nhập ví dụ: v3.4.3' 'Example: v3.4.3')\n\n$(footer_msg)" 11 70 "" 3>&1 1>&2 2>&3) || return
            target="$input_ver"; [[ "$target" == v* ]] || target="v${target}"
            ;;
        *) return ;;
    esac

    if ! is_stable_immich_version "$target"; then
        msg "$(t "Phiên bản không hợp lệ: $target
Chỉ chấp nhận stable vMAJOR.MINOR.PATCH." \
                 "Invalid version: $target
Only stable vMAJOR.MINOR.PATCH is accepted.")" 10 72
        return 1
    fi
    if [ "$(immich_major "$target")" -gt "$IMMICH_MAX_MAJOR" ]; then
        msg "$(t "Chưa hỗ trợ lên $target.

Một thế hệ Immich mới có thể đổi cấu hình và database mà không quay lại được. Bản izz-immich này chưa được thử với Immich v$((IMMICH_MAX_MAJOR + 1)) nên dừng lại để bảo vệ dữ liệu của bạn." \
                 "Updating to $target is not supported yet.

A new generation of Immich may change the configuration and the database, with no way back. This izz-immich release has not been tested with Immich v$((IMMICH_MAX_MAJOR + 1)) and stops to protect your data.")" 14 78
        return 1
    fi
    if ! immich_release_exists "$target"; then
        msg "$(t "Không xác minh được release $target trên GitHub — dừng." \
                 "Could not verify release $target on GitHub — stopped.")" 9 72
        return 1
    fi

    relation=$(version_target_relation "$current" "$target")
    case "$relation" in
        newer) ;;
        same)
            msg "$(t "Bạn đang chạy đúng $target — không cần cập nhật." \
                     "You are already running $target — no update is needed.")" 9 70
            return 0 ;;
        older)
            msg "$(t "Target $target cũ hơn $current. Downgrade Immich không được hỗ trợ — từ chối." \
                     "Target $target is older than $current. Immich downgrades are unsupported — refused.")" 10 76
            return 1 ;;
        *)
            msg "$(t 'Không so sánh được phiên bản — dừng.' 'Could not compare versions — stopped.')" 9 68
            return 1 ;;
    esac

    say_info "$(t 'Release notes' 'Release notes'): ${IMMICH_UPSTREAM_REPO}/releases/tag/${target}"
    echo ""
    # v4 needs Compose changes and a tested backup: never through update_apply.
    if v4_is_move "$current" "$target"; then v4_upgrade "$current" "$target"; return; fi

    update_preupgrade_backup "$current" || { pause_return; return 1; }
    update_confirm "$current" "$target" "$UPDATE_BACKUP_SET" || return 1

    # backup_run_now holds OP_LOCK for the backup. After it completes, acquire
    # OP_LOCK for mutation and revalidate version + recovery point under lock.
    run_locked update_apply "$current" "$target" "$UPDATE_BACKUP_SET"
    local rc=$?
    pause_return
    return "$rc"
}

# =============================================================================
#  MODULE: REPAIR
# =============================================================================
pin_running_version() {
    local rv
    if rv=$(get_running_version); then
        if env_set IMMICH_VERSION "$rv" "${APP_DIR}/.env"; then
            say_ok "$(t 'Đã ghim' 'Pinned'): $rv"; return 0
        fi
        say_bad "$(t 'Ghim thất bại' 'Pinning failed')"; return 1
    fi
    say_warn "$(t 'Không đọc được phiên bản hợp lệ đang chạy — không ghim' 'Could not read a valid running version — not pinning')"
    return 1
}

module_repair() {
    local resume="${1:-}" DB_NEW_OK=""
    refuse_unmounted_data "$APP_DIR" || return 1       # .env itself may be on that disk
    [ -f "${APP_DIR}/.env" ] || { msg "$(t 'Không có .env — dùng Cài đặt lần đầu' 'No .env — use Initial Setup')" 9 70; return; }
    # Recreating containers on an empty database directory would initialise a
    # NEW database. Return to the old one first, or stop.
    if restore_interrupted; then restore_recover_interrupted; return; fi
    # Starting the daemon also starts containers by their restart policy, so the
    # files are checked before it. Only a named volume needs Docker for an answer.
    if ! db_start_state "$APP_DIR" && ! { [ "$DB_STATE" = unknown ] && [ -n "$DB_STATE_AT" ]; }; then
        refuse_unsafe_db_start "$APP_DIR" ask || return 1
    fi
    ensure_docker_running || true      # not installed / broken: install_docker_ce below decides
    refuse_unsafe_db_start "$APP_DIR" ask || return 1
    # The installed version is read from the container, so a Docker that does
    # not start must be dealt with before anything is decided about versions.
    if ! chk_docker_ok; then
        [ "$resume" = "resume" ] || ask "$(t 'Docker không chạy được nên Immich cũng dừng.

Kiểm tra Docker bây giờ? Chỉ khi gói Docker bị thiếu hoặc hỏng thì mới cài lại. Ảnh và database không bị đụng tới.' \
            'Docker does not run, so Immich is down too.

Check Docker now? It is reinstalled only when its packages are missing or damaged. Photos and the database are not touched.')" 12 76 || return 1
        clear
        install_docker_ce || { msg "$(t 'Docker vẫn lỗi' 'Docker still broken')\n\n${DOCKER_WHY:-$LOG_FILE}" 15 76; pause_return; return 1; }
    fi
    local port cur_ver env_ver running_ver upd=false upd_target upd_from upd_set actual
    port=$(get_current_port "$APP_DIR")
    env_ver=$(env_get IMMICH_VERSION "${APP_DIR}/.env"); env_ver="${env_ver:-}"
    running_ver=$(get_running_version "$APP_DIR" 2>/dev/null) || running_ver=""

    if [ "$(state_get UPDATE_IN_PROGRESS)" = "1" ]; then
        upd=true
        upd_target=$(state_get UPDATE_TARGET_VERSION)
        upd_from=$(state_get UPDATE_FROM_VERSION)
        upd_set=$(state_get UPDATE_BACKUP_SET)
        if ! is_exact_immich_version "$upd_target"; then
            msg "$(t 'Recovery marker của Update bị thiếu target version hợp lệ — từ chối Repair tự động.' \
                     'The Update recovery marker has no valid target version — automatic Repair refused.')" 11 78
            return 1
        fi
        cur_ver="$upd_target"
        if [ "$env_ver" != "$cur_ver" ]; then
            env_set IMMICH_VERSION "$cur_ver" "${APP_DIR}/.env" || {
                msg "$(t 'Không ghim lại được target của Update — dừng.' \
                         'Could not restore the Update target pin — stopped.')" 9 72
                return 1
            }
        fi
        say_warn "$(t "Update trước chưa được xác minh. Repair sẽ CHỈ dùng target $cur_ver; không downgrade." \
                      "The previous Update is unverified. Repair will use ONLY target $cur_ver; no downgrade.")"
    elif is_exact_immich_version "$running_ver"; then
        cur_ver="$running_ver"
        if [ "$env_ver" != "$cur_ver" ]; then
            env_set IMMICH_VERSION "$cur_ver" "${APP_DIR}/.env" || {
                msg "$(t 'Không ghim được phiên bản container hiện tại — Repair dừng để tránh đổi phiên bản.' \
                         'Could not pin the existing container version — Repair stopped to avoid a version change.')" 11 78
                return 1
            }
            say_ok "$(t 'Repair đã ghim phiên bản hiện tại' 'Repair pinned the existing version'): $cur_ver"
        fi
    elif is_exact_immich_version "$env_ver"; then
        cur_ver="$env_ver"
    else
        msg "$(t "Không xác định được một phiên bản Immich CHÍNH XÁC để Repair.

.env hiện là: ${env_ver:-<trống>}
Không có container có version label hợp lệ.

Repair không còn được phép pull moving tag vì có thể vô tình nâng cấp database.
Hãy khôi phục version pin chính xác hoặc kiểm tra thủ công." \
                 "Could not determine an EXACT Immich version for Repair.

.env currently contains: ${env_ver:-<empty>}
No existing container has a valid version label.

Repair is no longer allowed to pull a moving tag because that could implicitly upgrade the database.
Restore an exact version pin or inspect the deployment manually.")" 18 82
        return 1
    fi

    if [ "$resume" != "resume" ]; then
        ask "$(t "SỬA LỖI

Thư mục: $APP_DIR   Cổng: $port   Phiên bản GIỮ NGUYÊN: $cur_ver

Sẽ: kiểm tra Docker → driver GPU → cấu hình tăng tốc
→ tải/tạo lại đúng $cur_ver. Dữ liệu GIỮ NGUYÊN.

Repair KHÔNG thực hiện nâng cấp Immich.

Tiếp tục?" \
                "REPAIR

Directory: $APP_DIR   Port: $port   Version PRESERVED: $cur_ver

Will: check Docker → GPU driver → acceleration config
→ pull/recreate exactly $cur_ver. Data is PRESERVED.

Repair does NOT upgrade Immich.

Continue?")" 20 80 || return
    fi

    clear
    install_docker_ce || { msg "$(t 'Docker vẫn lỗi' 'Docker still broken')" 9 66; pause_return; return; }
    if [ "$GPU_TYPE" = "NVIDIA" ] && ! verify_nvidia; then
        if install_nvidia_stack; then
            set_pending repair || { pause_return; return 1; }
            msg "$(t 'Đã cài lại driver — CẦN KHỞI ĐỘNG LẠI. Sau đó chọn mục R: Tiếp tục.' \
                      'Driver reinstalled — REBOOT REQUIRED. Then choose item R: Resume.')" 10 76
            pause_return; return
        fi
    fi
    [ "$GPU_READY" = true ] && apply_hwaccel "$APP_DIR"

    banner "$(t 'TÁI TẠO CONTAINER' 'RECREATING CONTAINERS')"
    cd "$APP_DIR" || return
    IMMICH_VERSION="$cur_ver" pull_guarded "$APP_DIR" || {
        msg "$(t 'Tải đúng phiên bản hiện tại thất bại — container giữ nguyên' \
                 'Pulling the exact current version failed — containers left unchanged')" 9 74
        pause_return; return
    }
    refuse_unsafe_db_start "$APP_DIR" ask || return 1  # the download may have taken long
    IMMICH_VERSION="$cur_ver" docker compose up -d --force-recreate
    firewall_sync_after_compose || true
    if verify_immich "$APP_DIR" "$port"; then
        actual=$(get_running_version "$APP_DIR" 2>/dev/null) || actual=""
        if [ "$actual" != "$cur_ver" ]; then
            msg "$(t "Repair phản hồi nhưng version thực tế '${actual:-?}' không khớp '$cur_ver'." \
                     "Repair responds, but actual version '${actual:-?}' does not match '$cur_ver'.")" 10 76
            pause_return; return 1
        fi
        [ "$(state_get PENDING_WORKFLOW)" = "repair" ] && clear_pending
        if [ "$upd" = true ]; then
            if update_finish_state "${upd_from:-unknown}" "$cur_ver" "$upd_set"; then
                msg "$(t "✅ SỬA LỖI HOÀN TẤT — Update $cur_ver hiện đã được xác minh." \
                         "✅ REPAIR VERIFIED — Update $cur_ver is now verified.")\n\n$(best_immich_url "$port")" 14 78
            else
                msg "$(t 'Immich đã chạy đúng target nhưng không xoá được recovery marker — kiểm tra state/log.' \
                         'Immich runs the correct target, but the recovery marker could not be cleared — inspect state/log.')" 11 76
            fi
        else
            msg "$(t '✅ SỬA LỖI HOÀN TẤT (đã xác minh)' '✅ REPAIR VERIFIED')\n\n$(best_immich_url "$port")" 13 78
        fi
    else
        msg "$(t 'Sửa xong nhưng xác minh THẤT BẠI' 'Repair finished but verification FAILED')\n$LOG_FILE" 10 70
    fi
    pause_return
}

# =============================================================================
#  MODULE: HARDWARE MIGRATION
#  Limitation: if the new machine does not boot at all, this script cannot
#  run — that needs a live USB or a manual UEFI boot entry.
# =============================================================================
MIGRATE_FILE="${STATE_DIR}/hardware-profile.txt"
MIGRATE_POLICIES="${STATE_DIR}/migration-restart-policies"
MIGRATE_COMPOSE="${STATE_DIR}/migration-compose.before"

# Pick the EFI System Partition safely. Identified by partition-type GUID
# (never by "vfat": a FAT32 USB stick is vfat too). Several ESPs can exist on
# multi-disk or dual-boot machines, so prefer, in order: the UUID recorded in
# the migration profile, then the ESP on the same disk as root, and finally
# ask the user.
select_esp() {
    local line path pt fs uuid want rootdisks
    local -a esps=() items=()
    SELECTED_ESP=""
    while IFS= read -r line; do
        path=$(lsblk_field "$line" PATH); pt=$(lsblk_field "$line" PARTTYPE)
        fs=$(lsblk_field "$line" FSTYPE); uuid=$(lsblk_field "$line" UUID)
        [ "${pt,,}" = "$ESP_GUID" ] || continue
        [ "${fs,,}" = "vfat" ] || continue
        esps+=("${path}|${uuid}")
    done < <(lsblk -P -o PATH,PARTTYPE,FSTYPE,UUID 2>/dev/null)
    [ ${#esps[@]} -eq 0 ] && return 1

    want=$(grep -m1 '^esp_uuid=' "$MIGRATE_FILE" 2>/dev/null | cut -d= -f2)
    if [ -n "$want" ]; then
        for line in "${esps[@]}"; do
            [ "${line#*|}" = "$want" ] && { SELECTED_ESP="${line%%|*}"; return 0; }
        done
    fi

    rootdisks=$(parent_disks "$(findmnt -no SOURCE / | sed 's/\[.*//')")
    local -a same=()
    for line in "${esps[@]}"; do
        grep -qx "$(parent_disks "${line%%|*}" | head -1)" <<< "$rootdisks" && same+=("${line%%|*}")
    done
    if [ ${#same[@]} -eq 1 ]; then SELECTED_ESP="${same[0]}"; return 0; fi

    for line in "${esps[@]}"; do
        items+=("${line%%|*}" "UUID ${line#*|}  ($(parent_disks "${line%%|*}" | head -1))")
    done
    SELECTED_ESP=$(whiptail --backtitle "$BACKTITLE" --title "$(t 'CHỌN PHÂN VÙNG EFI' 'SELECT EFI PARTITION')" --menu \
        "$(t 'Có nhiều phân vùng EFI. Chọn đúng phân vùng khởi động của HỆ THỐNG NÀY:' \
             'Several EFI partitions exist. Pick the one that boots THIS system:')" 16 76 6 \
        "${items[@]}" 3>&1 1>&2 2>&3) || return 1
    [ -n "$SELECTED_ESP" ]
}

module_migrate() {
    local c
    c=$(whiptail --backtitle "$BACKTITLE" --title "$(t 'CHUYỂN PHẦN CỨNG' 'HARDWARE MIGRATION')" \
        --menu "$(t 'Dùng khi mang ổ đĩa đã cài sang một máy khác.' 'For moving an installed disk to a different machine.')\n\n$(footer_msg)" 18 80 3 \
        "1" "📤 $(t 'A. Chuẩn bị TRƯỚC khi rút ổ' 'A. Prepare BEFORE removing the disk')" \
        "2" "📥 $(t 'B. Khôi phục SAU khi lắp máy mới' 'B. Recover AFTER installing in the new machine')" \
        "3" "📄 $(t 'Xem hồ sơ phần cứng đã lưu' 'Show the saved hardware profile')" 3>&1 1>&2 2>&3) || return
    case "$c" in
      1) run_locked migrate_prepare ;;
      2) run_locked migrate_recover ;;
      3) clear; cat "$MIGRATE_FILE" 2>/dev/null || say_info "$(t 'Chưa có hồ sơ' 'No profile yet')"; pause_return ;;
    esac
}

# =============================================================================
#  MODULE: SHORTCUTS & LOCAL HOMEPAGE
#  No external resources: the page promises that nothing leaves the machine,
#  so it uses the system font stack rather than a web font service.
# =============================================================================
card() { printf '<a class="card" href="%s"><span class="ico">%s</span><span class="tx"><span class="nm">%s</span><span class="ds">%s</span></span></a>\n' "$1" "$2" "$3" "$4"; }

generate_homepage() {
    local port host="" p
    port=$(get_current_port "$APP_DIR")
    [ "$TS_OK" = true ] && host="$TS_HOST"
    mkdir -p "$(dirname "$HOMEPAGE_FILE")"
    {
        printf '<!DOCTYPE html>\n<html lang="%s">' "$LANG_UI"
        cat <<'HTMLHEAD'
<head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>izz-immich</title>
<style>
:root{--bg:#000;--fg:#fff;--muted:#8b8b8f;--card:#0d0d0f;--line:#1f1f23;--accent:#4f8cff}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--fg);
     font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,Ubuntu,Cantarell,"Helvetica Neue",Arial,sans-serif;
     display:flex;justify-content:center;padding:48px 20px}
.wrap{width:100%;max-width:680px}
h1{font-size:30px;font-weight:700;margin:0 0 4px}
.sub{color:var(--muted);margin:0 0 32px;font-size:14px}
a.card{display:flex;align-items:center;gap:14px;padding:16px 18px;margin-bottom:10px;background:var(--card);
  border:1px solid var(--line);border-radius:12px;text-decoration:none;color:var(--fg);transition:.15s}
a.card:hover{border-color:var(--accent);transform:translateY(-1px)}
.ico{font-size:22px;width:28px;text-align:center}.tx{flex:1;min-width:0}
.nm{font-weight:600;font-size:15px;display:block}
.ds{color:var(--muted);font-size:13px;margin-top:2px;word-break:break-all;display:block}
footer{margin-top:32px;padding-top:20px;border-top:1px solid var(--line);color:var(--muted);font-size:12px;line-height:1.7}
footer a{color:var(--accent);text-decoration:none}
</style></head><body><div class="wrap">
<h1>izz-immich</h1>
HTMLHEAD
        printf '<p class="sub">%s</p>\n' "$(t 'Máy chủ ảnh cá nhân' 'Personal photo server')"
        card "http://localhost:${port}" "🖼️" "Immich" "http://localhost:${port} — $(t 'Ảnh &amp; video' 'Photos &amp; videos')"
        [ -n "$host" ] && card "https://${host}" "🔐" "Immich (Tailscale)" "https://${host} — $(t 'Truy cập từ xa có mã hoá' 'Encrypted remote access')"
        for p in 8888 3000; do
            ss -Htln "sport = :${p}" 2>/dev/null | grep -q . || continue
            case "$p" in
                8888) card "http://localhost:8888" "📊" "Beszel" "http://localhost:8888 — $(t 'Giám sát máy chủ' 'Server monitoring')" ;;
                3000) card "http://localhost:3000" "🐳" "Dockhand" "http://localhost:3000 — $(t 'Quản lý Docker' 'Docker management')" ;;
            esac
        done
        [ "$TS_OK" = true ] && card "https://login.tailscale.com/admin/machines" "🔗" "Tailscale Admin" "$(t 'Quản lý thiết bị (trang ngoài)' 'Manage devices (external site)')"
        cat <<HTMLFOOT
<footer>
$(t 'Trang này được tạo trên máy của bạn và không tải tài nguyên bên ngoài nào. Chỉ khi bạn bấm vào liên kết "Tailscale Admin" hoặc trang dự án thì trình duyệt mới kết nối ra ngoài.' \
    'This page was made on your machine and loads nothing from outside. Your browser only connects out when you follow the "Tailscale Admin" or project links.')<br><br>
izz-immich v${VERSION} &middot; <a href="${PROJECT_URL}">$(t 'Trang chủ' 'Home')</a> &middot;
<a href="${REPO_URL}">GitHub</a> &middot; DHD@VOZ
</footer>
</div></body></html>
HTMLFOOT
    } > "$HOMEPAGE_FILE"
    # The browser runs as the desktop user, not root; umask 077 would make
    # the page unreadable.
    chmod 755 "$(dirname "$HOMEPAGE_FILE")"
    chmod 644 "$HOMEPAGE_FILE"
}

make_desktop_link() {   # name url label comment
    local u desk f
    u="${SUDO_USER:-root}"
    desk=$(sudo -u "$u" xdg-user-dir DESKTOP 2>/dev/null) || desk=""
    [ -n "$desk" ] || desk="$(real_user_home)/Desktop"
    f="${desk}/$1.desktop"
    # Root must not write, chmod or chown inside a folder the user controls: a
    # planted symlink would redirect that to any system file. Everything below
    # runs with the user's own rights.
    if ! printf '[Desktop Entry]\nVersion=1.0\nType=Link\nName=%s\nComment=%s\nIcon=applications-internet\nURL=%s\n' "$3" "$4" "$2" \
         | write_as_user "$u" "$f" 755; then
        say_bad "$(t 'Không tạo được lối tắt' 'Could not create the shortcut'): $f"
        return 1
    fi
    sudo -u "$u" gio set "$f" metadata::trusted true 2>/dev/null || true
    say_ok "$f"
}

# write_as_user <user> <file> <mode> — stdin becomes <file>, using only that
# user's rights. Written to a new temporary name, then renamed: a rename
# replaces a symlink instead of following it.
write_as_user() {
    sudo -u "$1" sh -c '
        umask 077
        d=$(dirname -- "$1"); mkdir -p -- "$d" || exit 1
        tmp=$(mktemp -- "$d/.izz.XXXXXX") || exit 1
        cat > "$tmp" && chmod "$2" "$tmp" && mv -fT -- "$tmp" "$1" || { rm -f -- "$tmp"; exit 1; }
    ' sh "$2" "$3"
}

module_shortcuts() {
    local c
    c=$(whiptail --backtitle "$BACKTITLE" --title "$(t 'LỐI TẮT' 'SHORTCUTS')" \
        --menu "$(t 'Tạo lối tắt để mở nhanh các dịch vụ.' 'Create shortcuts to your services.')\n\n$(footer_msg)" 17 78 3 \
        "1" "🏠 $(t 'Tạo trang chủ cục bộ + lối tắt' 'Create local homepage + shortcut')" \
        "2" "🌐 $(t 'Lối tắt tới trang chủ dự án' 'Shortcut to the project website')" \
        "3" "👁  $(t 'Mở trang chủ cục bộ ngay' 'Open the local homepage now')" 3>&1 1>&2 2>&3) || return
    clear
    case "$c" in
      1) generate_homepage; say_ok "$HOMEPAGE_FILE"
         make_desktop_link "izz-immich" "file://${HOMEPAGE_FILE}" "izz-immich" "$(t 'Mở các dịch vụ' 'Open your services')" ;;
      2) make_desktop_link "izz-immich-web" "$PROJECT_URL" "izz-immich (Web)" "$(t 'Trang chủ dự án' 'Project homepage')" ;;
      3) [ -f "$HOMEPAGE_FILE" ] || generate_homepage
         open_url "file://${HOMEPAGE_FILE}" "$(t 'Trang chủ cục bộ' 'Local homepage')" ;;
    esac
    pause_return
}

# =============================================================================
#  MODULE: DIAGNOSTICS & REPORT
#
#  The report is built by ALLOWLIST where secrets live (.env: only listed
#  keys are exported), and redaction is only a second layer for logs. It is
#  produced in a single pipeline into a file created under umask 077 — no
#  unredacted intermediate copy is ever written to disk.
# =============================================================================
REPORT_ENV_KEYS="IMMICH_VERSION UPLOAD_LOCATION DB_DATA_LOCATION TZ COMPOSE_FILE DB_USERNAME DB_DATABASE_NAME"

report_body() {
    local k
    echo "izz-immich diagnostic report v${VERSION}"
    echo "generated: $(date '+%F %T')"
    echo "=== SYSTEM ==="; lsb_release -ds 2>/dev/null; uname -r
    echo "CPU $CPU_CORES | RAM ${RAM_GB}GB | $HAS_SSD | GPU $GPU_TYPE ready=$GPU_READY"
    quick 5 lspci 2>/dev/null | grep -i 'vga\|3d'
    echo "=== DISK ==="; df -h -x tmpfs -x devtmpfs -x squashfs 2>/dev/null
    lsblk -o NAME,SIZE,FSTYPE,TYPE,MOUNTPOINT,TRAN,HOTPLUG 2>/dev/null
    echo "=== DOCKER ==="; docker --version 2>/dev/null; docker compose version 2>/dev/null
    docker ps -a --format '{{.Names}}\t{{.Status}}\t{{.Image}}' 2>/dev/null
    echo "=== GPU ==="; quick 20 nvidia-smi --query-gpu=name,driver_version --format=csv,noheader 2>/dev/null || echo "no nvidia-smi"
    echo "nouveau loaded: $(lsmod 2>/dev/null | count_matches '^nouveau')"
    echo "=== IMMICH .env (allowlisted keys only) ==="
    for k in $REPORT_ENV_KEYS; do echo "$k=$(env_get "$k" "${APP_DIR}/.env")"; done
    echo "=== IMMICH services ==="
    immich_service_state "$APP_DIR"
    echo "required=$SVC_REQUIRED running=$SVC_RUNNING missing=[$SVC_MISSING] unhealthy=[$SVC_UNHEALTHY]"
    echo "port=$(get_current_port "$APP_DIR")"
    [ -f "${APP_DIR}/${HWACCEL_FILE}" ] && { echo "--- ${HWACCEL_FILE} ---"; cat "${APP_DIR}/${HWACCEL_FILE}"; }
    echo "--- last 60 server log lines ---"
    (cd "$APP_DIR" 2>/dev/null && docker compose logs immich-server --tail 60 --no-color 2>/dev/null)
    echo "=== NETWORK ==="
    ss -Htln 2>/dev/null
    ufw status 2>/dev/null
    echo "=== BACKUP ==="
    systemctl list-timers izz-immich-backup.timer --no-pager 2>/dev/null
    cat "${BACKUP_MOUNT}/.izz-last-status" 2>/dev/null
    tail -20 "${BACKUP_MOUNT}/backup.log" 2>/dev/null
    echo "=== TOOL LOG (last 80) ==="
    tail -80 "$LOG_FILE" 2>/dev/null
}

# Second layer behind the allowlist above. Loopback and wildcard addresses stay
# readable because they matter for support and identify nobody.
#
# Order matters: quoted values are cut first and leave a one-byte mark (R), so
# the rules for unquoted values, which cut to the end of the line, never touch
# what is already done. A password without quotes may contain spaces and nothing
# marks its end: losing the rest of that line is the safe side.
# LC_ALL=C: in a UTF-8 locale "." stops at an invalid byte, leaving the tail.
redact_report() {
    local R=$'\001' LO=$'\002' ANY=$'\003' SH=$'\004' LO6=$'\005'
    local key='[A-Za-z0-9_.-]*(password|passwd|passphrase|secret|token|key|authorization|cookie|slug)[A-Za-z0-9_]*'
    local h='[0-9A-Fa-f]{1,4}' b='(^|[^0-9A-Za-z:])'
    LC_ALL=C sed -E \
        -e "s/[${R}-"$'\010'"]//g" \
        -e "s#((postgres(ql)?|rediss?|mysql|mariadb|amqps?|mongodb(\\+srv)?|smb|s?ftp)://)[^[:space:]]*@#\\1${R}@#Ig" \
        -e "s#([a-z][a-z0-9+.-]*://)[^/[:space:]\"'<>]*@#\\1${R}@#Ig" \
        -e "s#(/usr|/\\.?local)/share/#\\1${SH}#g" \
        -e "s#/(share|s)/[^]/[:space:]?&\"'\\<>)]+#/\\1/${R}#g" -e "s#${SH}#/share/#g" \
        -e "s/([?&](key|slug|password|token)=)[^&[:space:]\"']+/\\1${R}/Ig" \
        -e "s/(${key}\\\\?[\"']?[[:space:]]*[=:][[:space:]]*)(\\\\\"[^\"]*\\\\\"|\"([^\"\\]|\\\\.)*\"|'([^'\\]|\\\\.)*')/\\1${R}/Ig" \
        -e "s/(${key}\\\\?[\"'][[:space:]]*[=:][[:space:]]*)[^][{}\"',\\[:space:]${R}]+/\\1${R}/Ig" \
        -e "s/((password|passwd|passphrase|secret|authorization|cookie)[[:space:]]*[=:][[:space:]]*)[^[:space:]${R}].*/\\1${R}/I" \
        -e "s/((token|key|slug)[[:space:]]*[=:][[:space:]]*)[^[:space:]${R}]+/\\1${R}/Ig" \
        -e "s/(--?(password|passwd|token|api-?key|key)[[:space:]]+)[^[:space:]${R}]+/\\1${R}/Ig" \
        -e "s/(Bearer|x-api-key:?)[[:space:]]+[A-Za-z0-9._~+\\/=-]+/\\1 ${R}/Ig" \
        -e "s/[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\\.[A-Za-z0-9-]+)+/<email>/g" \
        -e "s/[A-Za-z0-9-]+(\\.[A-Za-z0-9-]+)*\\.ts\\.net/<tailnet-host>/Ig" \
        -e ':v4' -e "s/(^|[^0-9.])127\\.0\\.0\\.1([^0-9.]|\$)/\\1${LO}\\2/; s/(^|[^0-9.])0\\.0\\.0\\.0([^0-9.]|\$)/\\1${ANY}\\2/; t v4" \
        -e 's/(^|[^0-9.])100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.[0-9]{1,3}\.[0-9]{1,3}/\1<tailscale-ip>/g' \
        -e 's/(^|[^0-9.v])[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}/\1<ip>/g' \
        -e ':v6' -e "s/${b}::1((:[0-9]{1,5}|:\\*)?([^0-9A-Fa-f:.]|\$))/\\1${LO6}\\2/; t v6" \
        -e "s/${b}${h}(:${h}){0,6}::(${h}(:${h}){0,6})?/\\1<ipv6-or-mac>/g" \
        -e "s/${b}::${h}(:${h}){1,6}/\\1<ipv6-or-mac>/g" \
        -e "s/(${h}:){3,7}(:?${h}){1,5}/<ipv6-or-mac>/g" \
        -e "s/${LO}/127.0.0.1/g; s/${ANY}/0.0.0.0/g; s/${LO6}/::1/g; s/${R}/<redacted>/g"
}

module_diagnostics() {
    local c
    c=$(whiptail --backtitle "$BACKTITLE" --title "$(t 'CHẨN ĐOÁN' 'DIAGNOSTICS')" \
        --menu "$(footer_msg)" 15 76 3 \
        "1" "🔍 $(t 'Kiểm tra toàn hệ thống' 'Full system check')" \
        "2" "📄 $(t 'Xuất báo cáo để gửi kèm khi báo lỗi' 'Export a report for bug reports')" \
        "3" "📜 $(t 'Xem nhật ký công cụ' 'View the tool log')" 3>&1 1>&2 2>&3) || return
    case "$c" in
      1) clear
         banner "$(t 'KIỂM TRA TOÀN HỆ THỐNG' 'FULL SYSTEM CHECK')"
         echo "izz-immich v${VERSION}  |  $(lsb_release -ds 2>/dev/null)  |  boot: $(boot_mode)"
         echo "CPU $CPU_CORES | RAM ${RAM_GB}GB | $HAS_SSD | GPU: $HAS_GPU"
         health_snapshot
         if [ ${#H_TODO[@]} -gt 0 ]; then
             echo ""; hr; echo " $(t 'Việc cần làm' 'Things to do')"; hr
             printf '  • %s\n' "${H_TODO[@]}"
         fi
         echo ""; hr; echo " Docker"; hr; verify_docker || true
         case "$GPU_TYPE" in
             NVIDIA)    echo ""; hr; echo " GPU (NVIDIA)"; hr; verify_nvidia || true ;;
             INTEL|AMD) echo ""; hr; echo " GPU ($GPU_TYPE)"; hr; verify_dri || true ;;
         esac
         echo ""; hr; echo " Immich"; hr
         if [ -f "${APP_DIR}/docker-compose.yml" ]; then
            (cd "$APP_DIR" && docker compose ps 2>/dev/null)
            immich_service_state "$APP_DIR"
            echo "$(t 'Dịch vụ' 'Services'): ${SVC_RUNNING}/${SVC_REQUIRED}  ${SVC_MISSING:+$(t 'thiếu' 'missing'): $SVC_MISSING}"
            if immich_http_ok "http://127.0.0.1:$(get_current_port "$APP_DIR")" 5; then
                say_ok "$(t 'Immich trả lời /api/server/ping' 'Immich answers /api/server/ping')"
            else
                say_bad "$(t 'Immich KHÔNG trả lời ping' 'Immich does NOT answer ping')"
            fi
            echo "IMMICH_VERSION=$(env_get IMMICH_VERSION "${APP_DIR}/.env")   COMPOSE_FILE=$(env_get COMPOSE_FILE "${APP_DIR}/.env")"
         else
            echo "  $(t 'Chưa cài' 'Not installed')"
         fi
         echo ""; hr; echo " $(t 'Dung lượng dữ liệu' 'Data storage')"; hr
         local p; local -a dpaths=(); mapfile -t dpaths < <(data_paths 2>/dev/null)
         for p in "$APP_DIR" ${dpaths[@]+"${dpaths[@]}"}; do [ -e "$p" ] && df -h "$p" | tail -1; done | sort -u
         echo ""; hr; echo " $(t 'Sao lưu' 'Backup')"; hr
         echo "$(t 'Trạng thái' 'State'): $H_BACKUP   $(t 'ổ sao lưu còn' 'backup disk free'): ${H_BK_FREE:-?}GB"
         sed 's/^/  /' "${BACKUP_MOUNT}/.izz-last-status" 2>/dev/null
         [ "$H_BK_SUSPECT" = true ] && say_warn "$(t 'Có thay đổi bất thường đang chờ bạn trả lời' 'An unusual change is waiting for your answer')"
         [ "$H_BK_DAMAGED" = true ] && say_bad "$(t 'Có tệp hỏng trong bản sao lưu hoặc ảnh gốc' 'Damaged files in the backup or the originals')"
         [ "$H_BK_TESTFAIL" = true ] && say_bad "$(t 'Khôi phục thử gần nhất không đạt' 'The last restore test failed')"
         pause_return ;;
      2) clear
         local home rpt
         home=$(real_user_home); [ -d "$home" ] || home="/root"
         rpt="${home}/izz-immich-report-$(date +%Y%m%d-%H%M%S).txt"
         if ! report_body 2>&1 | redact_report | write_as_user "${SUDO_USER:-root}" "$rpt" 600; then
             say_bad "$(t 'Không ghi được báo cáo' 'Could not write the report'): $rpt"; pause_return; return 1
         fi
         say_ok "$(t 'Đã tạo báo cáo' 'Report created'): $rpt"
         echo ""
         say_info "$(t 'Cấu hình chỉ xuất các khoá được phép; log được che thêm. Vẫn hãy ĐỌC LẠI trước khi gửi.' \
                       'Config exports allowlisted keys only; logs are additionally redacted. Still REVIEW it before sharing.')"
         echo "$(t 'Gửi kèm khi báo lỗi tại:' 'Attach it to a bug report at:') $ISSUES_URL"
         pause_return ;;
      3) clear; tail -100 "$LOG_FILE" 2>/dev/null || say_info "$(t 'Chưa có nhật ký' 'No log yet')"; pause_return ;;
    esac
}

# =============================================================================
#  MODULE: CONTROL PANEL, PHONE ALERTS, UNUSUAL SIGNS, CHECKS OF THE BACKUP
#
#  Menus only. The work is done by lib/*.sh and web/collector.py, which carry
#  the checks: the page, the command line and these menus cannot disagree.
# =============================================================================
# The plain source file does not carry lib/. Say so instead of failing.
need_parts() {
    local f
    for f in "$@"; do
        declare -F "$f" >/dev/null && continue
        msg "$(t "Tệp này thiếu phần đó. Hãy dùng tệp izz-immich.sh ở đây:\n${REPO_URL}/tree/main/release" \
                 "This file lacks that part. Use izz-immich.sh from here:\n${REPO_URL}/tree/main/release")" 10 74
        return 1
    done
}
# Runs a command that has traps, a temporary folder or an "exit" of its own.
# Ctrl+C ends that command and comes back to the menu.
run_apart() {
    local rc
    trap : INT
    ( "$@" ); rc=$?
    trap on_interrupt INT
    return "$rc"
}

module_web() {
    need_parts web_main web_installed web_enabled || return 1
    local c sw state; state="$(t 'chưa cài' 'not installed')"
    local -a items=("1" "🚀 $(t 'Cài trang điều khiển' 'Install the control panel')")
    if web_installed; then
        if web_enabled; then sw="$(t 'Tắt trang (sao lưu và cảnh báo vẫn chạy)' 'Turn the page off (backup and alerts keep running)')"; state="$(t 'đang bật' 'on')"
        else sw="$(t 'Bật trang' 'Turn the page on')"; state="$(t 'đang tắt' 'off')"; fi
        items=("1" "🚀 $(t 'Cài lại hoặc cập nhật trang' 'Reinstall or update the page')" \
               "2" "🔗 $(t 'Tạo mã ghép cho điện thoại, máy tính' 'Create a pairing code for a phone or computer')" \
               "3" "🔍 $(t 'Xem trạng thái' 'Show status')" \
               "4" "⏯  $sw" \
               "5" "🔢 $(t 'Đặt lại mã PIN' 'Reset the PIN')" \
               "6" "🗑  $(t 'Gỡ trang (giữ ảnh, sao lưu, lịch sử)' 'Remove the page (keeps photos, backups, history)')")
    fi
    c=$(whiptail --backtitle "$BACKTITLE" --title "$(t 'TRANG ĐIỀU KHIỂN' 'CONTROL PANEL')" \
        --menu "$(t "Xem và sửa máy chủ bằng trình duyệt. Trang $state." "Check and repair the server from a browser. Page: $state.")" \
        16 78 6 "${items[@]}" 3>&1 1>&2 2>&3) || return
    clear
    case "$c" in
        1) run_apart web_main install ;;
        2) run_apart web_main pair && web_print_access "$(web_port)" ;;
        3) run_apart web_main status ;;
        4) if web_enabled; then run_apart web_main off; else run_apart web_main on; fi ;;
        5) run_apart web_main pin-reset ;;
        6) run_apart web_main remove ;;
    esac
    pause_return
}

# ---- Phone alerts -------------------------------------------------------------
alerts_run() { "$WEB_PYTHON" -I "$WEB_ROOT/web/collector.py" --alerts "$STATE_DIR/alerts.json" "$@"; }
# ntfy goes through the collector; Telegram is a bot with a menu of its own.
# alerts_get state|topic: one line of text; 1 when the file is damaged.
alerts_get() {
    "$WEB_PYTHON" -I -c '
import json, sys, time
path, what, vi = sys.argv[1], sys.argv[2], sys.argv[3] != "en"
try:
    with open(path, "rb") as f:
        c = json.load(f)
except FileNotFoundError:
    c = {}
if not isinstance(c, dict):
    sys.exit(1)
n = c.get("ntfy") if isinstance(c.get("ntfy"), dict) else {}
if what == "topic":
    print(n.get("server", ""), n.get("topic", "")); sys.exit()
if c.get("enabled") is not True or not n:
    print("đang tắt" if vi else "off"); sys.exit()
text = "đang bật" if vi else "on"
mute = c.get("mute_until") or 0
if mute > time.time():
    text += (", im tới " if vi else ", muted until ") + time.strftime("%d/%m %H:%M" if vi else "%Y-%m-%d %H:%M", time.localtime(mute))
print(text)
' "$STATE_DIR/alerts.json" "$1" "$LANG_UI" 2>/dev/null
}
alerts_show_topic() {
    local server topic
    read -r server topic <<< "$(alerts_get topic)"
    [ -n "$topic" ] || { say_info "$(t 'Chưa dùng ntfy.' 'ntfy is not set up.')"; return 1; }
    # echo, not say: the topic works like a password and stays out of the log.
    echo ""
    echo "  $(t 'Máy chủ' 'Server'): $server"
    echo "  $(t 'Chủ đề ' 'Topic  '): $topic"
    echo ""
    echo "$(t 'Trong ứng dụng ntfy trên điện thoại, bấm dấu + và nhập đúng chủ đề này.' 'In the ntfy app on your phone, tap + and enter exactly this topic.')"
    echo "$(t 'Ai biết chủ đề đều đọc được tin. Đừng gửi cho người khác.' 'Anyone who knows the topic can read the messages. Do not share it.')"
}
alerts_saved() {   # alerts_saved <exit code>: and show what the file says now
    local now
    if [ "$1" -eq 0 ] && now=$(alerts_get state); then say_ok "ntfy: $now"
    else say_bad "$(t 'Chưa lưu được. Cấu hình cũ còn nguyên.' 'Not saved. The previous settings are unchanged.')"; return 1; fi
}
alerts_test() {
    echo ""
    if alerts_run --test-alert >/dev/null; then say_ok "$(t 'Đã gửi tin thử. Hãy xem điện thoại.' 'Test message sent. Check your phone.')"
    else say_bad "$(t 'Chưa gửi được tin thử. Kiểm tra cấu hình và mạng.' 'The test message was not sent. Check the settings and the network.')"; return 1; fi
}

module_alerts() {
    need_parts web_main web_installed telegram_menu tele_enabled || return 1
    if ! web_installed || [ ! -f "$WEB_ROOT/web/collector.py" ]; then
        msg "$(t 'Chưa cài trang điều khiển.\n\nPhần gửi cảnh báo đi kèm trang đó. Hãy cài ở mục Trang điều khiển, rồi quay lại đây.' \
                 'The control panel is not installed.\n\nAlerts are sent by a service that comes with it. Install it under Control panel, then come back.')" 11 74
        return 1
    fi
    local state c x a b tele note=""
    state=$(alerts_get state) || {
        msg "$(t "Tệp cấu hình cảnh báo bị hỏng. Công cụ không sửa tệp này:\n$STATE_DIR/alerts.json" \
                 "The alert settings file is damaged. The tool leaves it untouched:\n$STATE_DIR/alerts.json")" 10 74; return 1; }
    systemctl is-active --quiet izz-immich-collector.service 2>/dev/null \
        || note="\n⚠️  $(t 'Dịch vụ gửi cảnh báo KHÔNG chạy. Xem mục Trang điều khiển.' 'The alert service is NOT running. See Control panel.')"
    if ! tele_has_token; then tele="$(t 'chưa nối' 'not connected')"
    elif tele_enabled; then tele="$(t 'đang bật' 'on')"; else tele="$(t 'đang tắt' 'off')"; fi
    c=$(whiptail --backtitle "$BACKTITLE" --title "$(t 'CẢNH BÁO RA ĐIỆN THOẠI' 'PHONE ALERTS')" \
        --menu "$(t "Khi có lỗi, máy gửi một tin ngắn.\nntfy: $state. Telegram: $tele." "You get a short message when something fails.\nntfy: $state. Telegram: $tele.")$note" 18 78 6 \
        "1" "📱 $(t 'Thiết lập ntfy (không cần tài khoản)' 'Set up ntfy (no account needed)')" \
        "2" "💬 $(t 'Bot Telegram: thiết lập, hỏi tình trạng' 'Telegram bot: set up, ask for the status')" \
        "3" "🧪 $(t 'ntfy: gửi tin thử' 'ntfy: send a test message')" \
        "4" "🔕 $(t 'ntfy: im một thời gian' 'ntfy: mute for a while')" \
        "5" "🔎 $(t 'ntfy: xem lại chủ đề' 'ntfy: show the topic again')" \
        "6" "⏹  $(t 'ntfy: tắt' 'ntfy: turn off')" 3>&1 1>&2 2>&3) || return
    case "$c" in
        1) read -r a b <<< "$(alerts_get topic)"
           if [ -n "$b" ]; then
               ask "$(t 'Đã có một chủ đề ntfy. Làm tiếp sẽ tạo chủ đề MỚI: mọi điện thoại phải đăng ký lại.\n\nTiếp tục?' \
                        'An ntfy topic already exists. Continuing creates a NEW one, and every phone has to subscribe again.\n\nContinue?')" 11 74 || return
           fi
           x=$(whiptail --backtitle "$BACKTITLE" --inputbox "$(t 'Máy chủ ntfy. Giữ nguyên nếu bạn không có máy chủ riêng:' 'ntfy server. Leave as is unless you run your own:')" 10 74 "${a:-https://ntfy.sh}" 3>&1 1>&2 2>&3) || return
           clear
           [[ "$x" == http* ]] || { say_bad "$(t 'Địa chỉ phải bắt đầu bằng https://' 'The address must start with https://')"; pause_return; return 1; }
           alerts_run --setup-ntfy "$x" >/dev/null
           if alerts_saved $? && alerts_show_topic; then
               pause_return
               ask "$(t 'Đã đăng ký chủ đề trên điện thoại chưa?\n\nChọn Yes để gửi một tin thử.' 'Has your phone subscribed to the topic?\n\nChoose Yes to send a test message.')" 10 70 && alerts_test
           fi
           pause_return ;;
        2) telegram_menu ;;
        3) clear; alerts_test; pause_return ;;
        4) x=$(whiptail --backtitle "$BACKTITLE" --title "$(t 'IM MỘT THỜI GIAN' 'MUTE ALERTS')" --menu "$(t 'Hết giờ, cảnh báo tự chạy lại.' 'Alerts resume by themselves afterwards.')" 14 60 5 \
               "1" "$(t '1 giờ' '1 hour')" "8" "$(t '8 giờ' '8 hours')" "24" "$(t '1 ngày' '1 day')" "168" "$(t '1 tuần' '1 week')" "0" "$(t 'Bỏ im, báo lại ngay' 'Unmute now')" 3>&1 1>&2 2>&3) || return
           clear; alerts_run --mute "$x" >/dev/null; alerts_saved $?; pause_return ;;
        5) clear; alerts_show_topic; pause_return ;;
        6) clear; alerts_run --alerts-off >/dev/null; alerts_saved $?
           say_info "$(t 'Muốn bật lại thì thiết lập lại bằng mục 1.' 'To turn it on again, set it up with item 1.')"; pause_return ;;
    esac
}

# ---- Unusual signs --------------------------------------------------------------
# The baseline says "this is how my machine should look". It is offered only
# after the report was on the screen, and on a suspicious machine an ordinary
# yes is not enough: it would teach the tool to call an intruder normal.
module_signs() {
    need_parts sec_report sec_baseline_save sec_baseline_file || return 1
    local f word; f=$(sec_baseline_file)
    clear; banner "$(t 'DẤU HIỆU BẤT THƯỜNG' 'UNUSUAL SIGNS')"
    say_info "$(t 'Đang kiểm tra, có thể mất một phút. Chỉ đọc, không sửa gì.' 'Checking, this can take a minute. Read-only, nothing is changed.')"
    echo ""
    sec_report
    echo ""
    if [ -s "$f" ]; then say_info "$(t "Mốc so sánh hiện có: $(date -r "$f" '+%d/%m/%Y %H:%M')" "Current baseline: $(date -r "$f" '+%Y-%m-%d %H:%M')")"
    else say_info "$(t 'Chưa có mốc so sánh, nên chưa biết khoá SSH, dịch vụ hay cổng nào là mới.' 'No baseline yet, so new SSH keys, services or ports cannot be recognised.')"; fi
    case "$SEC_VERDICT" in
        unknown) pause_return; return 1 ;;
        suspicious)
            echo ""
            say_bad "$(t 'KHÔNG nên lưu mốc lúc này: mọi thứ lạ ở trên sẽ bị coi là bình thường.' 'Do NOT save a baseline now: everything odd above would be treated as normal.')"
            echo "$(t 'Nếu không phải bạn làm: rút mạng, giữ nguyên máy, nhờ người hiểu kỹ thuật.' 'If this was not you: unplug the network, leave the machine as it is, and ask someone technical for help.')"
            word=$(t toichiutrachnhiem iacceptthis)
            if plain_yes "$(t "  Biết chắc từng mục là của bạn? Gõ '$word' để vẫn lưu (Enter để thôi):" "  Certain that every item is yours? Type '$word' to save anyway (Enter to stop):")" "$word"; then
                log "security baseline: saved by hand despite suspicious signs"
                sec_baseline_save force
            else say_info "$(t 'Không lưu gì.' 'Nothing was saved.')"; fi ;;
        *)
            echo ""
            echo "$(t 'Lưu mốc nghĩa là: máy lúc này đúng như bạn muốn. Từ đó công cụ báo khi có gì mới.' 'A baseline records the machine as it is now. From then on, anything new is reported.')"
            word=$(t luu save)
            if plain_yes "$(t "  Đã xem các mục trên? Gõ '$word' để lưu mốc (Enter để thôi):" "  Have you reviewed the items above? Type '$word' to save (Enter to stop):")" "$word"; then sec_baseline_save
            else say_info "$(t 'Không lưu gì.' 'Nothing was saved.')"; fi ;;
    esac
    pause_return
}

# ---- Checks of the backup ----------------------------------------------------------
# The actions of the page, with their events written as text.
bk_in_words() (
    declare -A title=()
    ev_steps() { while [ $# -ge 5 ]; do title["$1"]="$(t "$2" "$3")"; shift 5; done; }
    ev_step() {
        case "$2" in
            run) say "▶ ${title[$1]:-$1}" ;;
            ok)  echo "  ✅ $(t 'đạt' 'passed')" ;;
            *)   say_bad "${title[$1]:-$1}" ;;
        esac
    }
    ev_progress() { printf '\r   %s / %s %s   ' "$2" "$3" "$4"; [ "$2" != "$3" ] || echo; }
    ev_log() { printf '   %s\n' "$1"; }
    ev_result() {
        echo ""
        case "$1" in succeeded) say_ok "$(t "$2" "$3")" ;; verify_failed) say_bad "$(t "$2" "$3")" ;; *) say_warn "$(t "$2" "$3")" ;; esac
        [ -z "${4:-}" ] || echo "   $(t "$4" "$5")"
    }
    "$1"
)

bk_accept_menu() {
    local word
    if [ ! -f "${BACKUP_MOUNT}/.izz-suspect" ]; then
        msg "$(t 'Không có thay đổi nào đang chờ bạn xem.' 'There are no changes waiting for your review.')" 8 62; return 0
    fi
    clear; banner "$(t 'THAY ĐỔI BẤT THƯỜNG' 'UNUSUAL CHANGES')"
    # The same facts as on the page, from the same function.
    bk_issues_json | python3 -I -c '
import json, sys
k = sys.argv[1]
for i in json.load(sys.stdin):
    if i["code"] == "BACKUP_SUSPECT":
        print(i["why"][k] + "\n")
        for e in i["evidence"]:
            print("  - %s: %s" % (e["label"][k], e["value"]))
' "$LANG_UI" 2>>"$LOG_FILE" || sed 's/^/  /' "${BACKUP_MOUNT}/.izz-suspect"
    echo ""
    echo "$(t 'Hãy mở vài ảnh cũ trong Immich xem còn đúng không, trước khi trả lời.' 'Before you answer, open a few old photos in Immich and check that they look right.')"
    echo "$(t 'Không phải bạn làm thì đừng chấp nhận và đừng xoá gì: mọi bản cũ đang được giữ.' 'If it was not you, do not accept and do not delete anything: every old copy is being kept.')"
    echo ""
    word=$(t chinhtoi itwasme)
    plain_yes "$(t "  Chính bạn đã đổi hoặc xoá ảnh? Gõ '$word' để chấp nhận (Enter để thôi):" "  Did you change or delete these photos yourself? Type '$word' to accept (Enter to stop):")" "$word" \
        || { say_info "$(t 'Không chấp nhận. Mọi bản cũ vẫn được giữ.' 'Not accepted. Every old copy is still kept.')"; return 1; }
    bk_engine_current || { say_bad "$(t 'Không cập nhật được tác vụ sao lưu' 'The backup job could not be upgraded')"; return 1; }
    "$BK_SCRIPT" accept 7>&- 9>&-
    if [ ! -f "${BACKUP_MOUNT}/.izz-suspect" ] && bk_disk_ok; then
        say_ok "$(t 'Đã chấp nhận. Lần sao lưu này là mốc mới. Bản cũ của ảnh vẫn còn trong versions/.' 'Accepted. This backup is the new reference. Old versions of the photos stay in versions/.')"
    else say_bad "$(t 'CHƯA chấp nhận được. Có thể đang có việc khác chạy, hãy thử lại sau.' 'NOT accepted. Another operation may be running, try again later.')"; return 1; fi
}

bk_offline_menu() {
    local uuid mine start rc i
    local -a items=()
    if [ -f "${BACKUP_MOUNT}/.izz-suspect" ]; then
        msg "$(t 'Đang có thay đổi bất thường, nên không chép: bản rút khỏi máy là đường lui cuối cùng. Hãy xem mục 3 trước và rút ổ thứ ba ra.' \
                 'There are unusual changes, so nothing is copied: the offline copy is your last resort. Review item 3 first and unplug the third disk.')" 10 74; return 1
    fi
    if [ "$(bk_kv .izz-integrity result)" = damaged ]; then
        msg "$(t "Ổ sao lưu có tệp hỏng, nên không chép. Danh sách:\n$BACKUP_MOUNT/catalog/problems.txt" "The backup check found damaged files, so nothing is copied. List:\n$BACKUP_MOUNT/catalog/problems.txt")" 10 74; return 1
    fi
    mine=$(state_get BACKUP_UUID)
    backup_candidates
    for ((i = 0; i < ${#BK_ITEMS[@]}; i += 2)); do [ "${BK_ITEMS[i]}" = "$mine" ] || items+=("${BK_ITEMS[i]}" "${BK_ITEMS[i+1]}"); done
    if [ "${#items[@]}" -eq 0 ]; then
        msg "$(t 'Chưa thấy ổ thứ ba nào dùng được.\n\nCắm một ổ đã định dạng ext4, xfs hoặc btrfs. Ổ mã hoá thì mở khoá trước. Công cụ không định dạng ổ.' \
                 'No usable third disk was found.\n\nConnect a disk formatted as ext4, xfs or btrfs. Unlock an encrypted disk first. The tool never formats a disk.')" 12 74; return 1
    fi
    uuid=$(whiptail --backtitle "$BACKTITLE" --title "$(t 'BẢN RÚT KHỎI MÁY' 'OFFLINE COPY')" \
        --menu "$(t "Lần chép gần nhất: $(bk_day "$(bk_num .izz-offline-status time)")\nChọn ổ thứ ba. Công cụ chỉ thêm một thư mục, không định dạng, không xoá." \
                    "Last copy: $(bk_day "$(bk_num .izz-offline-status time)")\nChoose the third disk. The tool only adds a folder; it formats and deletes nothing.")" 17 78 6 "${items[@]}" 3>&1 1>&2 2>&3) || return
    ask "$(t "Chép bản sao lưu sang ổ này?\n$uuid\n\nLần đầu có thể mất vài giờ. Đừng rút ổ khi chưa xong." \
             "Copy the backup to this disk?\n$uuid\n\nThe first copy can take hours. Do not unplug the disk until it is done.")" 12 74 || return
    clear; banner "$(t 'BẢN RÚT KHỎI MÁY' 'OFFLINE COPY')"
    bk_engine_current || { say_bad "$(t 'Không cập nhật được tác vụ sao lưu' 'The backup job could not be upgraded')"; return 1; }
    start=$(date +%s)
    run_apart "$BK_SCRIPT" offline "$uuid" 7>&- 9>&-; rc=$?
    echo ""
    if [ "$rc" -eq 0 ] && [ "$(bk_kv .izz-offline-status uuid)" = "$uuid" ] && [ "$(bk_num .izz-offline-status time)" -ge "$start" ]; then
        say_ok "$(t 'Đã chép xong và kiểm lại.' 'Copied and verified.')"
        if [ -n "$(findmnt -no TARGET -S "UUID=$uuid" 2>/dev/null)" ]; then say_warn "$(t 'Ổ vẫn đang được gắn. Hãy ngắt ổ (Eject) rồi mới rút ổ và cất nơi khác.' 'The disk is still mounted. Eject it before you unplug the disk, then store it somewhere else.')"
        else say_info "$(t 'Giờ hãy rút ổ và cất ở nơi khác.' 'Now unplug the disk and store it somewhere else.')"; fi
        return 0
    fi
    if [ "$rc" -eq 75 ]; then say_warn "$(t 'Đang có việc khác chạy. Hãy thử lại sau.' 'Another operation is running. Try again later.')"
    else say_bad "$(t 'CHƯA chép xong. Lý do ở dòng trên. Bản sao lưu chính không bị động tới.' 'The copy was NOT completed. The reason is shown above. The main backup was not touched.')"; fi
    return 1
}

module_backup_care() {
    need_parts bk_issues_json api_run_backup_verify bk_engine_current || return 1
    if [ -z "$(state_get BACKUP_UUID)" ] || [ ! -x "$BK_SCRIPT" ]; then
        msg "$(t 'Chưa thiết lập sao lưu.' 'Backup is not set up.')" 8 60; return 1
    fi
    if ! bk_disk_ok; then
        msg "$(t 'Ổ sao lưu chưa được gắn, nên chưa kiểm tra được.\n\nKiểm tra dây và nguồn của ổ, cắm lại rồi thử lại.' \
                 'The backup disk is not mounted, so it cannot be checked.\n\nCheck its cable and power, reconnect it, then try again.')" 11 74; return 1
    fi
    local c wait=""
    [ -f "${BACKUP_MOUNT}/.izz-suspect" ] && wait="  ⚠️  $(t 'đang chờ bạn' 'waiting for you')"
    c=$(whiptail --backtitle "$BACKTITLE" --title "$(t 'KIỂM TRA BẢN SAO LƯU' 'CHECK THE BACKUP')" \
        --menu "$(t "Đọc lại toàn bộ gần nhất: $(bk_day "$(bk_num .izz-integrity full_at)")\nKhôi phục thử đạt gần nhất: $(bk_day "$(bk_num .izz-restoretest last_ok)")" \
                    "Last full check: $(bk_day "$(bk_num .izz-integrity full_at)")\nLast successful restore test: $(bk_day "$(bk_num .izz-restoretest last_ok)")")" 15 78 4 \
        "1" "🔍 $(t 'Đọc lại và kiểm tra mọi tệp' 'Read and check every file')" \
        "2" "🧪 $(t 'Khôi phục thử vào database tạm' 'Test a restore in a temporary database')" \
        "3" "✋ $(t 'Xem và chấp nhận thay đổi bất thường' 'Review and accept unusual changes')$wait" \
        "4" "🔌 $(t 'Chép bản rút khỏi máy (ổ thứ ba)' 'Make an offline copy (third disk)')" 3>&1 1>&2 2>&3) || return
    case "$c" in
        1) ask "$(t 'Đọc lại mọi tệp trên ổ sao lưu và so mã băm.\n\nNhiều ảnh thì mất vài giờ. Immich vẫn dùng được. Tệp hỏng chỉ được thay khi ảnh gốc đã chứng minh là đúng.\n\nBắt đầu?' \
                    'Read every file on the backup disk and compare hashes.\n\nWith many photos this takes hours. Immich stays usable. A damaged file is replaced only when the original is proven correct.\n\nStart?')" 14 74 || return
           clear; banner "$(t 'KIỂM TRA MỌI TỆP' 'CHECK EVERY FILE')"; run_apart bk_in_words api_run_backup_verify; pause_return ;;
        2) ask "$(t 'Nạp bản sao mới nhất vào một database tạm, đếm ảnh, đối chiếu với tệp ảnh, rồi xoá database tạm.\n\nCần chỗ trống tạm thời. Ảnh và database đang dùng không bị động tới.\n\nBắt đầu?' \
                    'Load the newest backup into a temporary database, count the photos, compare them with the photo files, then delete that database.\n\nIt needs free space for a while. Your photos and the live database are not touched.\n\nStart?')" 15 74 || return
           clear; banner "$(t 'KHÔI PHỤC THỬ' 'RESTORE TEST')"; run_apart bk_in_words api_run_backup_restoretest; pause_return ;;
        3) bk_accept_menu; pause_return ;;
        4) bk_offline_menu; pause_return ;;
    esac
}

# The simple menu keeps these behind one entry.
module_more() {
    local c
    c=$(whiptail --backtitle "$BACKTITLE" --title "$(t 'TRANG ĐIỀU KHIỂN & THEO DÕI' 'CONTROL PANEL & MONITORING')" \
        --menu "$(t 'Chọn một việc:' 'Choose an item:')" 13 78 4 \
        "1" "🖥  $(t 'Trang điều khiển trên trình duyệt' 'Control panel in the browser')" \
        "2" "📱 $(t 'Cảnh báo ra điện thoại' 'Phone alerts')" \
        "3" "🔎 $(t 'Kiểm tra dấu hiệu bất thường' 'Check for unusual signs')" \
        "4" "⬆️  $(t 'Cập nhật công cụ izz-immich' 'Update the izz-immich tool')" 3>&1 1>&2 2>&3) || return
    case "$c" in
        1) module_web ;; 2) module_alerts ;; 3) module_signs ;; 4) need_parts module_tool_update && module_tool_update ;;
    esac
}

# =============================================================================
#  MENUS
# =============================================================================
build_dashboard() {
    health_snapshot
    local todo_txt i ts_txt bk_txt
    if [ ${#H_TODO[@]} -gt 0 ]; then
        todo_txt="\n\n⚠️  $(t 'VIỆC CẦN LÀM' 'THINGS TO DO'):"
        for i in "${H_TODO[@]}"; do todo_txt="${todo_txt}\n   • ${i}"; done
    else
        todo_txt="\n\n✅ $(t 'Mọi thứ đang hoạt động tốt' 'Everything looks healthy')"
    fi
    ts_txt="$TS_IP"
    [ "$TS_OK" = true ] && [ -n "$TS_HOST" ] && ts_txt="$TS_HOST (${H_SERVE} $(t 'dịch vụ' 'services'))"
    case "$H_BACKUP" in
        ok)      bk_txt="$(t 'tốt' 'ok'), $(t 'lần cuối' 'last') ${H_BACKUP_AGE}h" ;;
        stale)   bk_txt="$(t 'cũ' 'stale'), ${H_BACKUP_AGE}h" ;;
        partial) bk_txt="$(t 'KHÔNG ĐẦY ĐỦ' 'INCOMPLETE')" ;;
        failed)   bk_txt="$(t 'THẤT BẠI' 'FAILED')" ;;
        inactive) bk_txt="$(t 'lịch KHÔNG hoạt động' 'timer INACTIVE')" ;;
        offline)  bk_txt="$(t 'ổ sao lưu KHÔNG gắn đúng' 'backup disk OFFLINE')" ;;
        unknown)  bk_txt="$(t 'chưa có kết quả' 'no result yet')" ;;
        off)      bk_txt="$(t 'chưa thiết lập' 'not configured')" ;;
        *)        bk_txt="$H_BACKUP" ;;
    esac
    # The last run may be fine and the backup still not: that must not look green.
    local bk_dot="$H_BACKUP" bk_bad=""
    if [ "$H_BK_SUSPECT" = true ]; then bk_bad="$(t 'BẤT THƯỜNG, cần bạn xem' 'UNUSUAL, needs a look')"
    elif [ "$H_BK_DAMAGED" = true ]; then bk_bad="$(t 'CÓ TỆP HỎNG' 'DAMAGED FILES')"
    elif [ "$H_BK_TESTFAIL" = true ]; then bk_bad="$(t 'KHÔI PHỤC THỬ KHÔNG ĐẠT' 'RESTORE TEST FAILED')"; fi
    if [ -n "$bk_bad" ]; then
        case "$H_BACKUP" in
            ok|stale) bk_txt="$bk_bad"; bk_dot=bad ;;
            partial)  bk_dot=bad; if [ "$H_BK_ONLY_SUSPECT" = true ]; then bk_txt="$bk_bad"; else bk_txt="$bk_txt, $bk_bad"; fi ;;
        esac
    fi
    local imm_txt; imm_txt="$(state_label "$H_IMMICH")"
    [ "$H_IMMICH" = none ] || imm_txt="${imm_txt}  —  :${H_PORT}"
    DASH="$(dot "$H_DOCKER")  Docker        $(state_label "$H_DOCKER")
$(dot "$H_IMMICH")  Immich        ${imm_txt}
$(dot "$H_DISK")  $(t 'Ổ đĩa' 'Disk')          $(t 'còn' 'free') ${H_DISK_FREE}GB  (${H_DISK_WHERE})
$(dot "$bk_dot")  $(t 'Sao lưu' 'Backup')       ${bk_txt}
$(dot "$([ "$GPU_READY" = true ] && echo up || echo down)")  GPU           ${HAS_GPU}
$(dot "$([ "$TS_OK" = true ] && echo up || echo down)")  $(t 'Từ xa' 'Remote')        ${ts_txt}${todo_txt}"

    # Compact form for small windows: whiptail silently cuts long text, and the
    # part it cuts is the to-do list.
    local n=${#H_TODO[@]}
    DASH_SMALL="$(dot "$H_DOCKER") Docker  $(dot "$H_IMMICH") Immich  $(dot "$H_DISK") $(t 'Ổ' 'Disk') ${H_DISK_FREE}GB  $(dot "$bk_dot") $(t 'Sao lưu' 'Backup')"
    if [ "$n" -eq 0 ]; then DASH_SMALL="${DASH_SMALL}\n✅ $(t 'Mọi thứ đang hoạt động tốt' 'Everything looks healthy')"
    else
        DASH_SMALL="${DASH_SMALL}\n⚠️  ${H_TODO[0]}"
        [ "$n" -gt 1 ] && DASH_SMALL="${DASH_SMALL}\n$(t "… và $((n - 1)) việc khác: xem Kiểm tra/Chẩn đoán" "… and $((n - 1)) more: see the health check")"
    fi
}

# menu_fit <height> <width> <list rows> — sets MF_H MF_W MF_N MF_TEXT to what
# the current terminal can really show.
menu_fit() {
    local rows cols
    read -r rows cols < <(stty size < /dev/tty 2>/dev/null) || true
    [[ "${rows:-}" =~ ^[0-9]+$ ]] && [ "$rows" -gt 0 ] || rows=24
    [[ "${cols:-}" =~ ^[0-9]+$ ]] && [ "$cols" -gt 0 ] || cols=80
    MF_H="$1"; MF_W="$2"; MF_N="$3"; MF_TEXT="$DASH"
    # Text needs its own lines plus 7 for the frame, the title and the buttons.
    local need; need=$(( $(printf '%b\n' "$DASH" | wc -l) + MF_N + 8 ))
    [ "$need" -gt "$MF_H" ] && MF_H="$need"
    if [ "$rows" -lt $((MF_H + 1)) ] || [ "$cols" -lt $((MF_W + 2)) ]; then
        MF_TEXT="$DASH_SMALL"
        [ $((rows - 1)) -lt "$MF_H" ] && MF_H=$((rows - 1))
        [ $((cols - 2)) -lt "$MF_W" ] && MF_W=$((cols - 2))
        [ $((MF_H - 13)) -lt "$MF_N" ] && MF_N=$((MF_H - 13))
        [ "$MF_N" -lt 3 ] && MF_N=3
    fi
}

menu_simple() {
    while true; do
        build_dashboard
        local c pw; pw=$(state_get PENDING_WORKFLOW)
        local -a extra=()
        [ -n "$pw" ] && extra=("R" "▶️  $(t "Tiếp tục quy trình đang dở: $pw" "Resume pending workflow: $pw")")
        # The home user IS the administrator: what the to-do list asks for must
        # be reachable from here.
        local -a care=()
        if [ "$IMMICH_INSTALLED" = true ]; then
            care=("5" "🔄 $(t 'Sửa lỗi' 'Repair')" "6" "⬆️  $(t 'Cập nhật Immich' 'Update Immich')")
        else
            care=("7" "🚀 $(t 'Cài đặt lần đầu' 'Initial setup')")
        fi
        [ "$IMMICH_INSTALLED" = true ] && care+=("8" "🩺 $(t 'Kiểm tra bản sao lưu' 'Check the backup')")
        menu_fit 33 86 $((7 + (${#care[@]} + ${#extra[@]}) / 2))
        c=$(whiptail --backtitle "$BACKTITLE" --title "izz-immich v${VERSION}" \
            --menu "${MF_TEXT}\n" "$MF_H" "$MF_W" "$MF_N" \
            ${extra[@]+"${extra[@]}"} \
            "1" "📥 $(t 'Đưa ảnh & video vào Immich' 'Add photos & videos to Immich')" \
            "2" "🔗 $(t 'Mở Immich / các đường truy cập' 'Open Immich / access links')" \
            "3" "💾 $(t 'Sao lưu ngay' 'Back up now')" \
            "4" "🔍 $(t 'Kiểm tra tình trạng máy' 'Check machine health')" \
            "${care[@]}" \
            "W" "🖥  $(t 'Trang điều khiển, cảnh báo, bảo mật, cập nhật' 'Control panel, alerts, security, tool update')" \
            "L" "🌏 Đổi ngôn ngữ / Change language" \
            "9" "⚙️  $(t 'Chuyển sang chế độ nâng cao' 'Switch to advanced mode')" 3>&1 1>&2 2>&3) || { clear; exit 0; }
        case "$c" in
            R) run_locked resume_pending ;;
            1) module_import ;;
            2) clear
               [ -f "$HOMEPAGE_FILE" ] || generate_homepage
               local port ts_url; port=$(get_current_port "$APP_DIR")
               open_url "http://localhost:${port}" "Immich"
               # A remote session was already given the Tailscale address above.
               if ! session_is_remote && ts_url=$(immich_tailscale_url "$port"); then open_url "$ts_url" "Immich (Tailscale)"; fi
               open_url "file://${HOMEPAGE_FILE}" "$(t 'Trang chủ cục bộ' 'Local homepage')"
               pause_return ;;
            3) clear
               if [ -x /usr/local/bin/izz-immich-backup.sh ]; then backup_run_now
               elif ask "$(t 'Chưa thiết lập sao lưu. Thiết lập ngay?\n\nCần một ổ đĩa riêng, khác ổ đang chứa ảnh.' \
                             'Backup is not set up yet. Set it up now?\n\nIt needs a separate disk, not the one holding your photos.')" 11 72; then
                   run_locked backup_setup_core && backup_run_now
               fi
               pause_return ;;
            4) module_diagnostics ;;
            5) run_locked module_repair ;;
            6) module_update ;;
            7) run_locked setup_wizard ;;
            8) module_backup_care ;;
            W) module_more ;;
            L) switch_language ;;
            9) if ask "$(t 'Chế độ nâng cao có các chức năng có thể làm hỏng hệ thống nếu dùng sai
(cài lại, đổi tường lửa, khôi phục dữ liệu).

Bạn chắc chắn?' \
                          'Advanced mode exposes functions that can break the system if misused
(reinstall, firewall changes, data restore).

Are you sure?')" 14 76; then
                   state_set UI_MODE advanced; UI_MODE=advanced; return
               fi ;;
        esac
    done
}

menu_advanced() {
    while true; do
        build_dashboard
        local c pw; pw=$(state_get PENDING_WORKFLOW)
        local -a extra=()
        [ -n "$pw" ] && extra=("R" "▶️  $(t "Tiếp tục quy trình đang dở: $pw" "Resume pending workflow: $pw")")
        menu_fit 36 88 20
        c=$(whiptail --backtitle "$BACKTITLE" --title "izz-immich v${VERSION} — $(t 'NÂNG CAO' 'ADVANCED')" \
            --menu "${MF_TEXT}\n" "$MF_H" "$MF_W" "$MF_N" \
            ${extra[@]+"${extra[@]}"} \
            "" "── 📅 $(t 'VIỆC THƯỜNG NGÀY' 'EVERYDAY') ──────────────────" \
            "1" "📥 $(t 'Đưa ảnh & video vào Immich' 'Add photos & videos')" \
            "2" "🔗 $(t 'Lối tắt & trang chủ' 'Shortcuts & homepage')" \
            "3" "🔍 $(t 'Chẩn đoán & báo cáo' 'Diagnostics & report')" \
            "" "── 🔧 $(t 'QUẢN TRỊ' 'ADMINISTRATION') ────────────────────" \
            "4" "💾 $(t 'Sao lưu & khôi phục' 'Backup & restore')" \
            "5" "🧹 $(t 'Dọn dẹp ổ đĩa' 'Disk cleanup')" \
            "6" "🌐 $(t 'Truy cập từ xa (Tailscale)' 'Remote access (Tailscale)')" \
            "7" "🛡  $(t 'Bảo mật mạng' 'Network security')" \
            "8" "⬆️  $(t 'Cập nhật Immich' 'Update Immich')" \
            "" "── 🖥  $(t 'TRANG ĐIỀU KHIỂN & THEO DÕI' 'CONTROL PANEL & MONITORING') ──" \
            "9" "🖥  $(t 'Trang điều khiển trên trình duyệt' 'Control panel in the browser')" \
            "10" "📱 $(t 'Cảnh báo ra điện thoại' 'Phone alerts')" \
            "11" "🔎 $(t 'Kiểm tra dấu hiệu bất thường' 'Check for unusual signs')" \
            "12" "⬆️  $(t 'Cập nhật công cụ izz-immich' 'Update the izz-immich tool')" \
            "" "── ⚙️  $(t 'CÀI ĐẶT & SỰ CỐ' 'SETUP & TROUBLE') ───────────" \
            "13" "🚀 $(t 'Cài đặt lần đầu' 'Initial setup')" \
            "14" "🔄 $(t 'Sửa lỗi' 'Repair')" \
            "15" "📦 $(t 'Chuyển sang máy khác' 'Migrate to another machine')" \
            "16" "🌏 Đổi ngôn ngữ / Change language" \
            "17" "👶 $(t 'Về chế độ đơn giản' 'Back to simple mode')" 3>&1 1>&2 2>&3) || { clear; exit 0; }
        case "$c" in
            R) run_locked resume_pending ;;
            1) module_import ;;        2) module_shortcuts ;;   3) module_diagnostics ;;
            4) module_backup ;;        5) module_cleanup ;;     6) module_remote ;;
            7) module_security ;;      8) module_update ;;
            9) module_web ;;           10) module_alerts ;;     11) module_signs ;;
            12) need_parts module_tool_update && module_tool_update ;;
            13) run_locked setup_wizard ;;
            14) run_locked module_repair ;;
            15) module_migrate ;;
            16) switch_language ;;
            17) state_set UI_MODE simple; UI_MODE=simple; return ;;
            *) : ;;
        esac
    done
}

# =============================================================================
#  ENTRY POINT
# =============================================================================
# Acceptance is tied to TERMS_VERSION: when the disclaimer or the risk scope
# changes, users are asked again.
first_run_notice() {
    [ "$(state_get ACCEPTED_TERMS)" = "$TERMS_VERSION" ] && return 0
    clear
    echo "════════════════════════════════════════════════════════════════════"
    echo " izz-immich v${VERSION} — $(t 'Bộ công cụ quản lý máy chủ ảnh Immich' 'Immich photo-server control centre')"
    echo " $(t 'Tác giả' 'Author'): DHD@VOZ   ·   ${PROJECT_URL}"
    echo "════════════════════════════════════════════════════════════════════"
    echo ""
    echo " ⚠️  $(t 'MIỄN TRỪ TRÁCH NHIỆM' 'DISCLAIMER')"
    echo ""
    t ' Công cụ chạy với quyền root và thực hiện các thao tác có thể làm mất
 dữ liệu (đổi tường lửa, gỡ gói, nâng cấp/khôi phục database, sửa cấu
 hình khởi động). Phần mềm MIỄN PHÍ, KHÔNG BẢO HÀNH. Hãy sao lưu dữ liệu quan trọng
 trước khi dùng. Tác giả không chịu trách nhiệm cho mọi thiệt hại.

 Trước khi bạn đồng ý, công cụ chỉ có thể tạo dữ liệu nội bộ riêng
 (state/log/lock); chưa cài gói, đổi mạng hay sửa dữ liệu Immich.' \
      ' This tool runs as root and performs operations that can destroy data
 (firewall changes, package removal, database upgrade/restore, boot configuration).
 It is FREE and WITHOUT WARRANTY. Back up important data before use. The
 author accepts no liability for any damage.

 Before you accept, only private izz-immich bookkeeping (state/log/lock) may
 be created; packages, networking and Immich data are not changed.'
    echo ""; echo ""
    if ! plain_yes "$(t "  Gõ 'dongy' để đồng ý và tiếp tục (Enter để thoát):" "  Type 'accept' to agree and continue (Enter to quit):")" "$(t 'dongy' 'accept')"; then
        echo "$(t '  Đã thoát. Không có gì thay đổi.' '  Exited. Nothing was changed.')"; exit 0
    fi
    state_set ACCEPTED_TERMS "$TERMS_VERSION"
}

switch_language() {
    if [ "$LANG_UI" = vi ]; then LANG_UI=en; else LANG_UI=vi; fi
    state_set LANG_UI "$LANG_UI"
}

choose_language() {
    local saved c
    saved=$(state_get LANG_UI)
    if [ -n "$saved" ]; then LANG_UI="$saved"; return; fi
    LANG_UI=$(lang_default)
    echo ""
    echo "  1) Tiếng Việt"
    echo "  2) English"
    read -rp "  Chọn ngôn ngữ / Choose language [$(t 1 2)]: " c < /dev/tty
    case "$c" in 1|vi|VI) LANG_UI="vi" ;; 2|en|EN) LANG_UI="en" ;; esac
    state_set LANG_UI "$LANG_UI"
}

# Tools every module relies on; installed up front so no workflow discovers a
# missing command halfway through a change.
preflight_core() {
    local -a need=()
    local c
    for c in whiptail flock curl lsblk findmnt ss realpath fuser rsync; do
        command -v "$c" >/dev/null 2>&1 || need+=("$c")
    done
    [ ${#need[@]} -eq 0 ] && return 0
    if [ "$PLATFORM_CAN_MUTATE" != true ]; then
        echo "❌ $(t 'Thiếu công cụ bắt buộc và hệ điều hành này không được phép tự cài gói:' \
                      'Required tools are missing and this OS is not allowed to auto-install packages:') ${need[*]}"
        echo "   $(t 'Hãy cài thủ công rồi chạy lại.' 'Install them manually, then run again.')"
        exit 1
    fi
    echo "$(t 'Cài các công cụ cần thiết' 'Installing required tools'): ${need[*]}"
    apt_get update -qq || exit 1
    apt_install whiptail util-linux curl iproute2 coreutils psmisc rsync || {
        echo "❌ $(t 'Không cài được công cụ cần thiết' 'Could not install required tools')"; exit 1; }
}

# JSON is only needed by workflows that inspect the canonical Compose model
# (notably Restore). Keep it lazy so Dashboard/Backup/Diagnostics still work
# on safe-mode or minimal systems that do not otherwise need a JSON parser.
ensure_json_parser() {
    command -v jq >/dev/null 2>&1 && return 0
    command -v python3 >/dev/null 2>&1 && return 0

    if [ "$PLATFORM_CAN_MUTATE" = true ]; then
        say_info "$(t 'Thiếu trình phân tích JSON — đang cài jq cho tác vụ này' \
                      'JSON parser missing — installing jq for this workflow')"
        apt_get update -qq >>"$LOG_FILE" 2>&1 || {
            say_bad "$(t 'Không cập nhật được danh sách gói để cài jq' 'Could not refresh package lists to install jq')"
            return 1
        }
        apt_install jq || return 1
        command -v jq >/dev/null 2>&1 && return 0
    fi

    say_bad "$(t 'Tác vụ này cần jq hoặc python3 để đọc cấu hình Docker Compose; hệ điều hành hiện tại không được phép tự cài gói.' \
                 'This workflow needs jq or python3 to read Docker Compose configuration; this OS is not allowed to auto-install packages.')"
    say_info "$(t 'Hãy cài jq hoặc python3 thủ công rồi thử lại.' 'Install jq or python3 manually, then try again.')"
    return 1
}

# Copy a KEY=... line VERBATIM from one env file to another. Used when
# preserving an existing installation: re-writing a value that was quoted in
# the original (e.g. a password containing "$", which Compose would otherwise
# interpolate) would silently change its meaning.
env_copy_raw() {
    local key="$1" from="$2" to="$3" line tmp
    line=$(grep -m1 "^${key}=" "$from" 2>/dev/null) || return 1
    [ -f "$to" ] || return 1
    tmp=$(mktemp "${to}.XXXXXX") || return 1
    L="$line" K="$key" awk '
        BEGIN { l = ENVIRON["L"]; k = ENVIRON["K"]; done = 0 }
        index($0, k "=") == 1 { if (!done) print l; done = 1; next }
        { print }
        END { if (!done) print l }' "$to" > "$tmp" || { rm -f "$tmp"; return 1; }
    chown --reference="$to" "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
    chmod --reference="$to" "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
    sync -f "$tmp" 2>/dev/null || sync
    mv -f "$tmp" "$to" || { rm -f "$tmp"; return 1; }
    grep -qxF -- "$line" "$to"
}

# cmd_has <ERE> <command...> — does the command's output contain a match?
#
# NEVER write "big-producer | grep -q" or "producer | head" under pipefail:
# grep -q / head exit as soon as they are satisfied, the producer receives
# SIGPIPE (exit 141) and pipefail reports the WHOLE pipeline as failed even
# though the match was found. Reproduced with a 20 MB dump and a 540 KB
# package list. Capturing the output first removes the race entirely.
cmd_has() {
    local re="$1" out; shift
    out=$("$@" 2>/dev/null) || true
    grep -qE -- "$re" <<< "$out"
}

# First bytes of a gzip file without the SIGPIPE race (see cmd_has).
gz_head() {
    local out
    out=$( { zcat -- "$1" 2>/dev/null || true; } | head -c "${2:-4096}" ) || true
    printf '%s' "$out"
}

# -----------------------------------------------------------------------------
# Operation lock — see OP_LOCK. run_locked wraps a whole workflow so the lock
# is released whichever path the workflow returns through. Nested calls run
# directly: re-opening fd 7 would silently drop the lock held by the caller.
# -----------------------------------------------------------------------------
run_locked() {
    local rc
    if [ "$OP_LOCK_HELD" = true ]; then "$@"; return $?; fi
    exec 7>"$OP_LOCK" || return 1
    if ! flock -n 7; then
        msg "$(t 'Đang có một thao tác khác (ví dụ sao lưu tự động) đang chạy.
Hãy thử lại sau ít phút.' \
                 'Another operation (e.g. the scheduled backup) is running.
Please try again in a few minutes.')" 10 70
        exec 7>&-
        return 1
    fi
    OP_LOCK_HELD=true
    "$@"; rc=$?
    OP_LOCK_HELD=false
    exec 7>&-
    return "$rc"
}

# -----------------------------------------------------------------------------
# Image pull with STALL detection (not a fixed total timeout).
# Only progress emitted by THIS Docker pull counts. Host-wide network traffic
# is intentionally ignored because unrelated downloads can mask a dead pull.
# -----------------------------------------------------------------------------
pull_guarded() {
    local dir="$1"; shift
    local log="$WORK_DIR/pull.log" now last size lsize line rc old="$PWD"
    : > "$log" || return 1
    cd "$dir" || return 1
    docker compose pull "$@" > "$log" 2>&1 7>&- 9>&- &
    PULL_PID=$!
    cd "$old" 2>/dev/null || true
    last=$(date +%s); lsize=0
    while kill -0 "$PULL_PID" 2>/dev/null; do
        sleep 10
        kill -0 "$PULL_PID" 2>/dev/null || break
        now=$(date +%s)
        size=$(stat -c %s "$log" 2>/dev/null || echo 0)
        if [ "$size" -gt "$lsize" ]; then
            last=$now; lsize=$size
        fi
        line=$(tail -n 1 "$log" 2>/dev/null | tr -d '\r' | cut -c1-90)
        [ -n "$line" ] && printf '\r  %-90s' "$line"
        # Deliberately do NOT use host-wide RX bytes: unrelated traffic made
        # a dead pull look alive. 15 minutes of no Docker pull output is a
        # conservative stall threshold for very large CUDA layers.
        if [ $(( now - last )) -ge "$PULL_STALL_SEC" ]; then
            kill "$PULL_PID" 2>/dev/null || true
            sleep 2
            kill -9 "$PULL_PID" 2>/dev/null || true
            wait "$PULL_PID" 2>/dev/null || true
            PULL_PID=""
            echo ""
            say_bad "$(t "Tải image không có tiến triển quá $((PULL_STALL_SEC/60)) phút — đã dừng." \
                         "Image pull showed no progress for $((PULL_STALL_SEC/60)) minutes — aborted.")"
            cat "$log" >> "$LOG_FILE"
            return 124
        fi
    done
    wait "$PULL_PID"; rc=$?
    PULL_PID=""
    echo ""
    cat "$log" >> "$LOG_FILE"
    if [ "$rc" -eq 0 ]; then say_ok "$(t 'Đã tải image' 'Images pulled')"
    else say_bad "$(t "Tải image thất bại (mã $rc)" "Image pull failed (code $rc)")"; tail -5 "$log"; fi
    return "$rc"
}

# Disks that hold Immich data (APP_DIR, library, database). A backup placed on
# one of these dies together with the originals when that disk fails.
data_disks() {
    local p src
    local -a dpaths=(); mapfile -t dpaths < <(data_paths 2>/dev/null)
    for p in "$APP_DIR" ${dpaths[@]+"${dpaths[@]}"}; do
        [ -e "$p" ] || continue
        src=$(findmnt -no SOURCE -T "$p" 2>/dev/null) || continue
        src="${src%%\[*}"
        [[ "$src" == /dev/* ]] || continue
        parent_disks "$src"
    done | sort -u
}

# Protected = carries the running system OR Immich's own data.
is_protected_disk() {
    local d prot
    prot=$( { system_disks; data_disks; } | sort -u )
    for d in $(parent_disks "$1"); do
        grep -qx "$d" <<< "$prot" && return 0
    done
    return 1
}

# Container of a Compose SERVICE, falling back to the historical container
# name. Hard-coded container_name values break as soon as upstream renames
# them; service names are the stable interface.
svc_cid() {
    local id=""
    if [ -f "${APP_DIR}/docker-compose.yml" ]; then
        id=$(cd "$APP_DIR" 2>/dev/null && docker compose ps -q "$1" 2>/dev/null) || id=""
        id="${id%%$'\n'*}"
    fi
    if [ -z "$id" ] && [ -n "${2:-}" ]; then
        id=$(docker ps -q -f "name=^${2}$" 2>/dev/null) || id=""
        id="${id%%$'\n'*}"
    fi
    printf '%s' "$id"
}

# Resolve a Compose service even when it is stopped. Restore uses this before
# touching DB_DATA_LOCATION so the .env path must match Docker's real bind.
svc_cid_all() {
    local id=""
    if [ -f "${APP_DIR}/docker-compose.yml" ]; then
        id=$(cd "$APP_DIR" 2>/dev/null && docker compose ps -aq "$1" 2>/dev/null) || id=""
        id="${id%%$'\n'*}"
    fi
    if [ -z "$id" ] && [ -n "${2:-}" ]; then
        id=$(docker ps -aq -f "name=^${2}$" 2>/dev/null) || id=""
        id="${id%%$'\n'*}"
    fi
    printf '%s' "$id"
}

# Read services.database.user from the canonical Compose model. Empty means
# the service uses the image default user. The caller must ensure a JSON parser
# is available first.
database_compose_user() {
    local cfg user=""
    cfg=$(cd "$APP_DIR" 2>/dev/null && docker compose config --format json 2>/dev/null) || return 1
    if command -v jq >/dev/null 2>&1; then
        user=$(printf '%s' "$cfg" | jq -r '.services.database.user // empty' 2>/dev/null) || user=""
    elif command -v python3 >/dev/null 2>&1; then
        user=$(printf '%s' "$cfg" | python3 -c '
import json, sys
try:
    doc = json.load(sys.stdin)
    v = doc.get("services", {}).get("database", {}).get("user", "")
    if v is not None:
        print(v)
except Exception:
    pass
' 2>/dev/null) || user=""
    else
        return 1
    fi
    printf '%s' "$user"
}

# Disaster recovery into a brand-new PGDATA relies on the official image
# entrypoint starting as root so it can normalize ownership before dropping
# privileges. Do not guess host UIDs for rootless/userns-remap or an explicit
# non-root Compose user: those mappings are deployment-specific.
disaster_recovery_runtime_ok() {
    local dbuser sec
    dbuser=$(database_compose_user) || {
        say_bad "$(t 'Không đọc được services.database.user từ Docker Compose.' \
                     'Could not read services.database.user from Docker Compose.')"
        return 1
    }
    case "$dbuser" in
        ""|0|0:0|root|root:root|0:root|root:0) ;;
        *)
            say_bad "$(t "Database service đang ép user '$dbuser'. izz-immich không thể suy đoán an toàn quyền sở hữu host cho disaster recovery." \
                         "The database service forces user '$dbuser'. izz-immich cannot safely infer host ownership for disaster recovery.")"
            say_info "$(t 'Hãy chuẩn bị quyền sở hữu PGDATA theo cấu hình Docker của bạn rồi khôi phục thủ công, hoặc bỏ user override nếu phù hợp.' \
                         'Prepare PGDATA ownership for your Docker mapping and restore manually, or remove the user override if appropriate.')"
            return 1
            ;;
    esac

    sec=$(docker info --format '{{range .SecurityOptions}}{{println .}}{{end}}' 2>/dev/null) || {
        say_bad "$(t 'Không đọc được Docker SecurityOptions — từ chối disaster recovery.' \
                     'Could not read Docker SecurityOptions — refusing disaster recovery.')"
        return 1
    }
    if grep -Eq '(^|[=,])rootless($|[,])|^rootless$|^name=rootless([,]|$)' <<< "$sec"; then
        say_bad "$(t 'Docker đang chạy ở chế độ rootless. izz-immich chưa hỗ trợ tự chuẩn bị ownership PGDATA mới trong chế độ này.' \
                     'Docker is running rootless. izz-immich does not yet support preparing new PGDATA ownership for this mode.')"
        return 1
    fi
    if grep -Eq '(^|[=,])userns($|[,])|^userns$|^name=userns([,]|$)' <<< "$sec"; then
        say_bad "$(t 'Docker đang bật userns-remap. izz-immich chưa hỗ trợ tự chuẩn bị ownership PGDATA mới với UID/GID remapping.' \
                     'Docker has userns-remap enabled. izz-immich does not yet support preparing new PGDATA ownership with UID/GID remapping.')"
        return 1
    fi
    return 0
}

database_bound_source() {
    local cid src cfg
    cid=$(svc_cid_all database immich_postgres)
    if [ -n "$cid" ]; then
        src=$(docker inspect "$cid" --format '{{range .Mounts}}{{if eq .Destination "/var/lib/postgresql/data"}}{{.Source}}{{end}}{{end}}' 2>/dev/null) || src=""
        if [ -n "$src" ]; then realpath -m "$src"; return 0; fi
    fi

    # No container may exist during disaster recovery or after `compose down`.
    # Ask Compose for its canonical JSON model instead of parsing serialized
    # YAML with indentation/key-order assumptions. Compose expands short volume
    # notation here, so the service volume can be selected structurally.
    cfg=$(cd "$APP_DIR" 2>/dev/null && docker compose config --format json 2>/dev/null) || return 1
    if command -v jq >/dev/null 2>&1; then
        src=$(printf '%s' "$cfg" | jq -r '
            first(.services.database.volumes[]?
                | select(type == "object" and .type == "bind" and .target == "/var/lib/postgresql/data")
                | .source // empty) // empty' 2>/dev/null) || src=""
    elif command -v python3 >/dev/null 2>&1; then
        src=$(printf '%s' "$cfg" | python3 -c '
import json, sys
try:
    doc = json.load(sys.stdin)
    vols = doc.get("services", {}).get("database", {}).get("volumes", [])
    for v in vols:
        if isinstance(v, dict) and v.get("type") == "bind" and v.get("target") == "/var/lib/postgresql/data":
            src = v.get("source", "")
            if src:
                print(src)
                break
except Exception:
    pass
' 2>/dev/null) || src=""
    else
        log "database_bound_source: no JSON parser (jq/python3)"
        return 1
    fi
    [[ "$src" == /* ]] || return 1
    realpath -m "$src"
}
# THE definition of "Immich is healthy", shared by the dashboard, every
# verification and the network transaction: Immich's own ping endpoint must
# answer "pong". An HTTP status alone (404, 500, or another service on the
# same port) is no proof. Two endpoint names cover old and new releases.
immich_http_ok() {
    local base="$1" body p
    for p in /api/server/ping /api/server-info/ping; do
        body=$(curl -s --max-time "${2:-5}" "${base}${p}" 2>/dev/null) || continue
        [[ "$body" == *pong* ]] && return 0
    done
    return 1
}

# Intel / AMD: the render node must exist on the host AND be visible inside
# the containers that use it.
verify_dri() {
    local rc=0 cid
    if ls /dev/dri/renderD* >/dev/null 2>&1; then
        say_ok "$(t 'Máy chủ có render node' 'Host render node present'): $(ls /dev/dri/renderD* 2>/dev/null | tr '\n' ' ')"
    else
        say_bad "$(t 'Không có /dev/dri/renderD* — thiếu driver đồ hoạ?' 'No /dev/dri/renderD* — graphics driver missing?')"; rc=1
    fi
    cid=$(svc_cid immich-server immich_server)
    if [ -n "$cid" ]; then
        if docker exec "$cid" sh -c 'ls /dev/dri/renderD*' >/dev/null 2>&1; then
            say_ok "$(t 'immich-server thấy GPU' 'immich-server sees the GPU')"
        else
            say_bad "$(t 'immich-server KHÔNG thấy /dev/dri' 'immich-server does NOT see /dev/dri')"; rc=1
        fi
    fi
    if [ "$GPU_TYPE" = "INTEL" ]; then
        cid=$(svc_cid immich-machine-learning immich_machine_learning)
        if [ -n "$cid" ]; then
            if docker exec "$cid" sh -c 'ls /dev/dri/renderD*' >/dev/null 2>&1; then
                say_ok "$(t 'Máy học (OpenVINO) thấy GPU' 'Machine learning (OpenVINO) sees the GPU')"
            else
                say_bad "$(t 'Máy học KHÔNG thấy /dev/dri' 'Machine learning does NOT see /dev/dri')"; rc=1
            fi
        fi
    fi
    return "$rc"
}

# Ground truth for the Immich port: what is ACTUALLY listening.
# Local addresses of listening TCP sockets on a port (column 4 of `ss -Htln`).
# Only the LOCAL column may be inspected: the peer column of every listening
# socket is "0.0.0.0:*" / "[::]:*", so grepping whole lines would report every
# port as open to the LAN.
port_local_addrs() {
    ss -Htln "sport = :$1" 2>/dev/null | awk '{print $4}' || true
}

LOOPBACK_RE='^(127\.[0-9.]+|\[::1\]|\[::ffff:127\.[0-9.]+\])(%[^:]*)?:'
TAILNET_RE='^(100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.[0-9.]+|\[fd7a:115c:a1e0:[^]]*\])(%[^:]*)?:'

port_is_loopback_only() {
    local a; a=$(port_local_addrs "$1")
    [ -n "$a" ] || return 1
    ! grep -qvE "$LOOPBACK_RE" <<< "$a"
}

# True when something listens on an address reachable from the LAN: wildcard
# (0.0.0.0, [::], *) or a specific non-loopback, non-Tailscale address.
port_is_lan_open() {
    local a; a=$(port_local_addrs "$1")
    [ -n "$a" ] || return 1
    a=$(grep -vE "$LOOPBACK_RE" <<< "$a" || true)   # captured, not piped into grep -q (SIGPIPE)
    [ -n "$a" ] && grep -qvE "$TAILNET_RE" <<< "$a"
}

# Validate a DATA path before any destructive operation (mv / rm).
# APP_DIR is validated at setup, but DB_DATA_LOCATION and UPLOAD_LOCATION come
# from a .env that may be old, hand-edited or restored from a backup set. A
# wrong value must never lead to moving or deleting a system directory, the
# app directory itself, or anything that is not actually Immich data — so the
# path must be canonical AND carry a marker proving what it is.
validate_data_path() {
    local kind="$1" p="${2%/}" r d found=false
    VALID_PATH=""
    if [ -z "$p" ]; then say_bad "$(t 'Đường dẫn dữ liệu RỖNG trong .env' 'Data path is EMPTY in .env')"; return 1; fi
    [[ "$p" == /* ]] || { say_bad "$(t 'Đường dẫn dữ liệu không tuyệt đối' 'Data path is not absolute'): $p"; return 1; }
    [[ "$p" =~ ^[A-Za-z0-9._/-]+$ ]] || { say_bad "$(t 'Đường dẫn chứa ký tự không an toàn' 'Path contains unsafe characters'): $p"; return 1; }
    r=$(realpath -e "$p" 2>/dev/null) || { say_bad "$(t 'Đường dẫn không tồn tại' 'Path does not exist'): $p"; return 1; }
    [ "$r" = "$p" ] || { say_bad "$(t "Đường dẫn chứa symlink hoặc '..' (thực tế: $r)" "Path contains a symlink or '..' (resolves to $r)")"; return 1; }
    case "$r" in
        /|/bin|/boot|/dev|/etc|/home|/lib|/lib32|/lib64|/media|/mnt|/opt|/proc|/root|/run|/sbin|/snap|/srv|/sys|/tmp|/usr|/var|/var/lib|/var/log|\
        /bin/*|/boot/*|/dev/*|/etc/*|/lib/*|/proc/*|/run/*|/sbin/*|/sys/*|/usr/*|/var/log/*)
            say_bad "$(t 'Không chấp nhận vị trí hệ thống' 'System location refused'): $r"; return 1 ;;
    esac
    [ "$r" = "$APP_DIR" ] && { say_bad "$(t 'Đường dẫn dữ liệu trùng thư mục ứng dụng' 'Data path equals the app directory')"; return 1; }
    case "${APP_DIR}/" in "$r"/*) say_bad "$(t 'Đường dẫn dữ liệu chứa cả thư mục ứng dụng' 'Data path contains the app directory')"; return 1 ;; esac
    case "$r" in "$BACKUP_MOUNT"|"$BACKUP_MOUNT"/*|"$SRC_PREFIX"*) say_bad "$(t 'Đường dẫn nằm trên ổ sao lưu/nguồn' 'Path is on the backup/source disk')"; return 1 ;; esac
    case "$kind" in
        db)
            db_dir_has_cluster "$r" || { say_bad "$(t "Không phải thư mục dữ liệu PostgreSQL (thiếu PG_VERSION): $r" "Not a PostgreSQL data directory (no PG_VERSION): $r")"; return 1; }
            if mountpoint -q "$r"; then
                say_bad "$(t "$r là một điểm mount riêng — không thể chuyển an toàn; cần khôi phục thủ công" \
                             "$r is a separate mountpoint — it cannot be moved safely; restore manually")"
                return 1
            fi ;;
        lib)
            for d in upload library thumbs encoded-video profile; do [ -d "$r/$d" ] && found=true; done
            [ "$found" = true ] || { say_bad "$(t "Không giống thư viện Immich: $r" "Does not look like an Immich library: $r")"; return 1; } ;;
    esac
    VALID_PATH="$r"
}


# Restore accepts either an existing, positively identified Immich data path
# OR a new/empty destination for disaster recovery. Non-empty unknown content
# is always refused. Structural protections match validate_data_path().
RESTORE_PATH_HAS_DATA=false
existing_parent() {
    local p="$1"
    while [ ! -e "$p" ] && [ "$p" != "/" ]; do p=$(dirname "$p"); done
    [ -d "$p" ] && printf '%s' "$p"
}

# Deepest fstab mountpoint that should contain PATH. libmount/findmnt parses
# /etc/fstab for us (escaping, bind entries, whitespace, etc.); we only choose
# the deepest configured TARGET that is an ancestor of PATH. This deliberately
# does NOT use `findmnt -T PATH` alone: -T sees the currently mounted parent
# filesystem and would miss a configured-but-unmounted mountpoint, which is the
# exact disaster-recovery hazard this guard is meant to catch.
fstab_mount_ancestor() {
    local path="${1%/}" mp best=""
    [ -r /etc/fstab ] || return 0
    command -v findmnt >/dev/null 2>&1 || return 1

    while IFS= read -r mp; do
        [ -n "$mp" ] || continue
        [[ "$mp" == /* ]] || continue
        [ "$mp" != "/" ] && mp="${mp%/}"
        if [ "$mp" = "/" ] || [ "$path" = "$mp" ] || [[ "$path" == "$mp/"* ]]; then
            [ ${#mp} -gt ${#best} ] && best="$mp"
        fi
    done < <(findmnt --fstab --list --noheadings --output TARGET 2>/dev/null)

    [ -n "$best" ] && printf '%s' "$best"
}

restore_expected_mount_ok() {  # <absolute destination>
    local p="${1%/}" expected
    expected=$(fstab_mount_ancestor "$p")
    if [ -n "$expected" ] && [ "$expected" != "/" ] && ! findmnt -rn -M "$expected" >/dev/null 2>&1; then
        say_bad "$(t "Đích $p nằm dưới điểm gắn $expected có trong /etc/fstab nhưng điểm gắn này CHƯA được mount.\nDừng để tránh ghi nhầm dữ liệu lên filesystem cha/ổ hệ thống." \
                     "Target $p is below $expected, which is configured in /etc/fstab but is NOT mounted.\nStopped to avoid writing recovery data to the parent/system filesystem.")"
        return 1
    fi
    return 0
}
validate_restore_data_path() {  # <db|lib> <absolute-path>
    local kind="$1" p="${2%/}" r d found=false parent
    VALID_PATH=""; RESTORE_PATH_HAS_DATA=false
    [ -n "$p" ] || { say_bad "$(t 'Đường dẫn restore rỗng' 'Restore path is empty')"; return 1; }
    [[ "$p" == /* ]] || { say_bad "$(t 'Đường dẫn restore không tuyệt đối' 'Restore path is not absolute'): $p"; return 1; }
    [[ "$p" =~ ^[A-Za-z0-9._/-]+$ ]] || { say_bad "$(t 'Đường dẫn restore chứa ký tự không an toàn' 'Restore path contains unsafe characters'): $p"; return 1; }
    r=$(realpath -m "$p" 2>/dev/null) || return 1
    [ "$r" = "$p" ] || { say_bad "$(t 'Đường dẫn restore chứa symlink hoặc ..' 'Restore path contains a symlink or ..'): $p"; return 1; }
    case "$r" in
        /|/bin|/boot|/dev|/etc|/home|/lib|/lib32|/lib64|/media|/mnt|/opt|/proc|/root|/run|/sbin|/snap|/srv|/sys|/tmp|/usr|/var|/var/lib|/var/log|\
        /bin/*|/boot/*|/dev/*|/etc/*|/lib/*|/proc/*|/run/*|/sbin/*|/sys/*|/usr/*|/var/log/*)
            say_bad "$(t 'Không chấp nhận vị trí hệ thống' 'System location refused'): $r"; return 1 ;;
    esac
    [ "$r" = "$APP_DIR" ] && { say_bad "$(t 'Đường dẫn dữ liệu trùng thư mục ứng dụng' 'Data path equals the app directory')"; return 1; }
    case "${APP_DIR}/" in "$r"/*) say_bad "$(t 'Đường dẫn dữ liệu chứa cả thư mục ứng dụng' 'Data path contains the app directory')"; return 1 ;; esac
    case "$r" in "$BACKUP_MOUNT"|"$BACKUP_MOUNT"/*|"$SRC_PREFIX"*) say_bad "$(t 'Đường dẫn nằm trên ổ sao lưu/nguồn' 'Path is on the backup/source disk')"; return 1 ;; esac

    if [ -e "$r" ]; then
        [ -d "$r" ] || { say_bad "$(t 'Đích restore không phải thư mục' 'Restore target is not a directory'): $r"; return 1; }
        case "$kind" in
            db)
                if db_dir_has_cluster "$r"; then
                    validate_data_path db "$r" || return 1
                    RESTORE_PATH_HAS_DATA=true
                elif [ -n "$(ls -A "$r" 2>/dev/null)" ]; then
                    say_bad "$(t 'Thư mục database không trống nhưng không có PG_VERSION' 'Database target is non-empty but has no PG_VERSION'): $r"; return 1
                fi ;;
            lib)
                for d in upload library thumbs encoded-video profile; do [ -d "$r/$d" ] && found=true; done
                if [ "$found" = true ]; then
                    validate_data_path lib "$r" || return 1
                    RESTORE_PATH_HAS_DATA=true
                elif [ -n "$(ls -A "$r" 2>/dev/null)" ]; then
                    say_bad "$(t 'Thư mục thư viện không trống nhưng không giống Immich' 'Library target is non-empty but does not look like Immich'): $r"; return 1
                fi ;;
        esac
    else
        parent=$(existing_parent "$(dirname "$r")")
        [ -n "$parent" ] || { say_bad "$(t 'Không tìm được thư mục cha hợp lệ cho restore' 'No valid existing parent for restore'): $r"; return 1; }
    fi
    VALID_PATH="$r"
}

# ---- COMPOSE_FILE: manage ONLY our own entry ---------------------------------
# Users may list their own overrides (storage, networking, reverse proxy...)
# in COMPOSE_FILE. izz-immich adds or removes exactly one element and keeps
# every other entry and its order.
compose_files() {
    local v; v=$(env_get COMPOSE_FILE "$1")
    [ -z "$v" ] && v="docker-compose.yml"
    tr ':' '\n' <<< "$v" | sed '/^$/d'
}

compose_file_add() {
    local env="$1" f="$2" list
    list=$(compose_files "$env")
    grep -qxF "$f" <<< "$list" && return 0
    env_set COMPOSE_FILE "$(printf '%s\n%s\n' "$list" "$f" | sed '/^$/d' | paste -sd: -)" "$env"
}

compose_file_remove() {
    local env="$1" f="$2" list
    list=$(compose_files "$env" | grep -vxF "$f") || list=""
    if [ -z "$list" ] || [ "$list" = "docker-compose.yml" ]; then
        sed -i '/^COMPOSE_FILE=/d' "$env"          # back to the Compose default
    else
        env_set COMPOSE_FILE "$(paste -sd: - <<< "$list")" "$env"
    fi
}

# Does the BASE compose already carry hardware acceleration? This is only a
# detection, never grounds for rewriting the file: uncommenting "extends:" is
# exactly how Immich's own documentation enables acceleration, users add
# /dev/dri themselves, and such files may hold volumes, labels or networks
# that a rebuild would silently drop.
base_compose_has_accel() {
    local f="$1/docker-compose.yml"
    grep -qE 'immich-machine-learning:\$\{IMMICH_VERSION:-release\}-(cuda|openvino|rocm|armnn|rknn)' "$f" 2>/dev/null && return 0
    grep -qE '^[[:space:]]+extends:' "$f" 2>/dev/null && return 0
    grep -qE '/dev/dri|driver:[[:space:]]*nvidia' "$f" 2>/dev/null && return 0
    return 1
}

# ---- Docker ---------------------------------------------------------------
# Data of a snap-installed Docker lives under /var/snap/docker and must be
# inventoried from the filesystem: when the snap daemon is broken, "docker ps"
# reports nothing even though containers, images and volumes still exist.
snap_docker_data() {
    local d=/var/snap/docker/common/var-lib-docker
    SNAP_CONTAINERS=0; SNAP_VOLUMES=0; SNAP_SIZE="0"
    [ -d "$d" ] || return 0
    SNAP_CONTAINERS=$(find "$d/containers" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | count_matches .)
    SNAP_VOLUMES=$(find "$d/volumes" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | count_matches .)
    SNAP_SIZE=$(du -sh "$d" 2>/dev/null | cut -f1)
}

# ---- Pending workflows across a reboot -------------------------------------
# A GPU driver needs a reboot in the middle of Setup, Repair or Migration. The
# workflow NAME and its context are saved so that after the reboot the right
# workflow resumes with the SAME directory, port and mode.
set_pending() {   # set_pending <workflow> [KEY=VALUE ...]
    local wf="$1" kv key val
    shift
    local -a pairs=()
    # Context first, workflow marker LAST — all committed in one atomic state
    # transaction. A pending workflow is therefore never visible half-written.
    for kv in "$@"; do
        key="PENDING_${kv%%=*}"; val="${kv#*=}"
        pairs+=("$key" "$val")
    done
    pairs+=("PENDING_WORKFLOW" "$wf")
    state_write_pairs "${pairs[@]}" || {
        say_bad "$(t 'Không lưu được trạng thái tiếp tục — KHÔNG được reboot lúc này' \
                     'Could not save resume state — do NOT reboot now')"
        return 1
    }
}

clear_pending() {
    state_write_pairs \
        PENDING_APP_DIR "" PENDING_PORT "" PENDING_MODE "" PENDING_STAGE "" PENDING_WORKFLOW ""
}

resume_pending() {
    local wf; wf=$(state_get PENDING_WORKFLOW)
    case "$wf" in
        setup)
            # Setup requires complete context; defaults are unsafe because a
            # missing MODE used to turn a reinstall into a fresh install.
            if [ -z "$(state_get PENDING_APP_DIR)" ] || [ -z "$(state_get PENDING_PORT)" ] || [ -z "$(state_get PENDING_MODE)" ]; then
                msg "$(t 'Trạng thái setup đang chờ bị thiếu dữ liệu. Đã DỪNG để tránh ghi đè bản cài hiện có. Hãy xoá trạng thái chờ và chạy Setup/Repair lại từ đầu.' \
                         'Pending setup state is incomplete. STOPPED to avoid overwriting an existing installation. Clear the pending state and start Setup/Repair again.')" 13 78
                return 1
            fi
            setup_wizard resume ;;
        repair)  module_repair resume ;;
        migrate) migrate_recover ;;
        *)       msg "$(t 'Không có quy trình nào đang chờ.' 'No workflow is pending.')" 8 60 ;;
    esac
}

# Read-only at the BLOCK level. A filesystem mounted "ro" may still write:
# ext4 replays its journal, xfs runs log recovery, btrfs replays its log, and
# an activated LV is writable underneath. Marking the block device read-only
# makes the kernel refuse every write regardless of filesystem behaviour; the
# mount options additionally tell each filesystem not to attempt recovery.
set_block_ro() {
    local dev cur
    dev=$(readlink -f "$1")
    cur=$(blockdev --getro "$dev" 2>/dev/null) || return 1
    if [ "$cur" = "0" ]; then
        blockdev --setro "$dev" 2>/dev/null || return 1
        RO_SET+=("$dev")
    fi
    [ "$(blockdev --getro "$dev" 2>/dev/null)" = "1" ]
}

restore_block_rw_if_owned() {
    local dev; dev=$(readlink -f "$1")
    local -a keep=()
    local x found=false
    for x in ${RO_SET[@]+"${RO_SET[@]}"}; do
        if [ "$x" = "$dev" ]; then found=true; else keep+=("$x"); fi
    done
    [ "$found" = true ] || return 0
    if blockdev --setrw "$dev" 2>/dev/null; then
        RO_SET=(${keep[@]+"${keep[@]}"})
        return 0
    fi
    return 1
}

# systemd units + log rotation. Written both at setup and when an older
# generated job is upgraded in place.
backup_install_units() {
    local td="$WORK_DIR/backup-units"
    mkdir -p "$td" || return 1
    cat > "$td/service" <<EOF
[Unit]
Description=izz-immich daily backup
After=docker.service
RequiresMountsFor=${BACKUP_MOUNT}
[Service]
Type=oneshot
ExecStart=/usr/local/bin/izz-immich-backup.sh
SuccessExitStatus=75
EOF
    cat > "$td/timer" <<EOF
[Unit]
Description=Run izz-immich backup at ${BACKUP_ONCALENDAR}
[Timer]
OnCalendar=${BACKUP_ONCALENDAR}
Persistent=true
[Install]
WantedBy=timers.target
EOF
    cat > "$td/logrotate" <<EOF
${LOG_FILE} {
    monthly
    rotate 6
    compress
    missingok
    notifempty
    create 600 root root
}
EOF
    install -m 644 "$td/service" /etc/systemd/system/.izz-immich-backup.service.new || return 1
    install -m 644 "$td/timer" /etc/systemd/system/.izz-immich-backup.timer.new || return 1
    install -m 644 "$td/logrotate" /etc/logrotate.d/.izz-immich.new || return 1
    mv -f /etc/systemd/system/.izz-immich-backup.service.new /etc/systemd/system/izz-immich-backup.service || return 1
    mv -f /etc/systemd/system/.izz-immich-backup.timer.new /etc/systemd/system/izz-immich-backup.timer || return 1
    mv -f /etc/logrotate.d/.izz-immich.new /etc/logrotate.d/izz-immich || return 1
    systemctl daemon-reload
}

# /etc/fstab is edited as a TRANSACTION: backed up first, restored on any
# failure. Something already mounted at BACKUP_MOUNT is only detached when it
# is the disk this tool configured earlier — never a foreign one.
# backup_protect_found_sets — this machine starts using a disk that already
# holds backups (a reinstalled server, a disk from another one). Retention would
# delete the old ones once a few new sets exist, possibly the only good copy.
backup_protect_found_sets() {
    local newest mark="${BACKUP_MOUNT}/.izz-keep-upto"
    newest=$(find "${BACKUP_MOUNT}/sets" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' 2>/dev/null | sort | tail -1)
    [ -n "$newest" ] || return 0
    { printf '%s\n' "$newest" > "${mark}.tmp" && mv -f "${mark}.tmp" "$mark" && [ "$(cat "$mark")" = "$newest" ]; } || {
        say_bad "$(t 'Không ghi được dấu bảo vệ các bộ sao lưu cũ' 'Could not protect the existing backup sets')"; return 1; }
    say_warn "$(t "Ổ này đã có sẵn bộ sao lưu (mới nhất: $newest). Công cụ giữ nguyên, không tự xoá chúng. Nếu bạn vừa cài lại máy, hãy khôi phục trước khi dùng Immich." \
                  "This disk already holds backups (newest: $newest). They are kept and never deleted automatically. If you just reinstalled, restore them before using Immich.")"
}

backup_setup_core() {
    backup_candidates
    if [ ${#BK_ITEMS[@]} -eq 0 ]; then
        msg "$(t "Không tìm thấy ổ phù hợp.

Ổ sao lưu phải:
 • nằm trên ổ VẬT LÝ khác với ổ hệ thống VÀ ổ chứa ảnh/database
 • đã được định dạng ext4, xfs hoặc btrfs

Định dạng ổ bằng ứng dụng Disks rồi thử lại." \
                  "No suitable disk found.

The backup disk must:
 • be a different PHYSICAL disk from the system AND the photo/database disks
 • be formatted as ext4, xfs or btrfs

Format the disk with the Disks app, then try again.")" 16 76
        return 1
    fi

    local uuid fstype opts fbak cur prev old_mounted=false tx="$WORK_DIR/backup-setup-txn"
    uuid=$(whiptail --backtitle "$BACKTITLE" --title "$(t 'CHỌN Ổ SAO LƯU' 'SELECT BACKUP DISK')" \
        --menu "$(t 'Chỉ liệt kê ổ vật lý KHÁC ổ hệ thống và ổ dữ liệu Immich.' 'Only disks physically separate from system and Immich data are listed.')\n\n$(footer_msg)" 20 80 8 \
        "${BK_ITEMS[@]}" 3>&1 1>&2 2>&3) || return 1
    fstype=$(lsblk -no FSTYPE "/dev/disk/by-uuid/$uuid" 2>/dev/null | head -1)
    case "$fstype" in ext4|xfs|btrfs) ;; *) msg "$(t 'Filesystem không hỗ trợ' 'Unsupported filesystem'): $fstype" 8 60; return 1 ;; esac

    clear
    mkdir -p "$tx" || return 1
    prev=$(state_get BACKUP_UUID)
    cp -p /etc/fstab "$tx/fstab" || { say_bad "fstab snapshot"; return 1; }
    for spec in \
        "/usr/local/bin/izz-immich-backup.sh:backup-script" \
        "/etc/systemd/system/izz-immich-backup.service:service" \
        "/etc/systemd/system/izz-immich-backup.timer:timer" \
        "/etc/logrotate.d/izz-immich:logrotate"; do
        local src="${spec%%:*}" dst="${spec#*:}"
        if [ -e "$src" ]; then cp -a "$src" "$tx/$dst" || return 1; echo yes > "$tx/$dst.had"; else echo no > "$tx/$dst.had"; fi
    done
    systemctl is-enabled --quiet izz-immich-backup.timer 2>/dev/null && echo yes > "$tx/timer-enabled" || echo no > "$tx/timer-enabled"
    systemctl is-active --quiet izz-immich-backup.timer 2>/dev/null && echo yes > "$tx/timer-active" || echo no > "$tx/timer-active"

    rollback_backup_setup() {
        say_warn "$(t 'Thiết lập sao lưu chưa hoàn tất — đang trả hệ thống về trạng thái trước đó' 'Backup setup did not complete — restoring the previous state')"
        systemctl disable --now izz-immich-backup.timer >/dev/null 2>&1 || true
        if mountpoint -q "$BACKUP_MOUNT" 2>/dev/null && [ "$(findmnt -no UUID "$BACKUP_MOUNT" 2>/dev/null)" = "$uuid" ] && [ "$uuid" != "$prev" ]; then
            umount "$BACKUP_MOUNT" >/dev/null 2>&1 || true
        fi
        cat "$tx/fstab" > /etc/fstab || true
        for spec in \
            "/usr/local/bin/izz-immich-backup.sh:backup-script" \
            "/etc/systemd/system/izz-immich-backup.service:service" \
            "/etc/systemd/system/izz-immich-backup.timer:timer" \
            "/etc/logrotate.d/izz-immich:logrotate"; do
            local dst="${spec%%:*}" srcn="${spec#*:}"
            if [ "$(cat "$tx/$srcn.had" 2>/dev/null)" = yes ]; then cp -a "$tx/$srcn" "$dst" >/dev/null 2>&1 || true
            else rm -f "$dst"; fi
        done
        systemctl daemon-reload >/dev/null 2>&1 || true
        if [ "$old_mounted" = true ]; then timeout 30 mount -o nosuid,nodev "$BACKUP_MOUNT" >/dev/null 2>&1 || true; fi
        if [ "$(cat "$tx/timer-enabled")" = yes ]; then systemctl enable izz-immich-backup.timer >/dev/null 2>&1 || true; fi
        if [ "$(cat "$tx/timer-active")" = yes ]; then systemctl start izz-immich-backup.timer >/dev/null 2>&1 || true; fi
    }

    if mountpoint -q "$BACKUP_MOUNT" 2>/dev/null; then
        cur=$(findmnt -no UUID "$BACKUP_MOUNT" 2>/dev/null)
        if [ "$cur" = "$uuid" ]; then
            :
        elif [ -n "$prev" ] && [ "$cur" = "$prev" ]; then
            old_mounted=true
            umount "$BACKUP_MOUNT" || { say_bad "$(t 'Không tháo được ổ sao lưu cũ' 'Could not unmount the previous backup disk')"; return 1; }
        else
            say_bad "$(t "$BACKUP_MOUNT đang được dùng bởi một thiết bị KHÁC (UUID $cur) không do izz-immich quản lý — dừng." \
                         "$BACKUP_MOUNT is used by ANOTHER device (UUID $cur) not managed by izz-immich — stopping.")"
            return 1
        fi
    fi

    mkdir -p "$BACKUP_MOUNT" || { rollback_backup_setup; return 1; }
    fbak="${STATE_DIR}/fstab.bak-$(date +%s)"
    cp -p /etc/fstab "$fbak" || { rollback_backup_setup; return 1; }
    opts="defaults,nofail,nosuid,nodev,x-systemd.device-timeout=10s"
    if ! { grep -vE "[[:space:]]${BACKUP_MOUNT}[[:space:]]" "$tx/fstab"; \
           printf 'UUID=%s %s %s %s 0 2\n' "$uuid" "$BACKUP_MOUNT" "$fstype" "$opts"; } > "$tx/fstab.new" \
       || ! cat "$tx/fstab.new" > /etc/fstab; then
        rollback_backup_setup; return 1
    fi
    systemctl daemon-reload || { rollback_backup_setup; return 1; }
    if ! mountpoint -q "$BACKUP_MOUNT"; then timeout 30 mount -o nosuid,nodev "$BACKUP_MOUNT" 2>&1 | tee -a "$LOG_FILE"; fi
    if [ "$(findmnt -no UUID "$BACKUP_MOUNT" 2>/dev/null)" != "$uuid" ]; then
        say_bad "$(t 'Mount thất bại hoặc sai ổ' 'Mount failed or the wrong disk was mounted')"
        rollback_backup_setup; return 1
    fi

    mkdir -p "${BACKUP_MOUNT}/sets" "${BACKUP_MOUNT}/library" || { rollback_backup_setup; return 1; }
    [ "$prev" = "$uuid" ] || backup_protect_found_sets || { rollback_backup_setup; return 1; }
    write_backup_script "$APP_DIR" "$uuid" || { rollback_backup_setup; return 1; }
    backup_install_units || { rollback_backup_setup; return 1; }
    systemctl enable --now izz-immich-backup.timer || { rollback_backup_setup; return 1; }
    if ! systemctl is-enabled --quiet izz-immich-backup.timer || ! systemctl is-active --quiet izz-immich-backup.timer; then
        say_bad "$(t 'Timer chưa hoạt động' 'Timer is not active')"; rollback_backup_setup; return 1
    fi
    state_set BACKUP_UUID "$uuid" || { rollback_backup_setup; return 1; }
    say_ok "$(t "Đã mount đúng ổ và bật sao lưu hằng ngày lúc 03:17" "Mounted the correct disk and enabled daily backup at 03:17") ($fstype, UUID $uuid)"
    return 0
}

# Number of rows in the asset table INSIDE a dump — the exact figure a
# successful load must reproduce. Counted from the dump itself, so no race
# with uploads happening while the backup ran. Prints nothing when the table
# is not found. zcat is read to the end (no head), so no SIGPIPE.
dump_asset_count() {
    local n
    # Stop as soon as the asset COPY terminator is reached. gzip integrity is
    # checked separately before this function, so zcat's expected SIGPIPE is
    # deliberately ignored when awk exits early.
    n=$( { zcat -- "$1" 2>/dev/null || true; } | awk '''
        /^COPY ("public"|public)\.("asset"|"assets"|asset|assets) \(/ { f = 1; seen = 1; next }
        f && $0 == "\\." { print n + 0; done = 1; exit }
        f { n++ }
        END { if (seen && !done) print n + 0 }''' ) || true
    n="${n%%$'\n'*}"
    [[ "$n" =~ ^[0-9]+$ ]] && printf '%s' "$n"
    return 0
}

# psql exits 0 even when SQL statements fail, and ON_ERROR_STOP cannot be
# used: every pg_dumpall output contains statements that fail harmlessly on a
# fresh cluster (CREATE ROLE for the existing superuser, DROP of the current
# user). Errors are therefore classified: known-benign ones are ignored,
# anything else is shown — and the asset count is the objective gate.
restore_unexpected_errors() {
    grep -E '^(psql:.*)?ERROR:' "$1" 2>/dev/null \
      | grep -vE 'role "[^"]+" already exists|current user cannot be dropped|cannot drop the currently open database|database "[^"]+" already exists|extension "[^"]+" already exists' \
      || true
}

asset_count() {  # asset_count <pg_cid> <user> <db>
    local n
    n=$(docker exec "$1" psql -X -U "$2" -d "$3" -tAc 'SELECT count(*) FROM asset' 2>/dev/null) \
      || n=$(docker exec "$1" psql -X -U "$2" -d "$3" -tAc 'SELECT count(*) FROM assets' 2>/dev/null) || n=""
    n=$(tr -d '[:space:]' <<< "$n")
    [[ "$n" =~ ^[0-9]+$ ]] && printf '%s' "$n"
    return 0
}

# A free name for an unfinished database. Never an existing one: mv would put
# the database INSIDE that directory instead of renaming it.
restore_aside_name() {  # restore_aside_name <dbdir> <timestamp>
    local base="$1.failed-$2" n=1 name
    name="$base"
    while [ -e "$name" ] || [ -L "$name" ]; do n=$((n + 1)); name="${base}-${n}"; done
    printf '%s' "$name"
}

# The tool gives up: say why and print commands the user can run by hand. They
# must be right for what is on the disk NOW, and none of them may start Immich
# unless the old database has been put back before it.
restore_fatal() {
    local dbdir="$1" dbold="$2" rbdir="$3" why="$4" i
    local -a cmds=()
    say_bad "$(t "HOÀN TÁC DỪNG LẠI ($why). KHÔNG khởi động Immich để tránh tạo database trống" \
                 "ROLLBACK STOPPED ($why). Immich is NOT started, to avoid creating an empty database")"
    log "RESTORE ROLLBACK FATAL: $why dbdir=$dbdir dbold=$dbold rbdir=$rbdir"
    echo ""
    if [ "${5:-}" = true ]; then       # the old database is already back in place
        echo "$(t 'Database cũ đã về đúng chỗ. Hãy khởi động lại máy, rồi mở Sửa lỗi.' \
                  'The old database is back in place. Restart the machine, then open Repair.')"
        return 0
    fi
    if [ -z "$dbold" ]; then
        echo "$(t 'Không có database cũ để quay lại. Hãy vào Sao lưu & khôi phục và chạy lại Khôi phục.' \
                  'There is no old database to return to. Open Backup & restore and run Restore again.')"
        echo "$(t 'Đừng tự khởi động Immich trước khi khôi phục xong.' 'Do not start Immich yourself before the restore is finished.')"
        return 0
    fi
    if ! db_dir_has_cluster "$dbold"; then
        echo "$(t 'Không thấy database cũ tại:' 'The old database is not found at:')"
        echo "  $dbold"
        echo "$(t 'Thường là do ổ đĩa chưa được gắn. Hãy gắn ổ hoặc khởi động lại máy, rồi mở lại Sửa lỗi.' \
                  'Usually its disk is not attached. Attach the disk or restart the machine, then open Repair again.')"
        echo "$(t 'Đừng tự khởi động Immich và đừng tạo tài khoản mới.' 'Do not start Immich yourself and do not create a new account.')"
        return 0
    fi
    cmds+=("cd '$APP_DIR'")
    if [ -f "$rbdir/.env" ] && [ -f "$rbdir/docker-compose.yml" ]; then
        cmds+=("sudo cp -p '$rbdir/.env' '$rbdir/docker-compose.yml' '$APP_DIR/'")
    else
        echo "$(t '⚠️  Không còn bản chụp cấu hình cũ. Mật khẩu và phiên bản trong .env có thể không khớp database cũ: hãy kiểm tra trước lệnh cuối.' \
                  '⚠️  The old config snapshot is missing. The password and version in .env may not match the old database: check them before the last command.')"
    fi
    cmds+=("sudo docker compose down")
    [ -e "$dbdir" ] && cmds+=("sudo mv -T '$dbdir' '$(restore_aside_name "$dbdir" "$(date +%Y%m%d-%H%M%S)")'")
    cmds+=("sudo mv -T '$dbold' '$dbdir'" "sudo docker compose up -d")
    echo "$(t 'Khôi phục thủ công: chạy lần lượt TỪNG lệnh (không gõ số thứ tự). Lệnh nào báo lỗi thì DỪNG, đừng chạy lệnh sau.' \
              'Manual recovery: run the commands ONE BY ONE (without the numbers). If one fails, STOP and do not run the next.')"
    for i in "${!cmds[@]}"; do printf '  %d) %s\n' "$((i + 1))" "${cmds[$i]}"; done
}

restore_docker_down_msg() {  # restore_docker_down_msg <dbold>
    local old=""
    [ -n "$1" ] && old=$(t "
Database cũ vẫn ở tại:
$1
" "
The old database is still at:
$1
")
    log "RESTORE: Docker could not be started, rollback postponed, dbold=${1:-none}"
    msg "$(t "Docker không khởi động được, nên công cụ DỪNG ở đây. Không database nào bị di chuyển.
$old
Hãy khởi động lại máy, rồi mở Sửa lỗi. Xem lỗi Docker:
journalctl -u docker -n 50" \
             "Docker could not be started, so the tool STOPS here. No database was moved.
$old
Restart the machine, then open Repair. Docker's own error:
journalctl -u docker -n 50")" 17 78
}

restore_put_config_back() {  # restore_put_config_back <rbdir>
    cp -p "$1/.env" "$1/docker-compose.yml" "${APP_DIR}/" \
        && cmp -s "$1/.env" "${APP_DIR}/.env" && cmp -s "$1/docker-compose.yml" "${APP_DIR}/docker-compose.yml" || return 1
    if [ -f "$1/${HWACCEL_FILE}" ] && ! cp -p "$1/${HWACCEL_FILE}" "${APP_DIR}/"; then
        say_warn "$(t 'Không chép lại được cấu hình tăng tốc phần cứng' 'Could not copy the hardware acceleration config back'): ${HWACCEL_FILE}"
    fi
    return 0
}

# Move <dbold> to <dbdir> and prove that this very database arrived. mv -T never
# nests: it fails when <dbdir> is a directory with anything in it.
restore_put_db_back() {  # restore_put_db_back <dbdir> <dbold>
    local id; id=$(restore_db_id "$2")
    db_dir_has_cluster "$2" && mv -T "$2" "$1" \
        && [ ! -e "$2" ] && db_dir_has_cluster "$1" && [ "$(restore_db_id "$1")" = "$id" ]
}

# The restore stopped right around the first move, with the original config still
# in place and nothing loaded. Start Immich only on the original database.
restore_undo_move() {  # restore_undo_move <dbdir> <dbold> <rbdir> <port>
    if [ -e "$2" ]; then
        restore_put_db_back "$1" "$2" || { restore_fatal "$1" "$2" "$3" "mv original-db"; return 1; }
    elif ! db_dir_has_cluster "$1"; then
        restore_fatal "$1" "$2" "$3" "mv original-db"; return 1
    fi
    restore_unmark || say_warn "$(t 'Không xoá được dấu phục hồi (ổ đầy?)' 'The recovery marker could not be cleared (disk full?)')"
    say_ok "$(t 'Database cũ ở đúng chỗ' 'The old database is in place'): $1"
    (cd "$APP_DIR" && docker compose up -d) >>"$LOG_FILE" 2>&1
    verify_immich "$APP_DIR" "$4"
}

# True when a process works inside <dir>. Every PostgreSQL process keeps its data
# directory as working directory; device:inode also matches inside a container.
restore_dir_in_use() {  # restore_dir_in_use <dir>
    local want c
    c=$(pg_cluster_dir "$1") || c="$1"
    want=$(stat -c %d:%i "$c") || return 0         # unreadable: assume it is used
    for c in /proc/[0-9]*/cwd; do
        [ "$(stat -L -c %d:%i "$c" 2>/dev/null)" = "$want" ] && return 0
    done
    return 1
}

# Put the pre-restore state back. Every step must succeed before the next may
# run; services are NEVER started unless the original database is back in
# place — otherwise PostgreSQL would initialise an EMPTY database there.
restore_rollback() {
    local dbdir="$1" dbold="$2" rbdir="$3" ts="$4" port="$5" pg marked=false aside="" f kept home=false
    [ "$(state_get RESTORE_IN_PROGRESS)" = "1" ] && [ "$(state_get RESTORE_DBOLD)" = "$dbold" ] && marked=true
    say_info "$(t 'Đang dọn phần khôi phục dở và trả lại trạng thái trước đó...' 'Setting the unfinished restore aside and returning to the previous state...')"

    # Everything that can be checked is checked before anything is moved.
    if ! restore_expected_mount_ok "$dbdir"; then
        msg "$(t 'Ổ đĩa chứa database CHƯA được gắn. Chưa di chuyển gì. Gắn ổ rồi mở Sửa lỗi.' \
                 'The disk holding the database is NOT mounted. Nothing was moved. Attach it, then open Repair.')" 10 78
        return 1
    fi
    if [ -n "$dbold" ] && ! db_dir_has_cluster "$dbold"; then
        restore_fatal "$dbdir" "$dbold" "$rbdir" "$(t 'không thấy database cũ' 'the old database is not found')"; return 1
    fi
    # Docker is off and the database folder is empty: starting Docker now could
    # start PostgreSQL there and create a new database. Move the old one home
    # first (below). In every other case Docker must run, to prove it stopped.
    if [ -n "$dbold" ] && ! docker info >/dev/null 2>&1 && [ -z "$(ls -A "$dbdir" 2>/dev/null)" ]; then
        if restore_dir_in_use "$dbold"; then restore_docker_down_msg "$dbold"; return 1; fi
        home=true
    else
        ensure_docker_running || { restore_docker_down_msg "$dbold"; return 1; }
    fi
    # The config in use now may be the only copy of a later password or path.
    kept="${rbdir}/replaced-${ts}"
    for f in .env docker-compose.yml; do
        [ -f "${APP_DIR}/$f" ] || continue
        if ! { mkdir -p "$kept" && cp -p "${APP_DIR}/$f" "$kept/" && cmp -s "${APP_DIR}/$f" "$kept/$f"; }; then
            restore_fatal "$dbdir" "$dbold" "$rbdir" "$(t 'không cất được cấu hình hiện tại, ổ đầy?' 'the current config could not be saved, disk full?')"; return 1
        fi
    done

    if [ "$home" = true ]; then
        restore_put_config_back "$rbdir" || { restore_fatal "$dbdir" "$dbold" "$rbdir" "config"; return 1; }
        restore_put_db_back "$dbdir" "$dbold" || { restore_fatal "$dbdir" "$dbold" "$rbdir" "mv original-db"; return 1; }
        restore_unmark || say_warn "$(t 'Không xoá được dấu phục hồi (ổ đầy?)' 'The recovery marker could not be cleared (disk full?)')"
        say_ok "$(t 'Database đã về đúng chỗ' 'The database is back in place'): $dbdir"
        if ! ensure_docker_running; then
            msg "$(t "Database đã về đúng chỗ, nhưng Docker không khởi động được nên Immich chưa chạy.

Hãy khởi động lại máy, rồi mở Sửa lỗi. Xem lỗi Docker:
journalctl -u docker -n 50" \
                     "The database is back in place, but Docker could not be started, so Immich is not running.

Restart the machine, then open Repair. Docker's own error:
journalctl -u docker -n 50")" 13 78
            return 1
        fi
    fi

    pg=$(svc_cid_all database immich_postgres)
    if ! (cd "$APP_DIR" && docker compose down) >>"$LOG_FILE" 2>&1; then
        # The Compose file taken from the backup set may be the broken part: the
        # previous one was valid, and it names the same project.
        if ! restore_put_config_back "$rbdir" || ! (cd "$APP_DIR" && docker compose down) >>"$LOG_FILE" 2>&1; then
            restore_fatal "$dbdir" "$dbold" "$rbdir" "$(t 'không dừng được Immich' 'Immich could not be stopped')" "$home"; return 1
        fi
    fi
    if ! docker info >/dev/null 2>&1; then
        restore_fatal "$dbdir" "$dbold" "$rbdir" "$(t 'không chứng minh được Docker/Postgres đã dừng' 'could not prove Docker/Postgres stopped')" "$home"; return 1
    fi
    if [ -n "$pg" ] && docker inspect "$pg" >/dev/null 2>&1 \
       && [ "$(docker inspect -f '{{.State.Running}}' "$pg" 2>/dev/null)" = "true" ]; then
        restore_fatal "$dbdir" "$dbold" "$rbdir" "$(t 'Postgres vẫn chạy sau khi dừng' 'Postgres still running after stop')" "$home"; return 1
    fi
    if [ "$home" != true ]; then
        # rmdir only ever removes an EMPTY directory; anything else is renamed.
        if [ -e "$dbdir" ] && ! rmdir "$dbdir" 2>/dev/null; then
            aside=$(restore_aside_name "$dbdir" "$ts")
            if ! { mv -T "$dbdir" "$aside" && [ -e "$aside" ] && [ ! -e "$dbdir" ]; }; then
                restore_fatal "$dbdir" "$dbold" "$rbdir" "mv failed-db"; return 1
            fi
            say_info "$(t 'Phần khôi phục dở được giữ tại' 'The unfinished database is kept at'): $aside"
        fi

        if ! restore_put_config_back "$rbdir"; then
            restore_fatal "$dbdir" "$dbold" "$rbdir" "config"; return 1
        fi
        say_ok "$(t 'Cấu hình cũ đã được khôi phục' 'Previous configuration restored')"

        if [ -z "$dbold" ]; then
            # There was no original database. The marker STAYS: without it, Repair
            # would start PostgreSQL on an empty folder and all would look fine.
            [ -n "$aside" ] && aside=$(t "
Phần nạp dở được giữ tại:
$aside
" "
The unfinished part is kept at:
$aside
")
            msg "$(t "Khôi phục vào ổ mới CHƯA thành công. Không có database cũ để quay lại, nên Immich đang DỪNG.
$aside
Hãy vào Sao lưu & khôi phục và chạy lại Khôi phục (có thể chọn bộ sao lưu khác)." \
                     "The restore onto the new disk did NOT succeed. There is no old database to return to, so Immich is STOPPED.
$aside
Open Backup & restore and run Restore again (you may pick another backup set).")" 16 78
            return 1
        fi

        if ! restore_put_db_back "$dbdir" "$dbold"; then
            restore_fatal "$dbdir" "$dbold" "$rbdir" "mv original-db"; return 1
        fi
        say_ok "$(t 'Database đã về đúng chỗ' 'The database is back in place'): $dbdir"
        restore_unmark || say_warn "$(t 'Không xoá được dấu phục hồi (ổ đầy?)' 'The recovery marker could not be cleared (disk full?)')"
    fi

    # Last look before starting: the files must hold the database now.
    if ! db_start_state "$APP_DIR" && [ "$DB_STATE" != unknown ]; then
        refuse_unsafe_db_start "$APP_DIR"; return 1
    fi
    (cd "$APP_DIR" && docker compose up -d) 2>&1 | tee -a "$LOG_FILE"
    firewall_sync_after_compose || log "firewall sync after the rollback failed (the user was told)"
    if verify_immich "$APP_DIR" "$port"; then
        if [ "$marked" = true ]; then
            msg "$(t 'Đã quay về trạng thái trước khi khôi phục. Hệ thống hoạt động như cũ.' \
                     'Returned to the pre-restore state. The system works as before.')" 9 72
        else
            msg "$(t "Immich đang chạy với bản database cất ngày $(restore_copy_date "$dbold").

Hãy mở Immich và xem ảnh có đủ không. Ảnh thêm sau ngày đó có thể không hiện, nhưng file ảnh vẫn còn trên ổ." \
                     "Immich is running with the database copy set aside on $(restore_copy_date "$dbold").

Open Immich and check that your photos are there. Photos added after that date may not appear, but the files are still on the disk.")" 13 76
        fi
    else
        msg "$(t "Database và cấu hình cũ đã về đúng chỗ nhưng Immich chưa xác minh được.
Xem: cd $APP_DIR && docker compose logs --tail 50" \
                 "Old database and config are back but Immich could not be verified.
See: cd $APP_DIR && docker compose logs --tail 50")" 11 76
        return 1
    fi
}

# Tailscale Serve mapping target for one HTTPS listener. The tool never
# overwrites a listener it does not already own. 1 = could not be measured, which
# is not "free".
serve_https_target() {  # <port>; 443 means the default root listener
    local port="$1" out
    out=$(quick 10 tailscale serve status 2>/dev/null) || return 1
    awk -v p="$port" '
        /^https:\/\// {
            u=$1; active=0
            if (p == "443") {
                if (u !~ /:[0-9]+$/) active=1
            } else if (u ~ (":" p "$") ) active=1
            next
        }
        active && index($0, "|-- / proxy ") == 1 { print $NF; exit }
    ' <<< "$out"
}
serve_root_target() { serve_https_target 443; }

# Anything besides UFW managing the firewall? Only UFW is snapshotted and
# restored; rules owned by other tools would not survive "ufw reset".
foreign_firewall() {
    local out
    systemctl is-active --quiet firewalld 2>/dev/null && echo "firewalld"
    systemctl is-active --quiet nftables 2>/dev/null && echo "nftables.service"
    out=$(iptables-save 2>/dev/null) || true
    grep -E '^:' <<< "$out" | awk '{print substr($1, 2)}' \
        | grep -vE '^(INPUT|OUTPUT|FORWARD|PREROUTING|POSTROUTING)$|^ufw6?-|^DOCKER|^ts-|^f2b-' | sort -u
    return 0
}

boot_mode() { if [ -d /sys/firmware/efi ]; then echo uefi; else echo bios; fi; }

migrate_prepare() {
    clear
    banner "$(t 'CHUẨN BỊ CHUYỂN MÁY' 'MIGRATION PREPARATION')"
    {
        echo "# izz-immich hardware profile"
        echo "date=$(date '+%F %T')"
        echo "cpu=$(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2- | xargs)"
        echo "gpu_type=$GPU_TYPE"
        echo "boot_mode=$(boot_mode)"
        echo "app_dir=$APP_DIR"
        echo "port=$(get_current_port "$APP_DIR")"
        echo "root_uuid=$(findmnt -no UUID / 2>/dev/null)"
        echo "esp_uuid=$(findmnt -no UUID /boot/efi 2>/dev/null)"
        echo "immich_version=$(env_get IMMICH_VERSION "${APP_DIR}/.env")"
    } > "$MIGRATE_FILE"
    say_ok "$(t 'Đã lưu hồ sơ' 'Profile saved'): $MIGRATE_FILE"
    echo ""
    hr; echo " $(t 'KIỂM TRA TRƯỚC KHI RÚT Ổ' 'PRE-FLIGHT CHECKS')"; hr
    local up; up=$(env_get UPLOAD_LOCATION "${APP_DIR}/.env")
    if [[ "$up" == /* ]]; then say_ok "$(t '.env dùng đường dẫn tuyệt đối' '.env uses absolute paths')"
    else say_bad "$(t '.env dùng đường dẫn TƯƠNG ĐỐI — sẽ hỏng ở máy mới!' '.env uses RELATIVE paths — will break on the new machine!')"; fi
    if grep -q "^UUID=" /etc/fstab; then say_ok "$(t 'fstab dùng UUID' 'fstab uses UUID')"
    else say_warn "$(t 'fstab không dùng UUID' 'fstab does not use UUID')"; fi
    if [ "$(boot_mode)" = uefi ]; then
        if grep -q "[[:space:]]/boot/efi[[:space:]]" /etc/fstab; then say_ok "$(t '/boot/efi có trong fstab' '/boot/efi is in fstab')"
        else say_bad "$(t '/boot/efi KHÔNG có trong fstab' '/boot/efi NOT in fstab')"; fi
    else
        say_info "$(t 'Máy đang khởi động kiểu Legacy BIOS' 'This machine boots in Legacy BIOS mode')"
    fi
    if [[ "$(env_get IMMICH_VERSION "${APP_DIR}/.env")" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        say_ok "$(t 'Đã ghim phiên bản Immich' 'Immich version is pinned')"
    else
        say_warn "$(t 'Chưa ghim phiên bản' 'Version not pinned')"
        ask "$(t 'Ghim phiên bản đang chạy ngay?' 'Pin the running version now?')" 9 60 && pin_running_version
    fi
    echo ""
    # Editing Compose alone is not enough: existing containers carry restart
    # policy in Docker metadata. Snapshot BOTH the exact compose file and every
    # container policy, then verify all policies are really "no" before commit.
    if ask "$(t 'Tắt tự khởi động container cho tới khi máy mới được xác minh?' \
                'Disable container auto-start until the new machine is verified?')" 10 76; then
        local ids cid name pol mig_ok=true
        ids=$(cd "$APP_DIR" && docker compose ps -aq 2>/dev/null) || ids=""
        cp -p "${APP_DIR}/docker-compose.yml" "$MIGRATE_COMPOSE" || { say_bad "compose snapshot"; return 1; }
        : > "$MIGRATE_POLICIES" || return 1
        for cid in $ids; do
            name=$(docker inspect -f '{{.Name}}' "$cid" 2>/dev/null | sed 's#^/##') || { mig_ok=false; break; }
            pol=$(docker inspect -f '{{.HostConfig.RestartPolicy.Name}}' "$cid" 2>/dev/null) || { mig_ok=false; break; }
            printf '%s|%s|%s\n' "$cid" "$name" "${pol:-no}" >> "$MIGRATE_POLICIES" || { mig_ok=false; break; }
            docker update --restart=no "$cid" >/dev/null 2>&1 || { mig_ok=false; break; }
            [ "$(docker inspect -f '{{.HostConfig.RestartPolicy.Name}}' "$cid" 2>/dev/null)" = "no" ] || { mig_ok=false; break; }
        done
        if [ "$mig_ok" = true ]; then
            sed -i 's|restart: always|restart: "no"|g' "${APP_DIR}/docker-compose.yml" || mig_ok=false
            (cd "$APP_DIR" && docker compose config >/dev/null 2>&1) || mig_ok=false
        fi
        if [ "$mig_ok" != true ]; then
            say_bad "$(t 'Không xác minh được việc tắt auto-start — đang trả lại chính sách cũ' 'Could not verify auto-start disabling — restoring old policies')"
            while IFS='|' read -r cid name pol; do
                [ -n "$cid" ] && docker inspect "$cid" >/dev/null 2>&1 && docker update --restart="${pol:-no}" "$cid" >/dev/null 2>&1 || true
            done < "$MIGRATE_POLICIES"
            cp -p "$MIGRATE_COMPOSE" "${APP_DIR}/docker-compose.yml" >/dev/null 2>&1 || true
            return 1
        fi
        state_set MIGRATE_NORESTART 1 || {
            while IFS='|' read -r cid name pol; do docker inspect "$cid" >/dev/null 2>&1 && docker update --restart="${pol:-no}" "$cid" >/dev/null 2>&1 || true; done < "$MIGRATE_POLICIES"
            cp -p "$MIGRATE_COMPOSE" "${APP_DIR}/docker-compose.yml" >/dev/null 2>&1 || true
            return 1
        }
        say_ok "$(t 'Đã tắt và XÁC MINH auto-start; chính sách gốc đã được lưu' \
                    'Auto-start disabled and VERIFIED; original policies were saved')"
    fi
    echo ""
    hr; echo " $(t 'GHI LẠI' 'WRITE THIS DOWN')"; hr
    echo "  Boot mode: $(boot_mode)"
    [ "$(boot_mode)" = uefi ] && echo "  ESP UUID : $(findmnt -no UUID /boot/efi 2>/dev/null || echo '-')"
    echo "  Root UUID: $(findmnt -no UUID / 2>/dev/null)"
    echo ""
    if [ "$(boot_mode)" = uefi ]; then
        t 'Nếu máy mới KHÔNG boot: vào BIOS/UEFI, tạo boot entry trỏ tới
\EFI\ubuntu\shimx64.efi trên phân vùng ESP ở trên (hoặc bật chế độ UEFI).' \
          'If the new machine will NOT boot: in BIOS/UEFI create a boot entry
pointing at \EFI\ubuntu\shimx64.efi on the ESP above (or enable UEFI mode).'
    else
        t 'Máy dùng Legacy BIOS: trên máy mới hãy bật CSM/Legacy boot và chọn ổ này.
Nếu vẫn không boot, cần USB Ubuntu để chạy grub-install lên ổ.' \
          'Legacy BIOS: on the new machine enable CSM/Legacy boot and select this disk.
If it still does not boot, a Ubuntu USB is needed to run grub-install on it.'
    fi
    echo ""
    # A disk must never be pulled from a running system.
    if ask "$(t 'Dừng Immich, ghi dữ liệu xuống đĩa và TẮT MÁY ngay để tháo ổ?' \
                'Stop Immich, flush data to disk and SHUT DOWN now to remove the disk?')" 10 74; then
        (cd "$APP_DIR" && docker compose stop)
        sync
        say_ok "$(t 'Đã dừng và ghi xong. Máy sẽ tắt — chỉ tháo ổ khi máy đã tắt HẲN.' \
                    'Stopped and flushed. Shutting down — remove the disk only once power is fully OFF.')"
        sleep 3; global_cleanup; poweroff
        return
    fi
    say_warn "$(t 'ĐỪNG tháo ổ khi máy còn chạy. Tắt máy hoàn toàn trước.' 'Do NOT remove the disk while running. Shut down completely first.')"
    pause_return
}

migrate_recover() {
    local DB_NEW_OK=""
    clear
    banner "$(t 'KHÔI PHỤC SAU KHI CHUYỂN MÁY' 'POST-MIGRATION RECOVERY')"
    local old_gpu="" old_boot="" gpu_changed=""
    if [ -f "$MIGRATE_FILE" ]; then
        old_gpu=$(grep -m1 '^gpu_type=' "$MIGRATE_FILE" | cut -d= -f2)
        old_boot=$(grep -m1 '^boot_mode=' "$MIGRATE_FILE" | cut -d= -f2)
        printf "  GPU   %s → %s\n  Boot  %s → %s\n" "${old_gpu:-?}" "$GPU_TYPE" "${old_boot:-?}" "$(boot_mode)"
        if [ -n "$old_gpu" ] && [ "$old_gpu" != "$GPU_TYPE" ]; then
            gpu_changed=1
            say_warn "$(t 'GPU ĐÃ ĐỔI — cấu hình tăng tốc sẽ được dựng lại' 'GPU CHANGED — acceleration config will be rebuilt')"
        fi
        echo ""
    fi

    if [ "$(boot_mode)" = uefi ]; then
        local saved_esp="" mounted_esp=""
        saved_esp=$(grep -m1 '^esp_uuid=' "$MIGRATE_FILE" 2>/dev/null | cut -d= -f2)
        mounted_esp=$(findmnt -no UUID /boot/efi 2>/dev/null || true)
        if [ -n "$mounted_esp" ] && [ -n "$saved_esp" ] && [ "$mounted_esp" != "$saved_esp" ]; then
            say_warn "$(t "ESP đang mount có UUID $mounted_esp, khác UUID đã lưu $saved_esp. Sẽ ưu tiên ESP đã lưu nếu còn tồn tại." \
                          "Mounted ESP UUID $mounted_esp differs from saved $saved_esp. The saved ESP will be preferred if it still exists.")"
            if [ -e "/dev/disk/by-uuid/$saved_esp" ]; then
                umount /boot/efi || { say_bad "$(t 'Không tháo được ESP hiện tại' 'Could not unmount the current ESP')"; return 1; }
                mounted_esp=""
            fi
        fi
        if [ -z "$mounted_esp" ]; then
            if select_esp; then
                mkdir -p /boot/efi
                mount -o nosuid,nodev "$SELECTED_ESP" /boot/efi && say_ok "$(t 'Đã mount ESP' 'ESP mounted'): $SELECTED_ESP"
                local eu; eu=$(findmnt -no UUID /boot/efi 2>/dev/null)
                if [ -n "$eu" ]; then
                    local fbe="${STATE_DIR}/fstab.bak-$(date +%s)" fnew="$WORK_DIR/fstab.esp.new"
                    cp -p /etc/fstab "$fbe" || return 1
                    awk -v u="$eu" '
                        $2 == "/boot/efi" { if (!done) print "UUID=" u " /boot/efi vfat umask=0077 0 1"; done=1; next }
                        { print }
                        END { if (!done) print "UUID=" u " /boot/efi vfat umask=0077 0 1" }
                    ' /etc/fstab > "$fnew" || return 1
                    cat "$fnew" > /etc/fstab || { cat "$fbe" > /etc/fstab; return 1; }
                    systemctl daemon-reload || { cat "$fbe" > /etc/fstab; systemctl daemon-reload; return 1; }
                    say_ok "$(t "fstab đã trỏ /boot/efi tới UUID đã xác minh: $eu" "fstab now points /boot/efi to verified UUID: $eu")"
                fi
            else
                say_warn "$(t 'Không xác định được phân vùng EFI hợp lệ — bỏ qua' 'No valid EFI partition identified — skipping')"
            fi
        else
            say_ok "/boot/efi"
        fi
        # Even when the correct ESP was already mounted, make sure fstab points
        # to that same verified UUID; otherwise the next boot may mount another ESP.
        local final_esp fstab_esp fbe2 fnew2
        final_esp=$(findmnt -no UUID /boot/efi 2>/dev/null || true)
        if [ -n "$final_esp" ]; then
            fstab_esp=$(awk '$2 == "/boot/efi" {print $1; exit}' /etc/fstab 2>/dev/null)
            if [ "$fstab_esp" != "UUID=$final_esp" ]; then
                fbe2="${STATE_DIR}/fstab.bak-$(date +%s)"
                fnew2="$WORK_DIR/fstab.esp.verify.new"
                cp -p /etc/fstab "$fbe2" || return 1
                awk -v u="$final_esp" '
                    $2 == "/boot/efi" { if (!done) print "UUID=" u " /boot/efi vfat umask=0077 0 1"; done=1; next }
                    { print }
                    END { if (!done) print "UUID=" u " /boot/efi vfat umask=0077 0 1" }
                ' /etc/fstab > "$fnew2" || return 1
                if ! { cat "$fnew2" > /etc/fstab && systemctl daemon-reload; }; then
                    cat "$fbe2" > /etc/fstab
                    systemctl daemon-reload >/dev/null 2>&1 || true
                    return 1
                fi
                say_ok "$(t "Đã đồng bộ fstab với ESP UUID $final_esp" "fstab synchronized with ESP UUID $final_esp")"
            fi
        fi
    else
        say_info "$(t 'Legacy BIOS — không dùng ESP. Nếu đổi ổ khởi động, chạy: sudo grub-install /dev/<ổ> && sudo update-grub' \
                      'Legacy BIOS — no ESP. If the boot disk changed, run: sudo grub-install /dev/<disk> && sudo update-grub')"
    fi

    # Installing the GPU driver restarts Docker, and Docker starts containers by
    # their restart policy: the files must be proven to be there first.
    refuse_unsafe_db_start "$APP_DIR" ask || return 1
    if [ "$GPU_TYPE" = "NVIDIA" ] && [ "$GPU_READY" != true ]; then
        if ask "$(t 'GPU NVIDIA chưa dùng được. Cài driver ngay?' 'NVIDIA GPU unusable. Install the driver now?')" 9 66; then
            if install_nvidia_stack; then
                set_pending migrate || { pause_return; return 1; }
                msg "$(t 'Đã cài driver — CẦN KHỞI ĐỘNG LẠI, rồi chọn mục R: Tiếp tục.' 'Driver installed — REBOOT, then choose item R: Resume.')" 10 72
                pause_return; return
            fi
        fi
    fi
    # Before the restart policies come back: with those, Docker itself would
    # start PostgreSQL at the next boot, whatever is decided here.
    refuse_unsafe_db_start "$APP_DIR" ask || return 1
    if [ "$(state_get MIGRATE_NORESTART)" = "1" ]; then
        local cid name pol restore_pol_ok=true
        # Restore the exact pre-migration Compose file before starting services.
        if [ -f "$MIGRATE_COMPOSE" ]; then
            cp -p "$MIGRATE_COMPOSE" "${APP_DIR}/docker-compose.yml" || restore_pol_ok=false
        else
            restore_pol_ok=false
        fi
        if [ -f "$MIGRATE_POLICIES" ]; then
            while IFS='|' read -r cid name pol; do
                [ -n "$name" ] || continue
                if ! docker inspect "$cid" >/dev/null 2>&1; then
                    cid=$(docker ps -aq -f "name=^${name}$" 2>/dev/null | head -1)
                fi
                if [ -n "$cid" ]; then
                    docker update --restart="${pol:-no}" "$cid" >/dev/null 2>&1 || { restore_pol_ok=false; continue; }
                    [ "$(docker inspect -f '{{.HostConfig.RestartPolicy.Name}}' "$cid" 2>/dev/null)" = "${pol:-no}" ] || restore_pol_ok=false
                fi
            done < "$MIGRATE_POLICIES"
        else
            restore_pol_ok=false
        fi
        if [ "$restore_pol_ok" = true ]; then
            state_set MIGRATE_NORESTART "" || return 1
            say_ok "$(t 'Đã khôi phục và xác minh chính sách tự khởi động gốc' 'Original restart policies restored and verified')"
        else
            say_bad "$(t 'Chưa khôi phục đầy đủ restart policy — từ chối khởi động tự động' 'Restart policies were not fully restored — refusing automatic startup')"
            return 1
        fi
    fi
    [ -f "${APP_DIR}/docker-compose.yml" ] && apply_hwaccel "$APP_DIR" "$gpu_changed"

    if cd "$APP_DIR" 2>/dev/null; then
        refuse_unsafe_db_start "$APP_DIR" ask || return 1
        docker compose up -d
        firewall_sync_after_compose || true
        local port; port=$(get_current_port "$APP_DIR")
        if verify_immich "$APP_DIR" "$port"; then
            [ "$(state_get PENDING_WORKFLOW)" = "migrate" ] && clear_pending
            msg "$(t '✅ MÁY MỚI HOẠT ĐỘNG (đã xác minh)' '✅ NEW MACHINE VERIFIED')\n\n$(best_immich_url "$port")" 13 78
        else
            msg "$(t 'Chưa xác minh được — xem Chẩn đoán' 'Not verified — see Diagnostics')" 10 70
        fi
    fi
    pause_return
}

# Plain-terminal prompts: language and consent are asked BEFORE anything is
# installed, so they cannot depend on whiptail being present.
plain_yes() {   # plain_yes <prompt> <word>
    local a
    read -rp "$1 " a < /dev/tty
    [ "$a" = "$2" ]
}

# Runs on any apt-based machine, but never silently: Ubuntu 24.04 is the
# tested platform; anything else needs an explicit, remembered
# acknowledgement. Only a system without apt/dpkg is refused.
platform_gate() {
    local id="" ver=""
    if ! command -v apt-get >/dev/null 2>&1 || ! command -v dpkg >/dev/null 2>&1 \
       || ! command -v dpkg-query >/dev/null 2>&1; then
        echo "❌ $(t 'Hệ điều hành này không có apt/dpkg — izz-immich không hỗ trợ.' \
                     'This operating system has no apt/dpkg — izz-immich is not supported.')"
        exit 1
    fi
    if [ -r /etc/os-release ]; then
        id=$(. /etc/os-release && echo "${ID:-}")
        ver=$(. /etc/os-release && echo "${VERSION_ID:-}")
    fi
    if [ "$id" = "ubuntu" ] && [ "$ver" = "24.04" ]; then
        PLATFORM_CAN_MUTATE=true
        return 0
    fi
    PLATFORM_CAN_MUTATE=false
    echo ""
    echo "⚠️  $(t "Hệ điều hành: ${id:-?} ${ver:-?}. Chế độ AN TOÀN: izz-immich sẽ KHÔNG cài/gỡ/thay đổi gói hệ thống." \
                 "Operating system: ${id:-?} ${ver:-?}. SAFE MODE: izz-immich will NOT install/remove/change system packages.")"
    echo "   $(t 'Chỉ Ubuntu 24.04 được phép thay đổi package/repository/driver. Các chức năng dùng dependency đã có sẵn vẫn có thể chạy.' \
                 'Only Ubuntu 24.04 may modify packages/repositories/drivers. Features whose dependencies already exist may still work.')"
}

# Machines upgraded from an older izz-immich keep files generated by that
# version — notably a backup job that fails every real-size dump (SIGPIPE).
# Regenerate them in place, and map the old pending-reboot marker onto the
# new workflow model.
upgrade_generated_scripts() {
    local f=/usr/local/bin/izz-immich-backup.sh uuid app
    app=$(state_get APP_DIR); app="${app:-$DEFAULT_APP_DIR}"
    if [ -z "$(state_get PENDING_WORKFLOW)" ] && [ "$(state_get PENDING_STAGE)" = "gpu_reboot" ]; then
        local legacy_mode="fresh"
        [ -f "${app}/.env" ] && legacy_mode="reinstall"
        set_pending setup "APP_DIR=${app}" "PORT=${IMMICH_PORT:-$(state_get IMMICH_PORT)}" "MODE=${legacy_mode}" "STAGE=" || return 1
    fi
    if [ -f "$f" ] && ! grep -q "Generated by izz-immich ${VERSION} " "$f"; then
        uuid=$(state_get BACKUP_UUID)
        if [ -z "$uuid" ]; then
            uuid=$(awk -v m="$BACKUP_MOUNT" '$2 == m && $1 ~ /^UUID=/ { sub(/^UUID=/, "", $1); print $1; exit }' /etc/fstab 2>/dev/null)
        fi
        if [ -n "$uuid" ]; then
            state_set BACKUP_UUID "$uuid" || return 1
            if write_backup_script "$app" "$uuid" && backup_install_units; then
                log "upgraded backup job to ${VERSION}"
                echo "✅ $(t 'Đã nâng cấp tác vụ sao lưu lên' 'Backup job upgraded to') v${VERSION}"
            fi
        else
            echo "⚠️  $(t 'Không xác định được ổ sao lưu cũ — hãy thiết lập lại sao lưu' 'Could not identify the old backup disk — please set up backup again')"
        fi
    fi
    if [ -f "$FW_SNAP/compose.yml" ] && [ -f "$FW_ROLLBACK_SCRIPT" ] \
       && ! grep -q "Generated by izz-immich ${VERSION} " "$FW_ROLLBACK_SCRIPT"; then
        APP_DIR="$app" write_fw_rollback
    fi
    # Module lib/30-flows.sh. A failure is logged and changes nothing.
    if declare -F flow_fstab_harden >/dev/null; then flow_fstab_harden; fi
    return 0
}

main() {
    case "${1:-}" in
        api) shift; api_main "$@"; exit $? ;;
        web) shift; web_main "$@"; exit $? ;;
        telegram) shift; tele_main "$@"; exit $? ;;
        --version) echo "$VERSION"; exit 0 ;;
    esac
    exec < /dev/tty
    if [ "$EUID" -ne 0 ]; then
        echo "izz-immich v${VERSION}"
        LANG_UI=$(lang_default)      # the saved choice is readable by root only
        echo "❌ $(t 'Cần quyền root. Dùng' 'Root rights are needed. Use'): sudo $0"
        exit 1
    fi
    # Only local, private bookkeeping happens before consent: the state
    # directory, the log file and the lock. No packages, no system changes.
    mkdir -p "$STATE_DIR"; chmod 700 "$STATE_DIR"
    touch "$LOG_FILE" 2>/dev/null; chmod 600 "$LOG_FILE" 2>/dev/null
    acquire_global_lock
    WORK_DIR=$(mktemp -d /tmp/izz-immich.XXXXXX) || { echo "mktemp failed"; exit 1; }
    chmod 700 "$WORK_DIR"
    trap on_interrupt INT
    trap 'on_fatal_signal TERM' TERM
    trap 'on_fatal_signal HUP' HUP
    trap global_cleanup EXIT

    log "===== izz-immich v${VERSION} started (pid $$) ====="
    choose_language
    first_run_notice
    platform_gate
    preflight_core
    run_locked upgrade_generated_scripts || say_warn "$(t 'Chưa nâng cấp generated scripts vì đang có thao tác khác; sẽ thử lại lần sau.' 'Generated scripts were not upgraded because another operation is active; will retry next run.')"
    maybe_install_qrencode || true   # its dialog draws on stderr: never redirect it

    # What the menu installs is not an unusual sign; global_cleanup records it.
    if declare -F sec_own_begin >/dev/null; then sec_own_begin; fi
    UI_MODE=$(state_get UI_MODE); UI_MODE="${UI_MODE:-simple}"
    while true; do
        if [ "$UI_MODE" = "advanced" ]; then menu_advanced; else menu_simple; fi
    done
}

# @@MODULES-BEGIN@@  (the release build replaces this block with the files' text)
for _m in "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"/lib/*.sh; do [ -f "$_m" ] && . "$_m"; done
# @@MODULES-END@@

main "$@"
