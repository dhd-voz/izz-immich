# shellcheck shell=bash
# =============================================================================
#  TELEGRAM BOT — sudo izz-immich telegram <command>
#
#  The bot (web/telegram_bot.py) answers questions and sends alerts to people who
#  were paired here. It cannot change anything on the server.
#
#  Token: STATE_DIR/telegram-token, root 0600. systemd hands the bot a copy
#  (LoadCredential). It is typed without echo and travels through pipes only:
#  never an argument, never the log.
#  Everything else lives in TELE_DIR, which belongs to the bot's own user. Root
#  never reads or writes there itself: that is done by the same program, running
#  as that user (tele_py), so a trick with a link in that folder gains nothing.
# =============================================================================
TELE_USER="izz-tele"
TELE_DIR="/var/lib/izz-immich-telegram"
TELE_UNIT="izz-immich-telegram.service"
TELE_WAIT_SEC=40
TELE_PAIR_SEC=600

tele_usage() {
    cat <<USAGE
izz-immich v${VERSION}: $(t 'bot Telegram' 'Telegram bot')

  sudo izz-immich telegram setup              $(t 'nối bot, thêm người, hoặc thay token' 'connect a bot, add a person, or replace the token')
  sudo izz-immich telegram status             $(t 'xem bot có hoạt động không' 'see if the bot works')
  sudo izz-immich telegram test               $(t 'gửi tin thử' 'send a test message')
  sudo izz-immich telegram pair               $(t 'thêm một người' 'add a person')
  sudo izz-immich telegram people             $(t 'danh sách người đã ghép' 'list the paired people')
  sudo izz-immich telegram unpair N           $(t 'gỡ người số N' 'remove person number N')
  sudo izz-immich telegram summary HH:MM|off  $(t 'tóm tắt mỗi ngày' 'daily summary')
  sudo izz-immich telegram notify backup|security|jobs on|off
                                              $(t 'chọn loại thông báo' 'choose what to be told')
  sudo izz-immich telegram off | on           $(t 'tắt hoặc bật bot' 'stop or start the bot')
  sudo izz-immich telegram remove             $(t 'gỡ bot, xoá token' 'remove the bot and its token')
USAGE
}

# ---- Entry ---------------------------------------------------------------------
tele_main() {
    local verb="${1:-help}" rc
    LANG_UI=$(state_get LANG_UI); LANG_UI="${LANG_UI:-$(lang_default)}"
    case "$verb" in
        help|-h|--help) tele_usage; return 0 ;;
        setup|status|test|pair|people|unpair|summary|notify|off|on|remove) ;;
        *) echo "❌ $(t 'Không có lệnh này' 'Unknown command'): telegram $verb"; tele_usage; return 2 ;;
    esac
    [ "$EUID" -eq 0 ] || { echo "❌ $(t 'Cần quyền root' 'Root rights are needed'): sudo izz-immich telegram $verb"; return 1; }
    mkdir -p "$STATE_DIR" && chmod 700 "$STATE_DIR" || return 1
    touch "$LOG_FILE" && chmod 600 "$LOG_FILE" || return 1
    LANG_UI=$(state_get LANG_UI)
    if [ -z "$LANG_UI" ]; then
        LANG_UI=$(lang_default)
        [ "$verb" = setup ] && web_has_tty && choose_language
    fi
    log "telegram $verb"          # no arguments: somebody may paste the token there
    # Its unit and its place in the start-up are our own work, not an unusual sign.
    if declare -F sec_own_begin >/dev/null; then sec_own_begin; fi
    tele_do "$@"; rc=$?
    if declare -F sec_own_end >/dev/null; then sec_own_end || log "security baseline: our own changes could not be recorded"; fi
    return "$rc"
}
tele_do() {   # also called by the menu
    local verb="$1"; shift
    case "$verb" in
        status)  tele_status ;;
        setup)   if [ "${1:-}" != token ] && tele_add_instead; then tele_pair
                 else web_locked tele_setup && tele_pair; fi ;;
        pair)    tele_pair ;;
        people)  tele_need_setup && tele_people ;;
        unpair)  tele_need_setup && tele_unpair "${1:-}" ;;
        summary) tele_need_setup && tele_summary "${1:-}" ;;
        notify)  tele_need_setup && tele_notify "${1:-}" "${2:-}" ;;
        test)    tele_test ;;
        on)      web_locked tele_on ;;
        off)     web_locked tele_off ;;
        remove)  web_locked tele_remove ;;
    esac
}

