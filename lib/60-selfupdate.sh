# shellcheck shell=bash
# =============================================================================
#  SELF-UPDATE — action tool.update version=X.Y.Z
#
#  A release is trusted for ONE reason: the maintainer signed that exact file
#  with a key kept offline (docs/SIGNING.md). HTTPS, GitHub and SHA256SUMS are
#  not enough: whoever takes over the release page can change all three.
#
#  Order: download -> signature -> version in the signed file -> syntax and
#  embedded files -> keep the old copy -> swap -> measure -> or swap back.
#  Nothing from the new file runs before its signature is verified.
# =============================================================================
TOOL_BIN="/usr/local/bin/izz-immich"
SU_KEEP_DIR="/opt/izz-immich/tool"
SU_SELF="${BASH_SOURCE[0]:-}"        # in a release: the one joined file; empty when piped into bash
SU_IDENTITY="release@izz-immich"
SU_NAMESPACE="izz-immich-release"
SU_MAX_BYTES=33554432
# Public keys that may sign a release, one per line, as printed by ssh-keygen:
#   ssh-ed25519 AAAA... izz-immich-release-1
# EMPTY ON PURPOSE until the project owner creates the keys (docs/SIGNING.md).
# While it is empty the tool says so and never updates itself.
SU_PUBLIC_KEYS=""
SU_KEPT=""; SU_VI=""; SU_EN=""; SU_FROM=""

api_register tool.update high

su_why() { SU_VI="$1"; SU_EN="$2"; log "tool.update: $2"; return 1; }

# ---- Versions --------------------------------------------------------------------
# su_relation <from> <to>: same | newer | older | invalid   (is <to> newer?)
su_relation() {
    local -a a b
    local i re='^(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})$'
    [[ "$1" =~ $re && "$2" =~ $re ]] || { echo invalid; return 1; }
    IFS=. read -ra a <<< "$1"; IFS=. read -ra b <<< "$2"
    for i in 0 1 2; do
        [ "${b[i]}" -gt "${a[i]}" ] && { echo newer; return 0; }
        [ "${b[i]}" -lt "${a[i]}" ] && { echo older; return 0; }
    done
    echo same
}
# Read, not run. The web files further down may have a VERSION line of their own.
su_file_version() { [ -f "$1" ] && sed -n '1,60s/^VERSION="\([0-9.]*\)"$/\1/p' "$1"; }

# Newest published version, for the "updates" list of the status. Not trusted for
# anything: the signature and the comparison with the running version decide.
su_latest_version() {
    local u
    u=$(curl -sS -o /dev/null -w '%{redirect_url}' --proto '=https' --connect-timeout 10 --max-time 20 "${REPO_URL}/releases/latest" 2>/dev/null) || return 1
    [[ "$u" =~ /releases/tag/v([0-9]+\.[0-9]+\.[0-9]+)$ ]] || return 1
    printf '%s' "${BASH_REMATCH[1]}"
}
su_available() {   # prints X.Y.Z only when an update can really be offered
    local v
    su_has_key && v=$(su_latest_version) && [ "$(su_relation "$VERSION" "$v")" = newer ] && printf '%s' "$v"
}

# ---- Signature -------------------------------------------------------------------
su_keys() { grep -E '^(ssh-ed25519|sk-ssh-ed25519@openssh\.com) [A-Za-z0-9+/=]+( [^"]*)?$' <<< "$SU_PUBLIC_KEYS"; }
su_has_key() { [ -n "$(su_keys)" ]; }
# su_verify <file> <signature>. The namespace keeps a signature made for another
# purpose (a git commit, an e-mail) from being accepted as a release.
su_verify() {
    local signers="$WORK_DIR/allowed_signers" out
    command -v ssh-keygen >/dev/null 2>&1 || return 1
    [ -s "$1" ] && [ -s "$2" ] && su_has_key || return 1
    su_keys | sed "s/^/${SU_IDENTITY} namespaces=\"${SU_NAMESPACE}\" /" > "$signers" || return 1
    out=$(ssh-keygen -Y verify -f "$signers" -I "$SU_IDENTITY" -n "$SU_NAMESPACE" -s "$2" < "$1" 2>&1) || { log "signature: $out"; return 1; }
    [[ "$out" == "Good \"$SU_NAMESPACE\" signature for $SU_IDENTITY with "* ]] || { log "signature: $out"; return 1; }
    log "signature: $out"
}

