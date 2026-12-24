# shellcheck shell=bash
# =============================================================================
#  IMMICH v3 -> v4, and PostgreSQL 14 -> 19 as a separate, optional step
#
#  Facts this file relies on (official sources, read on 2026-12-23):
#   * v4 accepts PostgreSQL >= 14 and VectorChord >= 0.4, < 2, so the database
#     may stay on 14 during the move (server/src/constants.ts of v4.0.1).
#   * The v4 Compose file adds "./cache:/cache" to immich-server.
#   * There is no way back except restoring a backup, and v3 gets no more fixes.
#   * PostgreSQL 19 images keep the cluster in <DB_DATA_LOCATION>/19. The
#     "-upgrade" image copies it there and moves the old one to
#     <DB_DATA_LOCATION>/14.bak (immich-app/base-images, postgres/).
#
#  Entry points: v4_upgrade (terminal), v4_api_plan and v4_api_run (web),
#  pg19_upgrade (terminal). Nothing here runs unless v4_enabled is true.
# =============================================================================
V4_FROM="v3.4.3"                 # the only tested starting point is this or a later v3
V4_PG14_IMAGE="ghcr.io/immich-app/postgres:14-vectorchord0.4.3-pgvectors0.2.0@sha256:bcf63357191b76a916ae5eb93464d65c07511da41e3bf7a8416db519b40b1c23"
PG19_UPGRADE_IMAGE="ghcr.io/immich-app/postgres:19-vectorchord1.5.0-upgrade@sha256:2f889bba4bae8f4dea738d6211339cd062a9ff59793d8eeafc820e2874c4d5ed"
PG19_IMAGE="ghcr.io/immich-app/postgres:19-vectorchord1.5.0@sha256:a1c18549fff597b92a7b7dbe25aac3f0a284195b2ca49d89a5fb15a1a226e0c3"
V4_POLL=5                        # seconds between two looks at a starting service
V4_STALL_SEC=1200                # give up after this long without any sign of work
V4_MAX_WAIT=21600                # and after this long in any case
V4_IMAGE_GB=10                   # room for the new images

v4_enabled() { [ "$IMMICH_MAX_MAJOR" -ge 4 ] || [ "${IZZ_ENABLE_V4:-}" = 1 ]; }
# True when this update crosses into v4 and must therefore come through this
# file. A running version that cannot be read is sent here too: it is refused.
v4_is_move() {   # v4_is_move <running> <target>
    local c t; c=$(immich_major "$1") || c=""; t=$(immich_major "$2") || t=""
    [ "${t:-0}" -ge 4 ] && [ "${c:-0}" -lt 4 ]
}

# ---- Where is the live PostgreSQL cluster? -----------------------------------
# Up to 17 the cluster is the mounted folder itself. From 18 on it is <N> (old
# mount path) or <N>/docker (new mount path). The numbered folder wins: when an
# upgrade is cut off while the old files are moved aside, both exist.
pg_cluster_dir() {
    local d="${1%/}" n sub
    [ -n "$d" ] || return 1
    while IFS= read -r n; do
        [ -n "$n" ] || continue
        for sub in "$n" "$n/docker"; do
            if [ "$(cat "$d/$sub/PG_VERSION" 2>/dev/null)" = "$n" ]; then printf '%s' "$d/$sub"; return 0; fi
        done
    done < <(find "$d" -mindepth 1 -maxdepth 1 -type d -name '[1-9][0-9]' -printf '%f\n' 2>/dev/null | sort -rn)
    [ -s "$d/PG_VERSION" ] && { printf '%s' "$d"; return 0; }
    return 1
}
pg_has_cluster() { pg_cluster_dir "$1" >/dev/null; }