tele_token_file() { printf '%s' "$STATE_DIR/telegram-token"; }
tele_has_token() { [ -s "$(tele_token_file)" ]; }
tele_enabled() { systemctl is-enabled --quiet "$TELE_UNIT" 2>/dev/null; }
tele_active() { systemctl is-active --quiet "$TELE_UNIT" 2>/dev/null; }

# The program as the bot's own user, with an empty environment. The test address
# is honoured by the program only for 127.0.0.1 and never inside the unit.
# TELE_LIMIT: seconds; its files belong to that user, so they may be anything.
tele_py() {
    ${TELE_LIMIT:+timeout -k 0.3 "$TELE_LIMIT"} setpriv --reuid "$TELE_USER" --regid "$WEB_USER" --clear-groups --no-new-privs \
        env -i -C / PATH=/usr/bin:/bin LC_ALL=C.UTF-8 ${IZZ_TELEGRAM_TEST_API:+"IZZ_TELEGRAM_TEST_API=$IZZ_TELEGRAM_TEST_API"} \
        "$WEB_PYTHON" -I "$WEB_ROOT/web/telegram_bot.py" "$@" --state "$TELE_DIR" 2>>"$LOG_FILE"
}

tele_need_setup() {
    if ! web_installed; then
        say_bad "$(t 'Bot cần trang điều khiển để lấy số đo. Cài trước: sudo izz-immich web install' 'The bot needs the control panel for its measurements. Install that first: sudo izz-immich web install')"; return 1
    fi
    tele_has_token && [ -d "$TELE_DIR" ] && return 0
    say_info "$(t 'Chưa nối bot Telegram. Nối: sudo izz-immich telegram setup' 'No Telegram bot is connected. Connect one: sudo izz-immich telegram setup')"
    return 1
}

# A user of its own, with fewer rights than the page: not izz-web, because that
# one may talk to the helper.
tele_need_user() {
    local e uid shell g
    web_need_user || return 1
    if ! getent passwd "$TELE_USER" >/dev/null; then
        web_new_user "$TELE_USER" >>"$LOG_FILE" 2>&1 \
            || { say_bad "$(t "Không tạo được người dùng $TELE_USER" "Could not create the user $TELE_USER")"; return 1; }
    fi
    e=$(getent passwd "$TELE_USER") || return 1
    uid=$(cut -d: -f3 <<< "$e"); shell=$(cut -d: -f7 <<< "$e"); g=$(id -nG "$TELE_USER")
    [ "$uid" -gt 0 ] && [ "$uid" -lt 1000 ] && [[ "$shell" == */nologin || "$shell" == */false ]] && [ "$g" = "$TELE_USER" ] && [ "$uid" != "$(id -u "$WEB_USER")" ] \
        || { say_bad "$(t "Người dùng $TELE_USER có quyền quá rộng hoặc là người thật. Dừng lại." "The user $TELE_USER has too many rights or is a real person. Stopping.")"; return 1; }
    install -d -m 700 -o "$TELE_USER" -g "$WEB_USER" "$TELE_DIR"      # as StateDirectory= in the unit
}

# The page says "telegram setup" to add somebody: with a bot that works nobody
# should need the token again for that.
tele_add_instead() {
    local a
    web_installed && tele_has_token && [ -d "$TELE_DIR" ] && tele_enabled && tele_active || return 1
    case "$(tele_state)" in ok|waiting) ;; *) return 1 ;; esac
    web_has_tty || return 0
    read -rp "$(t "Bot đang hoạt động. Enter để thêm một người, hoặc gõ 'token' để thay token:" "The bot is working. Press Enter to add a person, or type 'token' to replace the token:") " a < /dev/tty || a=""
    [ "$a" != token ]
}