# ---- The installed file ------------------------------------------------------------
# su_put_tool <file>: keep the old copy (SU_KEPT), swap atomically, compare.
su_put_tool() {
    local new="$1" have sum kept
    SU_KEPT=""
    if [ -f "$TOOL_BIN" ]; then
        have=$(su_file_version "$TOOL_BIN"); sum=$(sha256sum < "$TOOL_BIN") || return 1
        install -d -m 755 -o root -g root "$SU_KEEP_DIR" || return 1
        kept="$SU_KEEP_DIR/izz-immich-${have:-unknown}-${sum:0:12}"
        # Not executable: it is a way back, not a second tool to run by mistake.
        install -m 644 -o root -g root "$TOOL_BIN" "$kept" && cmp -s "$TOOL_BIN" "$kept" || return 1
        SU_KEPT="$kept"
    fi
    su_swap_file "$new"
}
su_put_back() { [ -f "$1" ] && su_swap_file "$1"; }
su_swap_file() {
    local tmp
    tmp=$(mktemp "${TOOL_BIN}.new.XXXXXX") || return 1
    if cat -- "$1" > "$tmp" && chown root:root "$tmp" && chmod 755 "$tmp" && cmp -s "$1" "$tmp"; then
        sync -f "$tmp" 2>/dev/null || sync
        # The running copy keeps its own inode, so bash never reads a half-changed file.
        mv -f "$tmp" "$TOOL_BIN" && cmp -s "$1" "$TOOL_BIN" && return 0
    fi
    rm -f -- "${tmp:?}"
    return 1
}
su_prune_kept() {   # the three newest old copies are enough
    local f n=0
    while IFS= read -r f; do
        [[ "$f" =~ ^izz-immich-[0-9a-z.]+-[0-9a-f]{12}$ ]] || continue
        n=$((n + 1)); [ "$n" -le 3 ] || rm -f -- "${SU_KEEP_DIR:?}/${f:?}"
    done < <(ls -t "$SU_KEEP_DIR" 2>/dev/null)
}

# Does the tool still measure the machine? --version alone only proves that it starts.
su_status_ok() {
    local out
    out=$(timeout 60 "$TOOL_BIN" api status 2>/dev/null) || true
    [[ "$out" == '{'*'}' ]] && grep -qE "\"tool_version\": *\"${1//./\\.}\"" <<< "$out"
}