# ---- Notes shown before anything changes -------------------------------------
V4_NOTES=()                      # triples: kind, Vietnamese, English
v4_note()  { V4_NOTES+=("$1" "$2" "$3"); }
v4_has()   { local i; for ((i = 0; i < ${#V4_NOTES[@]}; i += 3)); do [ "${V4_NOTES[i]}" = "$1" ] && return 0; done; return 1; }
v4_notes() { local i; for ((i = 0; i < ${#V4_NOTES[@]}; i += 3)); do [ "${V4_NOTES[i]}" = "$1" ] && echo "  • $(t "${V4_NOTES[i+1]}" "${V4_NOTES[i+2]}")"; done; return 0; }
v4_notes_json() {
    local i out=""
    for ((i = 0; i < ${#V4_NOTES[@]}; i += 3)); do
        [ "${V4_NOTES[i]}" = "$1" ] && out="${out:+$out,}$(j_t "${V4_NOTES[i+1]}" "${V4_NOTES[i+2]}")"
    done
    printf '[%s]' "$out"
}
# Events exist only in API mode; the terminal has its own text.
v4_ev() { if [ "${API_MODE:-false}" = true ]; then "$@"; fi; }

# ---- Compose: one verified change at a time ----------------------------------
# The file may carry the user's own edits, so it is never regenerated. One line
# is changed, then Compose resolves the result, and the resolved model must
# differ from the old one in exactly the intended place.
v4_py() { python3 -I - "$@" <<'PY'
import json, re, sys
cmd, a = sys.argv[1], sys.argv[2:]

def ind(l): return len(l) - len(l.lstrip(" "))
def block(lines, start, end, key):
    """Header index, header indent and end of the only `key:` child block."""
    kids = [i for i in range(start, end) if lines[i].strip() and not lines[i].lstrip().startswith("#")]
    if not kids: sys.exit("empty block")
    level = ind(lines[kids[0]])
    hits = [i for i in kids if ind(lines[i]) == level and re.match(re.escape(key) + r":\s*(#.*)?$", lines[i].strip())]
    if len(hits) != 1: sys.exit(f"cannot find one '{key}:' block")
    h = hits[0]
    for i in kids:
        # a list may sit at the same indent as its key
        if i > h and (ind(lines[i]) < level or (ind(lines[i]) == level and not lines[i].lstrip().startswith("- "))):
            return h, level, i
    return h, level, end

def edit(path, out, op, ref=None):
    text = open(path, encoding="utf-8", newline="").read()
    if "\t" in text or "\r" in text: sys.exit("tabs or CR in the file")
    lines = text.split("\n")
    s, _, e = block(lines, 0, len(lines), "services")
    if op == "cache":
        h, _, e = block(lines, s + 1, e, "immich-server")
        v, _, e = block(lines, h + 1, e, "volumes")
        items = [i for i in range(v + 1, e) if lines[i].lstrip().startswith("- ")]
        if not items: sys.exit("no volume list")
        i = items[0]
        # after a one-line item, but before a multi-line one
        at = i if re.match(r"-\s+\w+:\s", lines[i].lstrip() + " ") else i + 1
        lines.insert(at, " " * ind(lines[i]) + "- ./cache:/cache")
    else:
        h, _, e = block(lines, s + 1, e, "database")
        hits = [i for i in range(h + 1, e) if re.match(r"image:\s", lines[i].strip())]
        if len(hits) != 1: sys.exit("cannot find one database image")
        lines[hits[0]] = " " * ind(lines[hits[0]]) + "image: " + ref
    open(out, "w", encoding="utf-8", newline="").write("\n".join(lines))

def load(p): return json.load(open(p, encoding="utf-8"))

def same(before, after, op, ref=None):
    b, c = load(before), load(after)
    if op == "cache":
        vol = c["services"]["immich-server"].get("volumes", [])
        new = [v for v in vol if v.get("target") == "/cache"]
        if len(new) != 1: sys.exit("cache mount not resolved")
        vol.remove(new[0])
    else:
        if c["services"]["database"].get("image") != ref: sys.exit("database image is set somewhere else")
        c["services"]["database"]["image"] = b["services"]["database"].get("image")
    if b != c: sys.exit("more than the intended setting changed")

def facts(p):
    s = load(p).get("services", {})
    srv, db, ml = (s.get(k) or {} for k in ("immich-server", "database", "immich-machine-learning"))
    env = lambda x: x.get("environment") or {}
    data = [v for v in db.get("volumes") or [] if v.get("target") == "/var/lib/postgresql/data"]
    print("db_image=" + (db.get("image") or ""))
    print("db_source=" + (data[0].get("source", "") if len(data) == 1 and data[0].get("type") == "bind" else ""))
    print("db_custom=" + ("yes" if db.get("command") or db.get("entrypoint") or db.get("user") or "PGDATA" in env(db) else "no"))
    print("cache=" + ("yes" if any(v.get("target") == "/cache" for v in srv.get("volumes") or []) else "no"))
    print("ml=" + ("yes" if ml else "no"))
    print("ml_rev=" + str(env(ml).get("MACHINE_LEARNING_MODEL_REVISION") or ""))
    print("vector=" + str(env(srv).get("DB_VECTOR_EXTENSION") or ""))
    print("config_file=" + str(env(srv).get("IMMICH_CONFIG_FILE") or ""))
    host = env(srv).get("DB_HOSTNAME") or "database"
    print("db_external=" + ("no" if db and host in ("database", db.get("container_name")) and not env(srv).get("DB_URL") else "yes"))

{"edit": edit, "same": same, "facts": facts}[cmd](*a)
PY
}

v4_model() { (cd "$APP_DIR" && docker compose config --format json) > "$1" 2>>"$LOG_FILE" && [ -s "$1" ]; }
v4_fact()  { sed -n "s/^$1=//p" <<< "$V4_FACTS"; }

# Replace a file through a rename in the same folder, keeping owner and mode.
v4_replace() {
    local tmp; tmp=$(mktemp "$2.XXXXXX") || return 1
    cat "$1" > "$tmp" && chown --reference="$2" "$tmp" && chmod --reference="$2" "$tmp" && sync -f "$tmp" \
        && mv -f "$tmp" "$2" && cmp -s "$1" "$2" && return 0
    rm -f "$tmp"; return 1
}

v4_compose_change() {   # v4_compose_change cache | db-image <ref>
    local f="$APP_DIR/docker-compose.yml" d
    d=$(mktemp -d "$WORK_DIR/compose.XXXXXX") || return 1
    cp "$f" "$d/old.yml" || return 1
    if ! { v4_model "$d/before.json" && v4_py edit "$f" "$d/new.yml" "$@" 2>>"$LOG_FILE"; }; then
        say_bad "$(t 'docker-compose.yml có cách viết riêng nên công cụ không tự sửa. Chưa thay đổi gì.' 'docker-compose.yml has a custom layout, so the tool does not edit it. Nothing was changed.')"
        rm -rf "$d"; return 1
    fi
    v4_replace "$d/new.yml" "$f" || { say_bad "docker-compose.yml"; return 1; }
    if v4_model "$d/after.json" && v4_py same "$d/before.json" "$d/after.json" "$@" 2>>"$LOG_FILE"; then rm -rf "$d"; return 0; fi
    v4_replace "$d/old.yml" "$f" || { say_bad "$(t 'Không trả lại được docker-compose.yml, bản cũ ở' 'Could not put docker-compose.yml back, the old copy is at'): $d/old.yml"; return 1; }
    say_bad "$(t 'Compose không nhận thay đổi như dự kiến. Đã trả lại file cũ.' 'Compose did not take the change as intended. The old file is back.')"
    rm -rf "$d"; return 1
}

v4_snapshot() { mkdir -p "$1" && chmod 700 "$1" && cp -p "$APP_DIR/.env" "$APP_DIR/docker-compose.yml" "$1/" \
    && cmp -s "$APP_DIR/.env" "$1/.env" && cmp -s "$APP_DIR/docker-compose.yml" "$1/docker-compose.yml"; }
v4_put_config_back() { v4_replace "$1/.env" "$APP_DIR/.env" && v4_replace "$1/docker-compose.yml" "$APP_DIR/docker-compose.yml"; }

# ---- Measurements ------------------------------------------------------------
v4_sql() {
    local pg u d
    pg=$(svc_cid database immich_postgres); [ -n "$pg" ] || return 1
    u=$(env_get DB_USERNAME "$APP_DIR/.env"); d=$(env_get DB_DATABASE_NAME "$APP_DIR/.env")
    docker exec "$pg" psql -X -v ON_ERROR_STOP=1 -U "${u:-postgres}" -d "${d:-immich}" -tA -F ' ' -c "$1" 2>>"$LOG_FILE"
}
v4_counts() {   # "photos users albums", or failure: never a guess
    local o; o=$(v4_sql 'SELECT (SELECT count(*) FROM asset), (SELECT count(*) FROM "user"), (SELECT count(*) FROM album)') || return 1
    [[ "$o" =~ ^[0-9]+\ [0-9]+\ [0-9]+$ ]] && printf '%s' "$o"
}
# Phones may upload the moment the server answers, so more is fine, less is not.
v4_counts_ok() {
    local -a b a; read -ra b <<< "$1"; read -ra a <<< "$2"
    [ ${#b[@]} -eq 3 ] && [ ${#a[@]} -eq 3 ] && [ "${a[0]}" -ge "${b[0]}" ] && [ "${a[1]}" -ge "${b[1]}" ] && [ "${a[2]}" -ge "${b[2]}" ]
}
v4_pg_major() { local v; v=$(v4_sql "SELECT current_setting('server_version_num')") || return 1; [[ "$v" =~ ^[0-9]{6}$ ]] && printf '%s' "$((v / 10000))"; }
v4_ver_ge() { [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n1)" = "$2" ]; }

# Wait by signs of work, not by a fixed time: migrating a big library is slow.
# v4_wait <service> <container name> <ready function> [args]
v4_wait() {
    local svc="$1" name="$2" start last now sig old="" cid st; shift 2
    start=$(date +%s); last=$start
    while :; do
        "$@" && return 0
        cid=$(svc_cid_all "$svc" "$name")
        st=$(docker inspect -f '{{.State.Status}} {{.RestartCount}}' "$cid" 2>/dev/null) || st=""
        if [[ "${st##* }" =~ ^[0-9]+$ ]] && [ "${st##* }" -ge 5 ]; then
            say_bad "$(t "$svc khởi động lại liên tục" "$svc keeps restarting")"; docker logs --tail 40 "$cid" >>"$LOG_FILE" 2>&1; return 1
        fi
        now=$(date +%s)
        sig="$(docker logs "$cid" 2>&1 | wc -c) $(du -sb "$(v4_dbdir)" 2>/dev/null | cut -f1)"
        # A long statement writes nothing to the log but is visible as active.
        if [ "$sig" != "$old" ] || [[ "$(v4_sql "SELECT count(*) FROM pg_stat_activity WHERE state = 'active' AND pid <> pg_backend_pid()")" =~ ^[1-9] ]]; then last=$now; old="$sig"; fi
        if [ $((now - last)) -ge "$V4_STALL_SEC" ] || [ $((now - start)) -ge "$V4_MAX_WAIT" ]; then
            say_bad "$(t "Hết thời gian chờ $svc" "Gave up waiting for $svc")"; docker logs --tail 40 "$cid" >>"$LOG_FILE" 2>&1; return 1
        fi
        sleep "$V4_POLL"
    done
}
v4_immich_ready() { immich_http_ok "http://127.0.0.1:$1" 5 && immich_service_state "$APP_DIR"; }
# TCP on purpose: while a cluster is created or upgraded, a temporary server
# answers on the socket only.
v4_db_ready() {
    local pg; pg=$(svc_cid database immich_postgres); [ -n "$pg" ] || return 1
    docker exec "$pg" pg_isready -h 127.0.0.1 >/dev/null 2>&1 && [ "$(v4_pg_major)" = "$1" ]
}
v4_dbdir() { local d; d=$(env_get DB_DATA_LOCATION "$APP_DIR/.env"); [[ -z "$d" || "$d" == /* ]] || d="$APP_DIR/${d#./}"; printf '%s' "${d%/}"; }

# Shared by both plans. Fills V4_FACTS.
v4_common_checks() {
    V4_NOTES=(); V4_FACTS=""
    v4_enabled || v4_note block "Hỗ trợ Immich v4 đang là bản thử nghiệm và chưa bật." "Immich v4 support is experimental and not switched on."
    command -v python3 >/dev/null 2>&1 || { v4_note block "Thiếu python3." "python3 is missing."; return; }
    if restore_interrupted; then v4_note block "Lần khôi phục trước còn dở. Hãy vào Sửa lỗi trước." "A previous restore is unfinished. Open Repair first."; fi
    [ "$(state_get UPDATE_IN_PROGRESS)" != 1 ] || v4_note block "Lần cập nhật trước còn dở. Hãy vào Sửa lỗi trước." "A previous update is unfinished. Open Repair first."
    { immich_service_state "$APP_DIR" && immich_http_ok "http://127.0.0.1:$(get_current_port "$APP_DIR")" 5; } \
        || v4_note block "Immich đang không khoẻ. Hãy vào Sửa lỗi trước." "Immich is not healthy. Open Repair first."
    if v4_model "$WORK_DIR/v4-model.json"; then V4_FACTS=$(v4_py facts "$WORK_DIR/v4-model.json" 2>>"$LOG_FILE") || V4_FACTS=""; fi
    if [ -z "$V4_FACTS" ]; then v4_note block "Không đọc được cấu hình Docker Compose." "Could not read the Docker Compose configuration."
    elif [ "$(v4_fact db_external)" = yes ]; then v4_note block "Database không nằm trong Compose của Immich. Công cụ không tự nâng được." "The database is not part of the Immich Compose file. The tool cannot upgrade it."; fi
}

# ---- v3 -> v4: conditions and plan -------------------------------------------
v4_preflight() {   # v4_preflight <running> <target>; 0 = may go ahead
    local cur="$1" target="$2" o n free root pgn vi va gi ga have
    V4_RAISE_DB=false
    v4_common_checks
    if ! is_stable_immich_version "$cur" || [ "$(immich_major "$cur")" != 3 ] || [ "$(version_target_relation "$cur" "$V4_FROM")" = newer ]; then
        v4_note block "Cần đang chạy Immich $V4_FROM hoặc bản v3 mới hơn (hiện là ${cur:-không rõ})." "Immich $V4_FROM or a later v3 must be running (now: ${cur:-unknown})."
    fi
    { is_stable_immich_version "$target" && [ "$(immich_major "$target")" = 4 ]; } || v4_note block "Bản đích không phải Immich v4: $target" "The target is not Immich v4: $target"

    # server version, VectorChord installed and available, pgvector installed and available
    o=$(v4_sql "SELECT current_setting('server_version_num'), coalesce((SELECT extversion FROM pg_extension WHERE extname='vchord'),'-'), coalesce((SELECT default_version FROM pg_available_extensions WHERE name='vchord'),'-'), coalesce((SELECT extversion FROM pg_extension WHERE extname='vector'),'-'), coalesce((SELECT default_version FROM pg_available_extensions WHERE name='vector'),'-')") || o=""
    read -r pgn vi va gi ga <<< "$o" || true
    if ! [[ "$pgn" =~ ^[0-9]{6}$ ]] || [ -z "$ga" ]; then
        v4_note block "Chưa rõ phiên bản database: không đọc được." "The database version is unknown: it could not be read."
    else
        log "v4 preflight: postgres=$pgn vchord=$vi/$va vector=$gi/$ga"
        [ "$pgn" -ge 140000 ] || v4_note block "PostgreSQL quá cũ, v4 cần từ 14." "PostgreSQL is too old, v4 needs 14 or later."
        if [ "$(v4_fact vector)" = pgvector ]; then have=$ga; n=0.7; else have=$va; n=0.4; fi
        if [ "$have" = - ] || ! v4_ver_ge "$have" "$n"; then
            if [ "$n" = 0.4 ] && [ "$((pgn / 10000))" = 14 ] && [[ "$(v4_fact db_image)" == ghcr.io/immich-app/postgres:14-* ]]; then
                V4_RAISE_DB=true
                v4_note change "Đổi image database để nâng VectorChord $have lên 0.4.3 (vẫn PostgreSQL 14)" "Change the database image to raise VectorChord $have to 0.4.3 (still PostgreSQL 14)"
            else
                v4_note block "Phần tìm kiếm ảnh của database quá cũ ($have, cần từ $n). Hãy đổi image database theo hướng dẫn của Immich." "The vector search extension is too old ($have, $n or later needed). Change the database image as Immich describes."
            fi
        fi
    fi
    root=$(docker info -f '{{.DockerRootDir}}' 2>/dev/null) || root=""
    free=$(df -BG --output=avail "${root:-/var/lib/docker}" 2>/dev/null | tail -1 | tr -dc '0-9') || free=""
    if [ -z "$free" ]; then v4_note block "Không đo được chỗ trống trên ổ hệ thống." "Could not measure free space on the system disk."
    elif [ "$free" -lt "$V4_IMAGE_GB" ]; then v4_note block "Ổ hệ thống còn ${free}GB, cần ít nhất ${V4_IMAGE_GB}GB để tải bản mới." "The system disk has ${free}GB left, at least ${V4_IMAGE_GB}GB is needed for the download."; fi

    v4_note change "Sao lưu đầy đủ trước khi đổi" "Take a complete backup first"
    [ "$(v4_fact cache)" = yes ] || v4_note change "Thêm thư mục đệm /cache cho Immich" "Add the /cache folder for Immich"
    v4_note change "Chuyển Immich từ $cur lên $target, giữ nguyên PostgreSQL hiện tại" "Move Immich from $cur to $target, keeping the current PostgreSQL"

    v4_note warn "Sau khi lên v4 thì không quay lại v3 được, trừ khi khôi phục từ bản sao lưu." "After moving to v4 there is no way back to v3 except restoring the backup."
    n=$(v4_sql "SELECT count(*) FROM session WHERE \"appVersion\" ~ '^v?[12][.]' AND \"updatedAt\" > now() - interval '60 days'") || n=""
    if [[ "$n" =~ ^[1-9][0-9]*$ ]]; then
        v4_note warn "Có $n điện thoại còn dùng ứng dụng Immich bản cũ (v2). Hãy cập nhật ứng dụng trước, nếu không điện thoại sẽ không kết nối được." "$n phones still use the old Immich app (v2). Update the app first or they cannot connect."
    else
        v4_note warn "Ứng dụng Immich trên mọi điện thoại phải là bản v3 trở lên. Bản v2 không kết nối được với máy chủ v4." "The Immich app on every phone must be v3 or later. App v2 cannot connect to a v4 server."
    fi
    if [ "$(v4_fact ml)" = yes ] && [ "$(v4_fact ml_rev)" != v2 ]; then
        v4_note warn "Immich sẽ tải lại bộ nhận diện ảnh, cần Internet sau khi nâng." "Immich will download its recognition models again and needs the Internet afterwards."
    fi
    [ -z "$(v4_fact config_file)" ] || v4_note warn "Bạn dùng file cấu hình riêng. Ở v4, cài đặt cũ trong database có thể có tác dụng lại, hãy kiểm tra sau khi nâng." "You use a config file. In v4, old settings in the database may apply again, so check them afterwards."
    v4_note warn "Bản đồ từ máy chủ riêng, hoặc trang khác nhúng Immich, sẽ bị v4 chặn theo mặc định." "Maps from your own server, or other pages that embed Immich, are blocked by default in v4."
    ! v4_has block
}

# ---- v3 -> v4: the work ------------------------------------------------------
# Up to "no_return" every failure puts the old state back. After it the target
# stays pinned, because starting v3 on a migrated database can destroy it.
# Returns 0 verified, 1 stopped with v3 as before, 2 v4 started but unverified.
v4_apply() {   # v4_apply <running> <target> <backup set>
    local cur="$1" target="$2" set="$3" rb before after port
    V4_COUNTS=""
    v4_ev ev_step prepare run
    if [ "$(get_running_version "$APP_DIR")" != "$cur" ] || ! v4_preflight "$cur" "$target"; then
        say_bad "$(t 'Điều kiện đã thay đổi, dừng lại. Chưa thay đổi gì.' 'The conditions changed, stopped. Nothing was changed.')"; v4_notes block; v4_ev ev_step prepare fail; return 1
    fi
    update_backup_set_valid "$set" "$cur" || { say_bad "$(t 'Bản sao lưu không hợp lệ, dừng lại.' 'The backup is not valid, stopped.')"; v4_ev ev_step prepare fail; return 1; }
    v4_backup_tested "$set" || { say_bad "$(t 'Bản sao lưu này chưa được khôi phục thử, dừng lại.' 'This backup was not test-restored, stopped.')"; v4_ev ev_step prepare fail; return 1; }
    port=$(get_current_port "$APP_DIR")
    rb="${STATE_DIR}/v4-rollback-$(date +%Y%m%d-%H%M%S)"
    v4_snapshot "$rb" || { say_bad "$(t 'Không chụp được cấu hình' 'Could not snapshot the configuration')"; v4_ev ev_step prepare fail; return 1; }

    if ! { [ "$V4_RAISE_DB" != true ] || v4_compose_change db-image "$V4_PG14_IMAGE"; } \
       || ! { [ "$(v4_fact cache)" = yes ] || v4_compose_change cache; } \
       || ! IMMICH_VERSION="$target" pull_guarded "$APP_DIR"; then
        v4_abort "$rb" prepare; return 1
    fi
    v4_ev ev_step prepare ok

    # Stop uploads first, so the numbers before and after mean the same thing.
    v4_ev ev_step upgrade run
    if ! (cd "$APP_DIR" && docker compose stop immich-server) >>"$LOG_FILE" 2>&1 || ! before=$(v4_counts); then
        say_bad "$(t 'Không đếm được số ảnh nên không thể kiểm chứng. Dừng lại.' 'The photos could not be counted, so nothing could be verified. Stopped.')"
        v4_abort "$rb" upgrade; return 1
    fi
    if ! state_write_pairs UPDATE_IN_PROGRESS 1 UPDATE_STAGE starting UPDATE_FROM_VERSION "$cur" UPDATE_TARGET_VERSION "$target" UPDATE_BACKUP_SET "$set" UPDATE_ASSETS "${before%% *}" \
       || ! env_set IMMICH_VERSION "$target" "$APP_DIR/.env"; then
        v4_abort "$rb" upgrade
        state_write_pairs UPDATE_IN_PROGRESS "" UPDATE_STAGE "" UPDATE_FROM_VERSION "" UPDATE_TARGET_VERSION "" UPDATE_BACKUP_SET "" UPDATE_ASSETS ""
        return 1
    fi
    v4_ev ev_no_return upgrade
    say "$(t 'Khởi động Immich v4 và chuyển đổi database. Thư viện lớn có thể mất lâu, đừng tắt máy.' 'Starting Immich v4 and converting the database. A big library can take long, do not switch off.')"
    if ! (cd "$APP_DIR" && docker compose up -d) >>"$LOG_FILE" 2>&1 || ! v4_wait immich-server immich_server v4_immich_ready "$port"; then
        state_set UPDATE_STAGE verify_failed; v4_ev ev_step upgrade fail; return 2
    fi
    firewall_sync_after_compose || say_warn "$(t 'Chưa đồng bộ được tường lửa' 'The firewall rules were not refreshed')"
    v4_ev ev_step upgrade ok; v4_ev ev_step verify run
    after=$(v4_counts) || after=""
    V4_COUNTS="$before > ${after:-?}"; log "v4 counts (photos users albums): $V4_COUNTS"
    v4_ev ev_measure "Ảnh, người dùng, album" "Photos, users, albums" "$before" "${after:-?}"
    if [ "$(get_running_version "$APP_DIR")" != "$target" ] || ! v4_counts_ok "$before" "$after"; then
        say_bad "$(t "Kiểm chứng không đạt. Ảnh, người dùng, album trước và sau: $V4_COUNTS" "Verification failed. Photos, users, albums before and after: $V4_COUNTS")"
        state_set UPDATE_STAGE verify_failed; v4_ev ev_step verify fail; return 2
    fi
    { update_finish_state "$cur" "$target" "$set" && state_set UPDATE_ASSETS ""; } || { say_bad "$(t 'Không ghi được trạng thái' 'Could not write the state')"; v4_ev ev_step verify fail; return 2; }
    v4_ev ev_step verify ok
    say_ok "$(t "Immich đang chạy $target. Ảnh, người dùng, album: $after" "Immich runs $target. Photos, users, albums: $after")"
}

# Undo everything done before the point of no return.
v4_abort() {
    v4_ev ev_step "$2" fail
    if v4_put_config_back "$1"; then say_info "$(t 'Đã trả lại cấu hình cũ.' 'The old configuration is back.')"
    else say_bad "$(t 'Không trả lại được cấu hình cũ, bản sao ở' 'Could not put the old configuration back, the copy is at'): $1"; fi
    # "start" reuses the old containers; "up" could recreate them.
    (cd "$APP_DIR" && docker compose start immich-server) >>"$LOG_FILE" 2>&1
    v4_wait immich-server immich_server v4_immich_ready "$(get_current_port "$APP_DIR")" \
        || say_bad "$(t 'Immich chưa chạy lại. Hãy vào Sửa lỗi.' 'Immich is not running again. Open Repair.')"
}

# True only when <backup set> itself was loaded into a throw-away database and
# passed. The move to v4 is one-way, so "could not be tested" counts as failed.
v4_backup_tested() {
    local f="$BACKUP_MOUNT/.izz-restoretest"
    [ "$(sed -n 's/^result=//p' "$f" 2>/dev/null)" = ok ] && [ "$(sed -n 's/^set=//p' "$f")" = "$(basename "$1")" ]
}
v4_restore_test() {   # v4_restore_test <backup set>
    if ! declare -F api_run_backup_restoretest >/dev/null; then
        say_bad "$(t 'Bản công cụ này không khôi phục thử được bản sao lưu.' 'This release cannot test-restore a backup.')"; return 1
    fi
    say "$(t 'Khôi phục thử bản sao lưu vào database tạm...' 'Restoring the backup into a throw-away database...')"
    # Its events must not mix with ours, and it accepts no arguments of ours.
    # shellcheck disable=SC2034  # read by the sourced API helpers
    ( API_MODE=true; API_OUT=4; API_ARG=(); api_run_backup_restoretest ) 4>>"$LOG_FILE" >>"$LOG_FILE" 2>&1 || return 1
    v4_backup_tested "$1" || { say_bad "$(t 'Bản vừa khôi phục thử không phải bản sao lưu vừa tạo.' 'The backup that was tested is not the one just made.')"; return 1; }
    say_ok "$(t 'Khôi phục thử đạt' 'The restore test passed')"
}

v4_upgrade() {   # terminal: v4_upgrade <running> <target>
    local cur="$1" target="$2" rc
    clear; banner "$(t 'NÂNG LÊN IMMICH v4' 'MOVE TO IMMICH v4')"
    if ! v4_preflight "$cur" "$target"; then
        say_bad "$(t 'Chưa nâng được. Cần xử lý trước:' 'Not possible yet. First take care of:')"; v4_notes block; pause_return; return 1
    fi
    echo; echo "$(t 'Sẽ làm:' 'What will happen:')"; v4_notes change
    echo; echo "$(t 'Cần biết:' 'What to know:')"; v4_notes warn
    pause_return
    update_preupgrade_backup "$cur" || { pause_return; return 1; }
    v4_restore_test "$UPDATE_BACKUP_SET" || { say_bad "$(t 'Khôi phục thử không đạt, nên không nâng.' 'The restore test failed, so the upgrade stops.')"; pause_return; return 1; }
    update_confirm "$cur" "$target" "$UPDATE_BACKUP_SET" || return 1
    run_locked v4_apply "$cur" "$target" "$UPDATE_BACKUP_SET"; rc=$?
    case "$rc" in
        0) msg "$(t "✅ ĐÃ LÊN IMMICH $target\n\nBản sao lưu trước khi nâng:\n$UPDATE_BACKUP_SET" "✅ IMMICH $target IS RUNNING\n\nBackup from before the move:\n$UPDATE_BACKUP_SET")" 13 78 ;;
        2) msg "$(t "⚠️ CHƯA KIỂM CHỨNG ĐƯỢC $target\n\nĐừng tự đổi về v3. Hãy vào Sửa lỗi. Nếu vẫn không được, khôi phục bản:\n$UPDATE_BACKUP_SET" "⚠️ $target IS NOT VERIFIED\n\nDo not change back to v3 by hand. Open Repair. If that does not help, restore:\n$UPDATE_BACKUP_SET")" 15 78 ;;
    esac
    pause_return; [ "$rc" -eq 0 ]
}

# ---- v3 -> v4 for the web page (called by immich.update) ---------------------
# The checks of every update (backup disk, space, release exists) come first.
v4_api_plan() {
    local cur
    flow_args_only version && flow_update_check "$1" full || { api_refuse "$FLOW_CODE" "$FLOW_VI" "$FLOW_EN"; return 1; }
    cur=$(get_running_version "$APP_DIR") || cur=""
    if ! v4_preflight "$cur" "$1"; then
        api_refuse V4_NOT_READY "Chưa lên v4 được:"$'\n'"$(LANG_UI="vi" v4_notes block)" "Cannot move to v4 yet:"$'\n'"$(LANG_UI="en" v4_notes block)"; return 1
    fi
    api_plan_json immich.update "Nâng Immich lên $1" "Move Immich to $1" "$(v4_notes_json change)" "$(v4_notes_json warn)" 30
}
v4_api_run() {
    local cur target="$1" rc
    ev_steps check "Kiểm tra điều kiện" "Check the conditions" "Immich khoẻ, đủ chỗ, database phù hợp" "Immich healthy, enough space, suitable database" \
        backup "Sao lưu và khôi phục thử" "Back up and test the backup" "Bản sao lưu mới, đầy đủ" "A fresh and complete backup" \
        prepare "Tải bản mới" "Download the new version" "Tải đủ, cấu hình hợp lệ" "Complete download, valid configuration" \
        upgrade "Chuyển đổi database" "Convert the database" "Immich v4 trả lời" "Immich v4 answers" \
        verify "Kiểm chứng" "Verify" "Đủ ảnh, người dùng, album" "All photos, users and albums present"
    ev_step check run
    if ! { flow_args_only version && flow_update_check "$target" full; }; then
        ev_step check fail; ev_result failed "Chưa lên v4 được" "Cannot move to v4 yet" "$FLOW_VI" "$FLOW_EN"; return 1
    fi
    cur=$(get_running_version "$APP_DIR") || cur=""
    if ! v4_preflight "$cur" "$target"; then
        ev_step check fail; v4_notes block
        ev_result failed "Chưa lên v4 được" "Cannot move to v4 yet" "$(LANG_UI="vi" v4_notes block)" "$(LANG_UI="en" v4_notes block)"; return 1
    fi
    ev_step check ok; ev_step backup run
    if ! update_preupgrade_backup "$cur" || ! v4_restore_test "$UPDATE_BACKUP_SET"; then
        ev_step backup fail; ev_result failed "Sao lưu không đạt" "The backup did not pass" "Chưa thay đổi gì ở Immich." "Immich was not changed."; return 1
    fi
    ev_step backup ok
    api_locked v4_apply "$cur" "$target" "$UPDATE_BACKUP_SET"; rc=$?
    [ "$API_RESULT_SENT" = true ] && return 1        # busy: api_locked already said so
    case "$rc" in
        0) ev_result succeeded "Đã lên Immich $target" "Immich $target is running" "Ảnh, người dùng, album: $V4_COUNTS" "Photos, users, albums: $V4_COUNTS" ;;
        2) ev_result verify_failed "Chưa kiểm chứng được $target" "$target is not verified" "Hãy dùng Sửa lỗi. Đừng tự đổi về v3." "Use Repair. Do not change back to v3 by hand." ;;
        *) ev_result failed "Không nâng, vẫn là $cur" "Not upgraded, still $cur" "Đã trả lại như trước. Xem nhật ký." "Everything is as before. See the log." ;;
    esac
    return "$rc"
}

# ---- PostgreSQL 14..18 -> 19 -------------------------------------------------
pg19_free_bytes() { df -B1 --output=avail "$1" 2>/dev/null | tail -1 | tr -dc '0-9'; }

pg19_preflight() {
    local cur db major used free x
    v4_common_checks
    cur=$(get_running_version "$APP_DIR") || cur=""
    [ "$(immich_major "${cur:-v0}")" -ge 4 ] || v4_note block "Hãy lên Immich v4 trước." "Move to Immich v4 first."
    major=$(v4_pg_major) || major=""
    db=$(v4_dbdir)
    if [ -z "$major" ]; then v4_note block "Chưa rõ phiên bản database: không đọc được." "The database version is unknown: it could not be read."
    elif [ "$major" -ge 19 ]; then v4_note block "Database đã là PostgreSQL $major." "The database already is PostgreSQL $major."
    elif [ "$major" -lt 14 ] || [ "$(pg_cluster_dir "$db")" != "$db" ] || [ "$(cat "$db/PG_VERSION" 2>/dev/null)" != "$major" ]; then
        v4_note block "Thư mục database không theo cách đặt quen thuộc." "The database folder has an unfamiliar layout."; fi
    PG19_OLD="$major"
    if [ "$(v4_fact db_custom)" != no ] || [[ "$(v4_fact db_image)" != ghcr.io/immich-app/postgres:* ]] || [ "$(v4_fact db_source)" != "$db" ]; then
        v4_note block "Phần database trong docker-compose.yml đã được chỉnh riêng. Công cụ không tự nâng." "The database section of docker-compose.yml is customised. The tool does not upgrade it."; fi
    for x in "$db"/[0-9][0-9] "$db"/[0-9][0-9].bak "$db"/[0-9][0-9].tmp; do
        [ -e "$x" ] && v4_note block "Còn bản database cũ của lần nâng trước: $x" "A database copy from an earlier upgrade is in the way: $x"; done
    used=$(du -sb "$db" 2>/dev/null | cut -f1); free=$(pg19_free_bytes "$db")
    if ! [[ "$used" =~ ^[0-9]+$ && "$free" =~ ^[0-9]+$ ]]; then v4_note block "Không đo được chỗ trống cho database." "Could not measure the space for the database."
    # a full second copy, plus images and new indexes
    elif [ "$free" -lt $((used * 3 / 2 + 5 * 1073741824)) ]; then v4_note block "Không đủ chỗ: nâng cấp cần thêm một bản sao của database." "Not enough space: the upgrade needs a second copy of the database."; fi
    v4_note change "Sao lưu đầy đủ, rồi dừng Immich" "Take a complete backup, then stop Immich"
    v4_note change "Chuyển database từ PostgreSQL ${major:-?} sang 19. Bản cũ được giữ tại $db/${major:-?}.bak" "Move the database from PostgreSQL ${major:-?} to 19. The old one is kept at $db/${major:-?}.bak"
    ! v4_has block
}

# Return to the old cluster from any point at which the upgrade can be cut off.
# The caller has proved that PostgreSQL is stopped. Nothing unique is deleted.
pg19_put_back() {   # pg19_put_back <db folder> <old major> <timestamp>
    local db="$1" old="$2" ts="$3" bak="$1/$2.bak" aside="$1.pg19-failed-$3" e
    [ "$(cat "$db/PG_VERSION" 2>/dev/null)" = "$old" ] || [ "$(cat "$bak/PG_VERSION" 2>/dev/null)" = "$old" ] || return 1
    if [ -d "$bak" ]; then
        while IFS= read -r -d '' e; do [ ! -e "$db/${e##*/}" ] && [ ! -L "$db/${e##*/}" ] || return 1; done < <(find "$bak" -mindepth 1 -maxdepth 1 -print0)
    fi
    if [ -e "$db/19" ]; then
        # A database that is its own mountpoint has no sibling on the same disk.
        if mountpoint -q "$db"; then mv "$db/19" "$db/pg19-failed-$ts" || return 1
        else mkdir -m 700 "$aside" && mv "$db/19" "$aside/19" || return 1; fi
    fi
    if [ -d "$bak" ]; then
        # PG_VERSION last: until then PostgreSQL refuses to start here.
        while IFS= read -r -d '' e; do mv -T "$e" "$db/${e##*/}" || return 1; done < <(find "$bak" -mindepth 1 -maxdepth 1 ! -name PG_VERSION -print0)
        if [ -e "$bak/PG_VERSION" ]; then mv -T "$bak/PG_VERSION" "$db/PG_VERSION" || return 1; fi
        rmdir "$bak" || return 1
    fi
    # An unfinished copy of data that is now back in place.
    if [ -e "$db/19.tmp" ]; then rm -rf -- "$db/19.tmp" || return 1; fi
    [ "$(pg_cluster_dir "$db")" = "$db" ] && [ "$(cat "$db/PG_VERSION")" = "$old" ]
}

pg19_db_stopped() {
    local id; id=$(svc_cid_all database immich_postgres)
    [ -n "$id" ] && [ "$(docker inspect -f '{{.State.Running}}' "$id" 2>/dev/null)" = false ]
}

pg19_rollback() {   # pg19_rollback <db folder> <old major> <config copy> <counts before>
    local now
    say_warn "$(t "Quay lại PostgreSQL $2..." "Returning to PostgreSQL $2...")"
    if ! (cd "$APP_DIR" && docker compose stop immich-server immich-machine-learning database) >>"$LOG_FILE" 2>&1 || ! pg19_db_stopped \
       || ! pg19_put_back "$1" "$2" "$(date +%Y%m%d-%H%M%S)" || ! v4_put_config_back "$3"; then
        say_bad "$(t "Không tự quay lại được. Immich đang dừng, chưa mất dữ liệu. Database: $1, cấu hình cũ: $3" "Could not return by itself. Immich is stopped, no data is lost. Database: $1, old configuration: $3")"; return 1
    fi
    if ! (cd "$APP_DIR" && docker compose up -d) >>"$LOG_FILE" 2>&1 || ! v4_wait immich-server immich_server v4_immich_ready "$(get_current_port "$APP_DIR")" \
       || ! now=$(v4_counts) || ! { [ -z "$4" ] || v4_counts_ok "$4" "$now"; }; then
        say_bad "$(t 'Database cũ đã về chỗ nhưng Immich chưa kiểm chứng được. Hãy vào Sửa lỗi.' 'The old database is back but Immich is not verified. Open Repair.')"; return 1
    fi
    state_write_pairs PG19_IN_PROGRESS "" PG19_OLD "" PG19_RBDIR "" PG19_COUNTS ""
    say_ok "$(t "Đã quay lại PostgreSQL $2. Ảnh, người dùng, album: $now" "Back on PostgreSQL $2. Photos, users, albums: $now")"
}

# The last part is separate so that it can also finish after a power cut.
pg19_finish() {
    local port; port=$(get_current_port "$APP_DIR")
    # The upgrade image keeps working, so failing to swap it is not a failure.
    if [[ "$(v4_model "$WORK_DIR/v4-model.json" && v4_py facts "$WORK_DIR/v4-model.json")" == *"db_image=$PG19_UPGRADE_IMAGE"* ]]; then
        if v4_compose_change db-image "$PG19_IMAGE" && pull_guarded "$APP_DIR" database; then :
        else
            say_warn "$(t 'Giữ image nâng cấp cho database, vẫn chạy bình thường.' 'The database keeps the upgrade image, which works normally.')"
            v4_compose_change db-image "$PG19_UPGRADE_IMAGE" || return 1
        fi
        (cd "$APP_DIR" && docker compose up -d) >>"$LOG_FILE" 2>&1 || return 1
    fi
    v4_wait database immich_postgres v4_db_ready 19 && v4_wait immich-server immich_server v4_immich_ready "$port" || return 1
    state_write_pairs PG19_IN_PROGRESS "" PG19_OLD "" PG19_RBDIR "" PG19_COUNTS ""
}

pg19_apply() {   # pg19_apply <backup set>
    local set="$1" cur db old rb before after
    cur=$(get_running_version "$APP_DIR") || return 1
    if ! pg19_preflight || ! update_backup_set_valid "$set" "$cur"; then
        say_bad "$(t 'Điều kiện không đạt, chưa thay đổi gì.' 'The conditions are not met, nothing was changed.')"; v4_notes block; return 1
    fi
    db=$(v4_dbdir); old="$PG19_OLD"; rb="${STATE_DIR}/pg19-rollback-$(date +%Y%m%d-%H%M%S)"
    v4_snapshot "$rb" || return 1
    if ! v4_compose_change db-image "$PG19_UPGRADE_IMAGE" || ! pull_guarded "$APP_DIR" database \
       || ! (cd "$APP_DIR" && docker compose stop immich-server immich-machine-learning) >>"$LOG_FILE" 2>&1 || ! before=$(v4_counts) \
       || ! state_write_pairs PG19_IN_PROGRESS 1 PG19_OLD "$old" PG19_RBDIR "$rb" PG19_COUNTS "$before"; then
        v4_abort "$rb" upgrade; (cd "$APP_DIR" && docker compose start) >>"$LOG_FILE" 2>&1; return 1
    fi
    say "$(t 'Chuyển đổi database. Đừng tắt máy.' 'Converting the database. Do not switch off.')"
    if ! (cd "$APP_DIR" && docker compose stop database && docker compose up -d --no-deps database) >>"$LOG_FILE" 2>&1 \
       || ! v4_wait database immich_postgres v4_db_ready 19 || ! after=$(v4_counts) || [ "$after" != "$before" ]; then
        say_bad "$(t "Chuyển đổi không đạt. Trước: $before, sau: ${after:-không rõ}" "The conversion failed. Before: $before, after: ${after:-unknown}")"
        pg19_rollback "$db" "$old" "$rb" "$before"; return 1
    fi
    if ! (cd "$APP_DIR" && docker compose up -d) >>"$LOG_FILE" 2>&1 || ! v4_wait immich-server immich_server v4_immich_ready "$(get_current_port "$APP_DIR")"; then
        # Once Immich has answered, phones may have uploaded: going back would lose that.
        if immich_http_ok "http://127.0.0.1:$(get_current_port "$APP_DIR")" 5; then
            say_bad "$(t 'Immich trả lời nhưng chưa khoẻ. Hãy vào Sửa lỗi.' 'Immich answers but is not healthy. Open Repair.')"
        else pg19_rollback "$db" "$old" "$rb" "$before"; fi
        return 1
    fi
    pg19_finish || { say_bad "$(t 'Database đã là 19 nhưng bước cuối chưa xong. Hãy chạy lại mục này.' 'The database is 19 but the last step is unfinished. Run this item again.')"; return 1; }
    after=$(v4_counts) && v4_counts_ok "$before" "$after" || { say_bad "$(t "Số liệu không khớp: $before, ${after:-không rõ}" "The numbers do not match: $before, ${after:-unknown}")"; return 1; }
    say_ok "$(t "Database là PostgreSQL 19. Ảnh, người dùng, album: $after. Bản cũ còn ở $db/$old.bak" "The database is PostgreSQL 19. Photos, users, albums: $after. The old one is still at $db/$old.bak")"
}

pg19_upgrade() {   # terminal, optional
    local cur rc
    clear; banner "$(t 'NÂNG DATABASE LÊN POSTGRESQL 19' 'MOVE THE DATABASE TO POSTGRESQL 19')"
    if [ "$(state_get PG19_IN_PROGRESS)" = 1 ]; then
        # The upgrade image repeats a cut-off upgrade on its own when it starts.
        if [ "$(v4_pg_major)" = 19 ] && v4_immich_ready "$(get_current_port "$APP_DIR")"; then
            run_locked pg19_finish && say_ok "$(t 'Đã hoàn tất lần nâng trước.' 'The earlier upgrade is complete.')"; rc=$?
        else
            ask "$(t 'Lần nâng database trước chưa xong. Quay lại database cũ?' 'The earlier database upgrade is unfinished. Return to the old database?')" 9 74 || return 1
            run_locked pg19_rollback "$(v4_dbdir)" "$(state_get PG19_OLD)" "$(state_get PG19_RBDIR)" "$(state_get PG19_COUNTS)"; rc=$?
        fi
        pause_return; return "$rc"
    fi
    if ! pg19_preflight; then say_bad "$(t 'Chưa nâng được:' 'Not possible yet:')"; v4_notes block; pause_return; return 1; fi
    v4_notes change; echo
    say_info "$(t 'Bước này không bắt buộc với Immich v4.' 'Immich v4 does not require this step.')"
    ask "$(t 'Nâng database lên PostgreSQL 19 ngay bây giờ?' 'Move the database to PostgreSQL 19 now?')" 9 70 || return 1
    cur=$(get_running_version "$APP_DIR")
    update_preupgrade_backup "$cur" && v4_restore_test "$UPDATE_BACKUP_SET" && run_locked pg19_apply "$UPDATE_BACKUP_SET"; rc=$?
    pause_return; return "$rc"
}