# ---- Setup ---------------------------------------------------------------------
tele_setup() {
    local tok bot n old
    web_need_installed || return 1
    systemctl is-active --quiet izz-immich-collector.service || { say_bad "$(t 'Phần đo của trang điều khiển không chạy. Xem: sudo izz-immich web status' 'The measuring service of the control panel is not running. See: sudo izz-immich web status')"; return 1; }
    [ -f "$WEB_UNIT_DIR/$TELE_UNIT" ] && [ -f "$WEB_ROOT/web/telegram_bot.py" ] \
        || { say_bad "$(t 'Trang điều khiển đang ở bản cũ, chưa có bot. Chạy: sudo izz-immich web install' 'The installed control panel is too old for the bot. Run: sudo izz-immich web install')"; return 1; }
    web_has_tty || { say_bad "$(t 'Cần một cửa sổ gõ được để dán token. Dùng: ssh -t' 'A real terminal is needed to paste the token. Use: ssh -t')"; return 1; }

    banner "$(t 'NỐI BOT TELEGRAM' 'CONNECT A TELEGRAM BOT')"
    t 'Bot báo cho bạn khi máy chủ ảnh có vấn đề, và trả lời khi bạn hỏi tình trạng.
Bot CHỈ XEM: không sửa, không cập nhật, không khởi động lại gì.

Cần biết trước: tin nhắn đi qua và được lưu trên máy chủ của Telegram, và chat
với bot không được mã hoá đầu cuối. Tin chỉ có tình trạng, số đo, phiên bản,
tên việc và địa chỉ Tailscale của trang điều khiển nếu bạn đã đặt. Không có
ảnh, tên tệp, email, IP, mật khẩu hay nhật ký.' \
      'The bot tells you when your photo server needs attention, and answers when you
ask how it is doing. It ONLY LOOKS: it never repairs, updates or restarts
anything.

Before you start: messages pass through Telegram and are stored on its servers,
and chats with bots are not end-to-end encrypted. They contain states, numbers,
versions, names of tasks and, if you have set one up, the Tailscale address of
the control panel. They never contain photos, file names, e-mail addresses, IP
addresses, passwords or logs.'
    echo; echo
    plain_yes "$(t "  Gõ 'dongy' để tiếp tục (Enter để thôi):" "  Type 'ok' to go on (Enter to stop):")" "$(t dongy ok)" || { say_info "$(t 'Không thay đổi gì.' 'Nothing changed.')"; return 1; }
    echo
    t '1. Mở Telegram, tìm @BotFather (có dấu tick xanh), gửi: /newbot
2. Đặt tên bot, rồi đặt tên đăng nhập kết thúc bằng "bot".
3. BotFather gửi lại một token dạng 123456789:AA... Hãy chép cả dòng đó.
   Ai có token sẽ điều khiển được bot, đừng gửi cho người khác.' \
      '1. In Telegram, find @BotFather (with the blue tick) and send: /newbot
2. Choose a name, then a username that ends in "bot".
3. BotFather replies with a token like 123456789:AA... Copy all of it.
   Whoever has the token controls the bot, so do not share it.'
    echo; echo
    tele_need_user || return 1
    bot=""
    for n in 1 2 3; do
        read -rsp "$(t '  Dán token (không hiện ra, Enter để thôi):' '  Paste the token (it stays hidden, Enter to stop):') " tok < /dev/tty || tok=""; echo
        tok="${tok//[[:space:]]/}"
        [ -n "$tok" ] || { say_info "$(t 'Không thay đổi gì.' 'Nothing changed.')"; return 1; }
        # printf is part of the shell, so the token is in no list of processes.
        if bot=$(printf '%s\n' "$tok" | tele_py check-token); then break; fi
        case "$bot" in
            bad)     say_warn "$(t 'Đây không phải token. Token có dạng 123456789:AA...' 'That is not a token. It looks like 123456789:AA...')" ;;
            revoked) say_warn "$(t 'Telegram không nhận token này. Hãy chép lại từ BotFather.' 'Telegram does not accept this token. Copy it again from BotFather.')" ;;
            webhook) say_warn "$(t 'Bot này đang được dịch vụ khác dùng. Hãy tạo một bot riêng cho máy chủ ảnh.' 'This bot is already used by another service. Create a separate one for your photo server.')" ;;
            *)       say_warn "$(t 'Không nối được tới Telegram. Kiểm tra mạng rồi thử lại.' 'Could not reach Telegram. Check the network and try again.')" ;;
        esac
        bot=""
    done
    [ -n "$bot" ] || { tok=""; say_info "$(t 'Đã dừng. Chưa lưu token.' 'Stopped. No token was saved.')"; return 1; }

    old=""
    if tele_has_token; then old="$(tele_token_file).old"; cp -p "$(tele_token_file)" "$old" || return 1; fi
    if tele_save_token "$tok" && tele_py set lang "$LANG_UI" && tele_start; then
        tok=""; [ -z "$old" ] || rm -f -- "${old:?}"
        tele_py set bot "$bot" || log "telegram: could not store the name of the bot"
        say_ok "$(t "Bot @$bot đang chạy và đã nối với Telegram" "The bot @$bot is running and connected to Telegram")"
        say_info "$(t 'Nên làm: gửi /setjoingroups cho BotFather, chọn bot, chọn Disable, để không ai thêm bot vào nhóm.' 'Recommended: send /setjoingroups to BotFather, pick the bot and choose Disable, so that nobody can add it to groups.')"
        return 0
    fi
    tok=""
    say_bad "$(t 'Bot không chạy được' 'The bot does not work')${WEB_WHY:+: $WEB_WHY}"
    tele_resolver_hint
    if [ -n "$old" ]; then
        mv -f "$old" "$(tele_token_file)" && tele_start && say_ok "$(t 'Bot cũ đã chạy lại' 'The previous bot is running again')" \
            || say_bad "$(t 'Bot cũ CHƯA chạy lại được. Xem: sudo izz-immich telegram status' 'The previous bot is NOT running again. See: sudo izz-immich telegram status')"
    else
        tele_stop; rm -f -- "$(tele_token_file)"
        say_info "$(t 'Đã xoá token vừa nhập.' 'The token you entered was deleted.')"
    fi
    say_info "$(t 'Nhật ký' 'Log'): $LOG_FILE"
    return 1
}
# The unit denies all private addresses. A name service in the home network has
# one of them, so exactly that address is let through, freshly read at each start.
# One on this machine is not: that would open every other port here as well.
TELE_RESOLV="/etc/resolv.conf"
tele_dns_allow() {
    local f="$WEB_UNIT_DIR/$TELE_UNIT.d/izz-immich-dns.conf" a list=""
    while read -r a; do
        case "$a" in 127.*|::1|0.0.0.0|::) continue ;; esac
        # An address and nothing else: a "/0" here would open everything.
        [[ "$a" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ || "$a" =~ ^[0-9A-Fa-f:]*:[0-9A-Fa-f:]+$ ]] && list+=" $a"
    done < <(awk '$1 == "nameserver" { sub(/%.*/, "", $2); print $2 }' "$TELE_RESOLV" 2>/dev/null)
    if [ -n "$list" ]; then web_dropin "$f" "[Service]" "IPAddressAllow=${list# }" || return 1
    elif [ -e "$f" ]; then rm -f -- "${f:?}" || return 1
    else return 0; fi
    systemctl daemon-reload >>"$LOG_FILE" 2>&1
}
tele_resolver_hint() {
    grep -E '^nameserver[[:space:]]+(127\.|::1)' "$TELE_RESOLV" 2>/dev/null | grep -qvE '127\.0\.0\.5[34]([[:space:]]|$)' || return 0
    say_info "$(t 'Máy này dùng dịch vụ DNS riêng trên chính nó, mà bot bị chặn không cho nối vào. Có thể đó là lý do.' 'This machine runs its own DNS service, which the bot is not allowed to reach. That may be the reason.')"
}
tele_save_token() {
    local f tmp; f=$(tele_token_file)
    tmp=$(mktemp "$f.XXXXXX") || return 1             # mktemp: 0600 from the start
    if printf '%s\n' "$1" > "$tmp" && chown root:root "$tmp" && chmod 600 "$tmp" && mv -f "$tmp" "$f"; then return 0; fi
    rm -f -- "${tmp:?}"
    WEB_WHY=$(t 'không lưu được token, có thể ổ đĩa đầy' 'the token could not be saved; the disk may be full')
    return 1
}