# ---- May we? -------------------------------------------------------------------------
# Sets SU_CODE when the answer is no. Changing the tool while a restore or an
# update is half-way would hand the recovery to code that did not start it.
su_allowed() {   # su_allowed <version>
    SU_CODE=""
    su_has_key || { SU_CODE=NO_SIGNING_KEY
        su_why "Tự cập nhật đang tắt: bản này chưa có khoá để kiểm chữ ký. Hãy tải bản mới từ ${REPO_URL}/releases và đối chiếu SHA-256." \
               "Self-update is off: this version has no key to check signatures. Download new versions from ${REPO_URL}/releases and compare the SHA-256."; return 1; }
    case "$(su_relation "$VERSION" "$1")" in
        newer) ;;
        same)  SU_CODE=NOT_NEWER; su_why "Máy đang dùng đúng bản $VERSION." "This machine already runs $VERSION."; return 1 ;;
        older) SU_CODE=NOT_NEWER; su_why "Bản $1 cũ hơn bản đang dùng ($VERSION). Không hạ phiên bản." "Version $1 is older than the running $VERSION. No downgrade."; return 1 ;;
        *)     SU_CODE=BAD_ARGUMENT; su_why "Số phiên bản không hợp lệ" "Invalid version number"; return 1 ;;
    esac
    APP_DIR="${APP_DIR:-$(state_get APP_DIR)}"; APP_DIR="${APP_DIR:-$DEFAULT_APP_DIR}"
    if restore_interrupted; then SU_CODE=RESTORE_INTERRUPTED
        su_why "Lần khôi phục trước bị ngắt giữa chừng. Hãy vào Sửa lỗi xử lý xong rồi mới đổi phiên bản công cụ." \
               "A previous restore was interrupted. Finish it in Repair before changing the tool version."; return 1; fi
    if [ "$(state_get UPDATE_IN_PROGRESS)" = 1 ]; then SU_CODE=UPDATE_UNVERIFIED
        su_why "Lần cập nhật Immich trước chưa xong. Hãy vào Sửa lỗi xử lý xong rồi mới đổi phiên bản công cụ." \
               "The previous Immich update is not finished. Finish it in Repair before changing the tool version."; return 1; fi
    if [ -n "$(state_get PENDING_WORKFLOW)" ]; then SU_CODE=WORK_PENDING
        su_why "Còn việc đang dở: $(state_get PENDING_WORKFLOW). Hãy làm xong việc đó trước." \
               "Unfinished work: $(state_get PENDING_WORKFLOW). Finish it first."; return 1; fi
    # The swap must be able to go back to a known version.
    [ -f "$TOOL_BIN" ] && [ "$(su_file_version "$TOOL_BIN")" = "$VERSION" ] || { SU_CODE=TOOL_MISMATCH
        su_why "Tệp $TOOL_BIN không phải bản đang chạy. Hãy chạy lại: sudo izz-immich web install" \
               "The file $TOOL_BIN is not the running version. Run again: sudo izz-immich web install"; return 1; }
}

# ---- The steps, shared by the API and the menu ------------------------------------------
su_step() {   # su_step <id> run|ok|fail
    if [ "$API_MODE" = true ]; then ev_step "$1" "$2"; return; fi
    case "$1/$2" in
        download/run) say "▶ $(t 'Tải bản mới' 'Download the new version')" ;;
        verify/run)   say "▶ $(t 'Kiểm chữ ký' 'Check the signature')" ;;
        test/run)     say "▶ $(t 'Thử bản mới trước khi dùng' 'Test the new version before using it')" ;;
        swap/run)     say "▶ $(t 'Giữ bản cũ, đổi sang bản mới' 'Keep the old version, switch to the new one')" ;;
        web/run)      say "▶ $(t 'Cập nhật trang điều khiển' 'Update the control panel')" ;;
        *) [ "$2" = ok ] && say_ok "$(t 'đạt' 'passed')" ;;
    esac
}
su_download() {   # su_download <url> <file>
    curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 300 --retry 2 \
         --max-filesize "$SU_MAX_BYTES" -o "$2" "$1" 2>>"$LOG_FILE" && [ -s "$2" ] && [ "$(stat -c %s "$2")" -le "$SU_MAX_BYTES" ]
}

