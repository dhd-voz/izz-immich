# shellcheck shell=bash
# =============================================================================
#  NON-INTERACTIVE API — see docs/CONTRACT.md
#
#    izz-immich api status                      -> Status JSON on stdout
#    izz-immich api plan <action> [k=v ...]     -> Plan JSON on stdout
#    izz-immich api run  <action> [k=v ...]     -> events, one JSON per line
#
#  stdout carries JSON only; everything human-readable goes to LOG_FILE.
#  An action <id> is two functions, with "." written as "_":
#    api_plan_<id>   prints the Plan JSON, changes nothing
#    api_run_<id>    does the work, reports events, returns 0 only if VERIFIED
#  and one entry in API_ACTIONS. Anything not in API_ACTIONS does not exist.
# =============================================================================
declare -gA API_ACTIONS=()     # id -> risk (low|medium|high)
declare -gA API_ARG=()         # validated k=v arguments of this call
API_MODE=false
API_OUT=1                      # fd that receives JSON

api_register() { API_ACTIONS["$1"]="$2"; }

# ---- JSON output -------------------------------------------------------------
j_str() {   # j_str <text> -> "escaped"
    # Bytes, not characters: a log line or a file name can hold anything.
    local LC_ALL=C s="$1"
    s="${s//\\/\\\\}"; s="${s//\"/\\\"}"; s="${s//$'\n'/\\n}"; s="${s//$'\r'/}"; s="${s//$'\t'/\\t}"
    # One byte that is not UTF-8 would make the whole document unreadable, and
    # the page would then show no state at all. iconv exits 1 when it drops one.
    if [[ "$s" == *[!\ -~]* ]]; then s=$(tr -d '\000-\037' <<< "$s" | iconv -f UTF-8 -t UTF-8 -c 2>/dev/null); fi
    printf '"%s"' "$s"
}
j_t()  { printf '{"vi":%s,"en":%s}' "$(j_str "$1")" "$(j_str "$2")"; }   # bilingual text
api_emit() { printf '%s\n' "$1" >&"$API_OUT"; }

# api_limit <seconds> <function> [args]: 124 when it does not end in time.
# timeout(1) cannot run a function. The function itself runs in the background;
# the clock is a foreground program, so no leftover keeps our locks open.
api_limit() {
    local secs="$1" pid rc; shift
    "$@" & pid=$!
    timeout "$secs" tail -s 0.1 --pid="$pid" -f /dev/null >/dev/null 2>&1; rc=$?
    if [ "$rc" = 124 ]; then
        pkill -KILL -P "$pid" 2>/dev/null; kill -KILL "$pid" 2>/dev/null
        wait "$pid" 2>/dev/null
        return 124
    fi
    wait "$pid"
}