# ---- Start and check -------------------------------------------------------------
tele_field() { sed -n "s/.*\"$1\": \"\{0,1\}\([^\",}]*\).*/\1/p"; }
tele_state() { tele_py state-json | tele_field state; }

# The proof is not that systemd started it, but that the bot itself, as its own
# user, reports a good answer from Telegram after this start.
tele_start() {
    local i pid uid s=""
    WEB_WHY=""
    rm -f -- "${TELE_DIR:?}/health.json"              # the old report says nothing about this start
    tele_dns_allow || { WEB_WHY=$(t 'không ghi được cấu hình mạng của bot' 'the network settings of the bot could not be written'); return 1; }
    systemctl enable "$TELE_UNIT" >>"$LOG_FILE" 2>&1 && systemctl restart "$TELE_UNIT" >>"$LOG_FILE" 2>&1 \
        || { WEB_WHY=$(t 'dịch vụ không khởi động được' 'the service could not be started'); return 1; }
    for ((i = 0; i < TELE_WAIT_SEC; i++)); do
        s=$(tele_state)
        case "$s" in ok|waiting|revoked|conflict) break ;; esac
        sleep 1
    done
    case "$s" in
        ok|waiting) ;;
        revoked)  WEB_WHY=$(t 'Telegram không nhận token' 'Telegram does not accept the token'); return 1 ;;
        conflict) WEB_WHY=$(t 'có chương trình khác đang dùng cùng token' 'another program is using the same token'); return 1 ;;
        offline)  WEB_WHY=$(t 'không nối được tới Telegram' 'no connection to Telegram'); return 1 ;;
        *)        WEB_WHY=$(t 'bot không báo tình trạng' 'the bot does not report its state'); return 1 ;;
    esac
    pid=$(systemctl show -p MainPID --value "$TELE_UNIT" 2>/dev/null)
    uid=$(awk '/^Uid:/{print $2","$3","$4","$5; exit}' "/proc/${pid:-0}/status" 2>/dev/null); i=$(id -u "$TELE_USER")
    [ "$uid" = "$i,$i,$i,$i" ] && return 0
    WEB_WHY=$(t "bot không chạy bằng người dùng $TELE_USER" "the bot does not run as $TELE_USER")
    tele_stop
    return 1
}
tele_stop() {
    [ -e "$WEB_UNIT_DIR/$TELE_UNIT" ] || return 0
    systemctl disable --now "$TELE_UNIT" >>"$LOG_FILE" 2>&1 || log "disable $TELE_UNIT failed"
    ! tele_active && ! tele_enabled
}
tele_on() {
    tele_need_setup && tele_need_user || return 1
    tele_start && { say_ok "$(t 'Bot đang chạy và đã nối với Telegram' 'The bot is running and connected to Telegram')"; return 0; }
    say_bad "$(t 'Bot không hoạt động' 'The bot does not work'): $WEB_WHY"; tele_resolver_hint
    return 1
}
tele_off() {
    tele_need_setup || return 1
    tele_stop || { say_bad "$(t 'Bot vẫn chạy hoặc vẫn tự bật khi khởi động máy' 'The bot is still running, or would start again at boot')"; return 1; }
    say_ok "$(t 'Đã tắt bot, kể cả sau khi khởi động lại máy. Bạn sẽ không nhận cảnh báo qua Telegram.' 'The bot is off, also after a reboot. You will get no alerts through Telegram.')"
    say_info "$(t 'Bật lại: sudo izz-immich telegram on' 'Turn it on again: sudo izz-immich telegram on')"
}
tele_after_install() {   # a new release is in place: the bot must not go on with the old files
    tele_has_token && tele_enabled || return 0
    if tele_need_user && tele_start; then say_ok "$(t 'Bot Telegram đang chạy bằng bản mới' 'The Telegram bot is running the new version')"
    else say_warn "$(t 'Bot Telegram chưa chạy lại được' 'The Telegram bot is not working again yet')${WEB_WHY:+: $WEB_WHY}. $(t 'Xem' 'See'): sudo izz-immich telegram status"; fi
}