# 0 updated and measured; 1 nothing changed; 2 changed, failed, old version is
# back; 3 changed, failed, and going back failed too.
su_update() {
    local v="$1" new="$WORK_DIR/izz-immich.new" sig="$WORK_DIR/izz-immich.new.sig" base status_worked=false
    SU_FROM="$VERSION"
    if ! command -v ssh-keygen >/dev/null 2>&1; then
        apt_install openssh-client >>"$LOG_FILE" 2>&1 || { su_why "Thiếu ssh-keygen nên không kiểm được chữ ký" "ssh-keygen is missing, so the signature cannot be checked"; return 1; }
    fi
    base="${REPO_URL}/releases/download/v${v}"
    su_step download run
    su_download "$base/izz-immich.sh" "$new" && su_download "$base/izz-immich.sh.sig" "$sig" \
        || { su_step download fail; su_why "Không tải được bản $v hoặc chữ ký của nó. Kiểm tra mạng rồi thử lại." "Could not download version $v or its signature. Check the network and try again."; return 1; }
    su_step download ok

    su_step verify run
    su_verify "$new" "$sig" || { su_step verify fail; su_why "Chữ ký KHÔNG đúng. Tệp có thể đã bị sửa. Không cài gì." "The signature is NOT valid. The file may have been altered. Nothing was installed."; return 1; }
    # A genuine but older file served under a newer name is a replay.
    [ "$(su_file_version "$new")" = "$v" ] && [ "$(su_relation "$VERSION" "$(su_file_version "$new")")" = newer ] \
        || { su_step verify fail; su_why "Tệp có chữ ký đúng nhưng là bản khác bản đã yêu cầu. Không cài gì." "The file is signed but is not the requested version. Nothing was installed."; return 1; }
    su_step verify ok

    su_step test run
    bash -n "$new" 2>>"$LOG_FILE" && [ "$(timeout 60 bash "$new" --version 2>>"$LOG_FILE")" = "$v" ] && timeout 60 bash "$new" web self-check >>"$LOG_FILE" 2>&1 \
        || { su_step test fail; su_why "Bản $v không qua được phép thử. Không cài gì." "Version $v failed its test. Nothing was installed."; return 1; }
    # A status that already fails today says nothing about the new version.
    su_status_ok "$VERSION" && status_worked=true
    su_step test ok

    su_step swap run
    su_put_tool "$new" && [ -n "$SU_KEPT" ] || {
        su_step swap fail
        su_why "Không ghi được bản mới" "Could not write the new version"
        su_go_back; return $?; }
    if [ "$("$TOOL_BIN" --version 2>/dev/null)" != "$v" ] || { [ "$status_worked" = true ] && ! su_status_ok "$v"; }; then
        su_step swap fail
        su_why "Bản mới không đọc được tình trạng máy" "The new version cannot read the state of the machine"
        su_go_back; return $?
    fi
    su_step swap ok

    su_step web run
    # The new version unpacks its own page, checks it and restores the old page
    # by itself when that fails. fd 3 carries the events of this job, not its own.
    if ! "$TOOL_BIN" web upgrade >>"$LOG_FILE" 2>&1 3>&-; then
        su_step web fail
        su_why "Trang điều khiển của bản mới không chạy được" "The control panel of the new version does not work"
        su_go_back; return $?
    fi
    su_step web ok
    su_prune_kept
    log "tool.update: $VERSION -> $v"
}
su_go_back() {
    [ -n "$SU_KEPT" ] || return 1          # no copy was made, so nothing was swapped
    if su_put_back "$SU_KEPT" && [ "$("$TOOL_BIN" --version 2>/dev/null)" = "$SU_FROM" ]; then
        SU_VI="$SU_VI. Đã trả lại bản $SU_FROM."; SU_EN="$SU_EN. Version $SU_FROM is back."; return 2
    fi
    SU_VI="$SU_VI. KHÔNG trả lại được bản cũ. Bản cũ nằm ở $SU_KEPT"
    SU_EN="$SU_EN. The old version could NOT be put back. It is at $SU_KEPT"
    return 3
}

# ---- API ---------------------------------------------------------------------------------
api_plan_tool_update() {
    local v="${API_ARG[version]:-}"; v="${v#v}"
    su_allowed "$v" || { api_refuse "$SU_CODE" "$SU_VI" "$SU_EN"; return 1; }
    local web=""
    web_installed && web=",$(j_t 'Khởi động lại trang điều khiển. Trang mất kết nối vài giây rồi tự nối lại' 'Restart the control panel. The page loses its connection for a few seconds, then reconnects')"
    api_plan_json tool.update "Cập nhật izz-immich lên $v" "Update izz-immich to $v" \
        "[$(j_t "Đổi công cụ từ $VERSION sang $v, chỉ khi chữ ký đúng" "Change the tool from $VERSION to $v, only if its signature is valid"),$(j_t "Giữ bản $VERSION để quay lại" "Keep $VERSION to go back to")$web]" \
        "[$(j_t 'Không động tới ảnh, database, Immich và bản sao lưu' 'Photos, database, Immich and backups are not touched')]" 3
}