# ---- Events of a running action ----------------------------------------------
# ev_steps id "vi" "en" "check vi" "check en" [id ...]   (5 arguments per step)
ev_steps() {
    local out="" 
    while [ $# -ge 5 ]; do
        out="${out:+$out,}{\"id\":$(j_str "$1"),\"title\":$(j_t "$2" "$3"),\"check\":$(j_t "$4" "$5")}"; shift 5
    done
    api_emit "{\"t\":$(date +%s),\"type\":\"steps\",\"steps\":[$out]}"
}
ev_step()     { api_emit "{\"t\":$(date +%s),\"type\":\"step\",\"id\":$(j_str "$1"),\"state\":$(j_str "$2")}"; }   # run|ok|fail
ev_progress() { api_emit "{\"t\":$(date +%s),\"type\":\"progress\",\"id\":$(j_str "$1"),\"done\":$2,\"total\":$3,\"unit\":$(j_str "$4")}"; }
ev_log()      { api_emit "{\"t\":$(date +%s),\"type\":\"log\",\"line\":$(j_str "$1")}"; }
ev_measure()  { api_emit "{\"t\":$(date +%s),\"type\":\"measure\",\"label\":$(j_t "$1" "$2"),\"before\":$(j_str "$3"),\"after\":$(j_str "$4")}"; }
ev_no_return(){ api_emit "{\"t\":$(date +%s),\"type\":\"no_return\",\"id\":$(j_str "$1")}"; }
ev_link()     { api_emit "{\"t\":$(date +%s),\"type\":\"link\",\"url\":$(j_str "$1"),\"title\":$(j_t "$2" "$3")}"; }
# ev_result succeeded|verify_failed|failed|needs_reboot "title vi" "title en" "detail vi" "detail en"
ev_result()   { API_RESULT_SENT=true; api_emit "{\"t\":$(date +%s),\"type\":\"result\",\"state\":$(j_str "$1"),\"title\":$(j_t "$2" "$3"),\"detail\":$(j_t "${4:-}" "${5:-}")}"; }

# api_plan_json <action> "title vi" "title en" <changes-json-array> <warnings-json-array> [minutes]
api_plan_json() {
    api_emit "{\"action\":$(j_str "$1"),\"risk\":$(j_str "${API_ACTIONS[$1]}"),\"title\":$(j_t "$2" "$3"),\"changes\":${4:-[]},\"warnings\":${5:-[]},\"minutes\":${6:-1}}"
}
api_refuse() { # api_refuse <CODE> "vi" "en" — the plan or run cannot go ahead
    api_emit "{\"error\":$(j_str "$1"),\"message\":$(j_t "$2" "$3")}"; return 1
}

# ---- Nothing may ask a question in API mode -----------------------------------
# Interactive helpers reached by mistake stop the run. They never answer "yes".
api_no_prompt() {
    log "API: unexpected prompt: $*"
    [ "${API_RESULT_SENT:-false}" = true ] || ev_result failed "Dừng: gặp câu hỏi ngoài dự kiến" "Stopped: unexpected question" "Mã UNEXPECTED_PROMPT. Hãy làm việc này trong terminal: sudo izz-immich" "Code UNEXPECTED_PROMPT. Do this in the terminal: sudo izz-immich"
    kill -TERM "$$"; exit 70
}
api_enter() {
    API_MODE=true
    exec 3>&1 1>>"$LOG_FILE" 2>&1 </dev/null
    API_OUT=3
    whiptail() { api_no_prompt whiptail; }
    ask()  { api_no_prompt "ask: $1"; }
    confirm_danger() { api_no_prompt confirm_danger; }
    plain_yes() { api_no_prompt plain_yes; }
    msg()  { log "msg: $1"; return 0; }          # information only: keep it in the log
    pause_return() { :; }
    clear() { :; }
    open_url() { log "url: $1"; }
}

api_main() {
    local verb="${1:-}" action="${2:-}" kv fn rc
    [ "$EUID" -eq 0 ] || { echo '{"error":"NOT_ROOT"}'; return 1; }
    mkdir -p "$STATE_DIR"; chmod 700 "$STATE_DIR"; touch "$LOG_FILE"; chmod 600 "$LOG_FILE"
    WORK_DIR=$(mktemp -d /tmp/izz-immich.XXXXXX) || return 1
    chmod 700 "$WORK_DIR"
    trap 'rm -rf -- "$WORK_DIR"' EXIT
    [ -r /etc/os-release ] && [ "$(. /etc/os-release && echo "${ID:-}${VERSION_ID:-}")" = "ubuntu24.04" ] && PLATFORM_CAN_MUTATE=true
    LANG_UI=$(state_get LANG_UI); LANG_UI="${LANG_UI:-$(lang_default)}"
    api_enter
    scan_hardware
    case "$verb" in
        status) status_json; return $? ;;
        plan|run) ;;
        *) api_refuse BAD_VERB "Lệnh không hợp lệ" "Unknown verb"; return 2 ;;
    esac
    [[ "$action" =~ ^[a-z]+\.[a-z]+$ ]] && [ -n "${API_ACTIONS[$action]:-}" ] \
        || { api_refuse UNKNOWN_ACTION "Thao tác không có trong danh sách" "Action is not on the list"; return 2; }
    shift 2
    for kv in "$@"; do
        [[ "$kv" =~ ^([a-z_]{1,24})=([A-Za-z0-9._:,-]{0,200})$ ]] \
            || { api_refuse BAD_ARGUMENT "Tham số không hợp lệ" "Invalid argument"; return 2; }
        API_ARG["${BASH_REMATCH[1]}"]="${BASH_REMATCH[2]}"
    done
    fn="api_${verb}_${action//./_}"
    declare -F "$fn" >/dev/null || { api_refuse NOT_IMPLEMENTED "Chưa có thao tác này" "Action not implemented"; return 2; }
    if [ "$verb" = plan ]; then "$fn"; return $?; fi
    log "API run $action ${API_ARG[*]@K}"
    API_RESULT_SENT=false
    if declare -F sec_own_begin >/dev/null; then sec_own_begin; fi
    "$fn"; rc=$?
    if declare -F sec_own_end >/dev/null; then sec_own_end || log "security baseline: our own changes could not be recorded"; fi
    # A run that ends without saying how it ended is a failure, not a success.
    [ "$API_RESULT_SENT" = true ] || { ev_result failed "Dừng giữa chừng" "Stopped half-way" "Không có kết quả xác minh. Xem nhật ký." "There is no verified result. See the log."; rc=1; }
    return "$rc"
}

# run_locked shows a dialog when busy; the API reports it instead.
api_locked() {
    if ! ( exec 8>"$OP_LOCK"; flock -n 8 ); then
        ev_result failed "Đang có việc khác chạy" "Another operation is running" "Thử lại khi việc đó xong." "Try again when it has finished."; return 1
    fi
    run_locked "$@"
}