# ---- People ------------------------------------------------------------------------
tele_pair() {
    local code bot n
    tele_need_setup || return 1
    case "$(tele_state)" in ok|waiting) ;; *) say_bad "$(t 'Bot chưa hoạt động nên chưa ghép được' 'The bot is not working, so nobody can be paired yet')"; tele_status; return 1 ;; esac
    n=$(tele_people | grep -c .)
    code=$(tele_py code) && [[ "$code" =~ ^[A-Z2-7]{5}-[A-Z2-7]{5}$ ]] \
        || { say_bad "$(t 'Không tạo được mã. Tối đa 10 người; gỡ bớt bằng: sudo izz-immich telegram unpair N' 'Could not make a code. The limit is 10 people; remove one with: sudo izz-immich telegram unpair N')"; return 1; }
    bot=$(tele_py bot-name)
    # To this terminal only, not to the log.
    echo
    echo "$(t 'MÃ GHÉP (dùng một lần, hết hạn sau 10 phút)' 'PAIRING CODE (works once, expires in 10 minutes)')"
    echo
    echo "    $code"
    echo
    echo "$(t 'Trên điện thoại của người cần thêm, mở bot trong Telegram, bấm Start, rồi gửi mã này.' 'On the phone of the person to add, open the bot in Telegram, press Start, then send this code.')"
    [ -z "$bot" ] || echo "$(t 'Hoặc mở đường dẫn này rồi bấm Start:' 'Or open this link and press Start:') https://t.me/$bot?start=${code/-/}"
    echo "$(t 'Đang chờ. Bấm Ctrl+C nếu không muốn chờ, mã vẫn dùng được tới khi hết hạn.' 'Waiting. Press Ctrl+C to stop waiting; the code stays valid until it expires.')"
    if tele_py wait "$n" "$TELE_PAIR_SEC"; then
        say_ok "$(t 'Đã ghép. Người đó vừa nhận được tin chào từ bot.' 'Paired. The bot has just sent that person a welcome message.')"
        tele_people
        say_info "$(t 'Thêm người khác: sudo izz-immich telegram pair' 'Add someone else: sudo izz-immich telegram pair')"
        return 0
    fi
    say_warn "$(t 'Chưa có ai gửi đúng mã. Tạo mã mới: sudo izz-immich telegram pair' 'Nobody sent the right code. Make a new one: sudo izz-immich telegram pair')"
    return 1
}
tele_people() { tele_py people; }
tele_unpair() {
    local who
    who=$(tele_people | sed -n "/^${1//[!0-9]/}\\. /p")
    if [[ "$1" =~ ^[0-9]{1,2}$ ]] && [ -n "$who" ] && tele_py unpair "$1"; then
        say_ok "$(t 'Đã gỡ, người này không nhận và không hỏi được gì nữa' 'Removed; this person can no longer ask or receive anything'): ${who%%  (*}"; return 0
    fi
    say_bad "$(t 'Hãy cho số thứ tự trong danh sách:' 'Give a number from this list:')"; tele_people
    return 1
}