api_run_tool_update() {
    local v="${API_ARG[version]:-}"; v="${v#v}"
    ev_steps download "Tải bản $v và chữ ký" "Download version $v and its signature" "Hai tệp có thật và không rỗng" "Both files exist and are not empty" \
             verify "Kiểm chữ ký" "Check the signature" "Đúng khoá của dự án, đúng số phiên bản" "Made with the project key, right version number" \
             test "Thử bản mới" "Test the new version" "Tệp chạy được, các tệp kèm theo đúng mã SHA-256" "The file runs, its embedded files match their SHA-256" \
             swap "Giữ bản cũ, đổi sang bản mới" "Keep the old version, switch to the new one" "Bản mới đọc được tình trạng máy" "The new version can read the state of the machine" \
             web "Cập nhật trang điều khiển" "Update the control panel" "Trang trả lời đúng, chỉ nghe trong máy này" "The page answers correctly, on this machine only"
    if ! su_allowed "$v"; then
        ev_result failed "Chưa cập nhật công cụ" "The tool was not updated" "$SU_VI" "$SU_EN"; return 1
    fi
    api_locked su_api_update "$v"
}
su_api_update() {
    local v="$1" rc
    su_update "$v"; rc=$?
    case "$rc" in
        0) ev_measure "Phiên bản công cụ" "Tool version" "$SU_FROM" "$("$TOOL_BIN" --version 2>/dev/null)"
           ev_result succeeded "Công cụ đã lên $v" "The tool is now $v" "Bản cũ được giữ ở $SU_KEPT" "The old version is kept at $SU_KEPT" ;;
        1) ev_result failed "Chưa cập nhật, không có gì thay đổi" "Not updated, nothing changed" "$SU_VI" "$SU_EN" ;;
        2) ev_result failed "Bản mới không đạt, đã trả lại bản cũ" "The new version failed; the old one is back" "$SU_VI" "$SU_EN" ;;
        *) ev_result verify_failed "Cập nhật lỗi và chưa trả lại được bản cũ" "The update failed and the old version is not back" "$SU_VI" "$SU_EN" ;;
    esac
    return "$rc"
}

# ---- Menu ----------------------------------------------------------------------------------
module_tool_update() {
    local v
    su_has_key || { su_allowed "$VERSION"; msg "$(t "$SU_VI" "$SU_EN")" 11 76; return 1; }
    v=$(su_latest_version) || { msg "$(t 'Không rõ có bản mới không: chưa hỏi được GitHub. Kiểm tra mạng rồi thử lại.' 'Unknown whether there is a new version: GitHub did not answer. Check the network and try again.')" 10 74; return 1; }
    su_allowed "$v" || { msg "$(t "$SU_VI" "$SU_EN")" 11 76; return 1; }
    ask "$(t "Cập nhật izz-immich từ $VERSION lên $v?

Chỉ cài khi chữ ký của dự án đúng. Bản cũ được giữ lại.
Không động tới ảnh, database và Immich." \
             "Update izz-immich from $VERSION to $v?

It is installed only if the project signature is valid. The old version is kept.
Photos, database and Immich are not touched.")" 14 76 || return 1
    clear
    if run_locked su_update "$v"; then
        say_ok "$(t "Công cụ đã lên $v. Hãy mở lại: sudo izz-immich" "The tool is now $v. Start it again: sudo izz-immich")"
        pause_return
        exit 0          # this process still runs the old version
    fi
    say_bad "$(t "$SU_VI" "$SU_EN")"
    pause_return
    return 1
}