# ---- Choices -------------------------------------------------------------------------
tele_summary() {
    local at="$1"
    [[ "$at" =~ ^[0-9]:[0-5][0-9]$ ]] && at="0$at"
    tele_py set summary "${at:-x}" || { say_bad "$(t 'Hãy cho giờ dạng 07:00, hoặc off' 'Give a time such as 07:00, or off')"; return 1; }
    if [ "$at" = off ]; then say_ok "$(t 'Đã tắt tóm tắt mỗi ngày' 'The daily summary is off')"
    else say_ok "$(t "Bot sẽ gửi tóm tắt mỗi ngày lúc $at (giờ của máy chủ, $(date +%Z))" "The bot will send a summary every day at $at (server time, $(date +%Z))")"; fi
}
tele_notify() {
    case "$1" in
        backup|security|jobs) [[ "$2" == on || "$2" == off ]] && tele_py set "$1" "$2" && { say_ok "$(t 'Đã lưu' 'Saved'): $1 $2"; return 0; } ;;
    esac
    echo "$(t 'Dùng: telegram notify <loại> on|off' 'Usage: telegram notify <kind> on|off')"
    echo "  backup    $(t 'sao lưu đêm đã xong' 'the nightly backup is complete')"
    echo "  security  $(t 'Immich cần vá bảo mật' 'Immich needs a security update')"
    echo "  jobs      $(t 'việc từ trang điều khiển đã xong hoặc hỏng' 'a task from the control panel finished or failed')"
    return 2
}

# ---- Status, test, remove ------------------------------------------------------------
tele_status() {
    tele_need_setup || return 1
    if ! tele_enabled; then echo "○  $(t 'Bot Telegram: đang TẮT. Bật: sudo izz-immich telegram on' 'Telegram bot: OFF. Turn it on: sudo izz-immich telegram on')"; return 1; fi
    if ! tele_active; then echo "❌ $(t 'Dịch vụ của bot KHÔNG chạy. Thử: sudo izz-immich telegram on' 'The service of the bot is NOT running. Try: sudo izz-immich telegram on')"; return 1; fi
    tele_py status "$LANG_UI" && return 0
    # A server that moved to another network has another name service.
    say_info "$(t 'Nếu máy vừa đổi mạng hoặc DNS, chạy: sudo izz-immich telegram on' 'If the server has just changed its network or DNS, run: sudo izz-immich telegram on')"
    return 1
}
tele_test() {
    tele_need_setup || return 1
    tele_active || { tele_status; return 1; }
    say_info "$(t 'Đang gửi (tối đa một phút)' 'Sending (up to a minute)')"
    if tele_py test; then say_ok "$(t 'Telegram đã nhận tin thử cho mọi người đã ghép. Hãy xem điện thoại.' 'Telegram accepted the test message for everyone who is paired. Check your phone.')"; return 0; fi
    say_bad "$(t 'Chưa gửi được cho mọi người' 'The test message did not reach everyone')"; tele_status
    return 1
}
# Token, people and settings. The user of the bot stays, as izz-web does.
tele_forget() {
    local f
    tele_stop || { say_bad "$(t 'Không dừng được bot Telegram' 'Could not stop the Telegram bot')"; return 1; }
    rm -f -- "$(tele_token_file)" "$(tele_token_file).old" "${WEB_UNIT_DIR:?}/$TELE_UNIT.d/izz-immich-dns.conf"
    for f in config people pair state alert-state health test; do rm -f -- "${TELE_DIR:?}/${f:?}.json"; done
    rm -f -- "${TELE_DIR:?}/.lock"
    [ ! -d "$TELE_DIR" ] || rmdir -- "$TELE_DIR" 2>>"$LOG_FILE" || log "telegram: $TELE_DIR is not empty, kept"
    if tele_has_token || [ -e "$TELE_DIR/people.json" ]; then say_bad "$(t 'Chưa xoá hết dữ liệu của bot' 'Not all data of the bot was deleted')"; return 1; fi
}
tele_remove() {
    tele_need_setup || return 1
    echo "$(t 'Sẽ dừng bot, xoá token, danh sách người đã ghép và cài đặt của bot khỏi máy này.' 'This stops the bot and deletes its token, the paired people and its settings from this machine.')"
    plain_yes "$(t "  Gõ 'go' để gỡ (Enter để thôi):" "  Type 'remove' to go on (Enter to stop):")" "$(t go remove)" || { say_info "$(t 'Không thay đổi gì.' 'Nothing changed.')"; return 1; }
    tele_forget || return 1
    say_ok "$(t 'Đã gỡ bot Telegram khỏi máy này' 'The Telegram bot is removed from this machine')"
    say_info "$(t 'Bot vẫn còn trên Telegram. Muốn xoá hẳn, gửi /deletebot cho @BotFather.' 'The bot still exists at Telegram. To delete it for good, send /deletebot to @BotFather.')"
}

# For the status document: numbers and one word, no names.
tele_state_json() {
    local word out on=true
    if ! tele_has_token || ! tele_enabled; then word=off; on=false
    elif ! tele_active; then word=stopped
    elif out=$(TELE_LIMIT=2.5 tele_py state-json) && [[ "$out" == '{"enabled": true, "state": "'* ]]; then printf '%s\n' "$out"; return 0
    else word=unknown; fi
    printf '{"enabled": %s, "state": "%s", "recipients": null, "last_sent_at": null}\n' "$on" "$word"
}

# ---- Menu ------------------------------------------------------------------------------
telegram_menu() {
    local c a head
    while true; do
        if ! web_installed; then
            msg "$(t 'Bot Telegram cần trang điều khiển. Cài trước bằng lệnh:\n\nsudo izz-immich web install' 'The Telegram bot needs the control panel. Install it first with:\n\nsudo izz-immich web install')" 11 72; return 1
        fi
        if ! tele_has_token; then
            ask "$(t 'Chưa nối bot Telegram.\n\nBot báo khi máy chủ có vấn đề và trả lời khi bạn hỏi tình trạng. Bot chỉ xem, không thay đổi gì.\n\nNối ngay?' \
                     'No Telegram bot is connected.\n\nThe bot tells you about problems and answers when you ask how the server is doing. It only looks and never changes anything.\n\nConnect one now?')" 15 74 || return 0
            clear; tele_do setup; pause_return
            tele_has_token || return 0
            continue
        fi
        # Folded by characters and cut to what 80x24 can show; item "status" of the
        # command line has the rest.
        head=$(tele_status 2>&1 | "$WEB_PYTHON" -I -X utf8 -c 'import sys, textwrap
rows = [r for line in sys.stdin for r in textwrap.wrap(line.rstrip(), 73, subsequent_indent="   ", drop_whitespace=False) or [""]]
print("\n".join(rows[:8]))')
        c=$(whiptail --backtitle "$BACKTITLE" --title "$(t 'Bot Telegram' 'Telegram bot')" --menu "$head" 23 78 8 \
            "1" "$(t 'Gửi tin thử' 'Send a test message')" \
            "2" "$(t 'Thêm một người' 'Add a person')" \
            "3" "$(t 'Gỡ một người' 'Remove a person')" \
            "4" "$(t 'Tóm tắt mỗi ngày' 'Daily summary')" \
            "5" "$(t 'Chọn loại thông báo' 'Choose notifications')" \
            "6" "$(if tele_enabled; then t 'Tắt bot' 'Turn the bot off'; else t 'Bật bot' 'Turn the bot on'; fi)" \
            "7" "$(t 'Thay token hoặc đổi bot' 'Replace the token or the bot')" \
            "8" "$(t 'Gỡ bot khỏi máy này' 'Remove the bot from this machine')" 3>&1 1>&2 2>&3) || return 0
        case "$c" in
            1) clear; tele_do test; pause_return ;;
            2) clear; tele_do pair; pause_return ;;
            3) a=$(whiptail --backtitle "$BACKTITLE" --inputbox "$(tele_people | head -12)\n\n$(t 'Số thứ tự của người cần gỡ:' 'Number of the person to remove:')" 20 72 "" 3>&1 1>&2 2>&3) || continue
               clear; tele_do unpair "$a"; pause_return ;;
            4) a=$(whiptail --backtitle "$BACKTITLE" --inputbox "$(t 'Giờ gửi, ví dụ 07:00. Gõ off để tắt.' 'Time to send it, for example 07:00. Type off to turn it off.')" 11 72 "07:00" 3>&1 1>&2 2>&3) || continue
               clear; tele_do summary "$a"; pause_return ;;
            5) tele_menu_notify ;;
            6) clear; if tele_enabled; then tele_do off; else tele_do on; fi; pause_return ;;
            7) clear; tele_do setup token; pause_return ;;
            8) clear; tele_do remove; pause_return ;;
        esac
    done
}
tele_menu_notify() {
    local out k conf
    conf=$(tele_py settings) || return 1
    tele_onoff() { grep -qx "$1=on" <<< "$conf" && echo ON || echo OFF; }
    out=$(whiptail --backtitle "$BACKTITLE" --separate-output --checklist "$(t 'Cảnh báo có vấn đề và đã hết vấn đề luôn được gửi. Chọn thêm:' 'Problems and recoveries are always reported. Also tell me when:')" 14 78 3 \
        "backup" "$(t 'Sao lưu đêm đã xong' 'The nightly backup is complete')" "$(tele_onoff backup)" \
        "security" "$(t 'Immich cần vá bảo mật' 'Immich needs a security update')" "$(tele_onoff security)" \
        "jobs" "$(t 'Việc từ trang điều khiển đã xong hoặc hỏng' 'A task from the control panel finished or failed')" "$(tele_onoff jobs)" 3>&1 1>&2 2>&3) || return 0
    for k in backup security jobs; do
        if grep -qx "$k" <<< "$out"; then tele_py set "$k" on; else tele_py set "$k" off; fi \
            || { msg "$(t 'Không lưu được' 'Could not save')" 8 50; return 1; }
    done
}
