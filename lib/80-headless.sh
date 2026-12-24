# shellcheck shell=bash
# =============================================================================
#  HEADLESS SERVER — unused LVM space (see docs/CONTRACT.md, section 2)
#
#  The Ubuntu Server installer gives "/" only about 100 GB of a large disk and
#  leaves the rest of the volume group empty, so the disk "fills up" while most
#  of it is unused. This only measures and explains. It never grows a volume:
#  choosing and resizing storage stays with a person.
#
#  headless_issues_json prints one Issue object per line, or nothing.
# =============================================================================
HEADLESS_LVM_MIN_BYTES=5368709120      # less than 5 GB left over is not worth a notice

# Prints "<vg> <lv> <free bytes>" for the volume group that holds "/".
# Returns 1 when "/" is not on LVM, 2 when it cannot be measured.
headless_lvm_root() {
    local src type names vg lv free
    src=$(timeout 3 findmnt -no SOURCE /) && [ -n "$src" ] || return 2
    type=$(timeout 3 lsblk -dno TYPE "$src") && [ -n "$type" ] || return 2
    [ "$type" = lvm ] || return 1
    names=$(timeout 3 lvs --noheadings -o vg_name,lv_name "$src") || return 2
    read -r vg lv <<< "$names"
    [[ "$vg" =~ ^[A-Za-z0-9+_.-]+$ && "$lv" =~ ^[A-Za-z0-9+_.-]+$ ]] || return 2
    free=$(timeout 3 vgs --noheadings --units b --nosuffix -o vg_free "$vg") || return 2
    free="${free//[[:space:]]/}"
    [[ "$free" =~ ^[0-9]+$ ]] || return 2
    printf '%s %s %s\n' "$vg" "$lv" "$free"
}

headless_issue() {  # headless_issue <code> <title T> <summary T> <why T> <evidence json> <guide json> <tech>
    printf '{"code":"%s","severity":"info","part":"disk","title":%s,"summary":%s,"why":%s,"evidence":%s,"blocked_by":[],"action":null,"guide":%s,"security":false,"tech":%s}\n' \
        "$1" "$2" "$3" "$4" "$5" "$6" "$(j_str "$7")"
}

headless_issues_json() {
    local out rc vg lv free gb cmd
    out=$(headless_lvm_root); rc=$?
    [ "$rc" -eq 1 ] && return 0
    if [ "$rc" -ne 0 ]; then
        headless_issue DISK_LOW_UNKNOWN \
            "$(j_t 'Không đo được phần ổ còn bỏ trống' 'Unused disk space could not be measured')" \
            "$(j_t 'Chưa biết ổ hệ thống còn chỗ chưa dùng hay không.' 'It is not known whether the system disk has unused space.')" \
            "$(j_t 'Lệnh đọc thông tin ổ đĩa không trả lời.' 'The disk information commands did not answer.')" \
            '[]' \
            "{\"text\":$(j_t 'Xem bằng lệnh này trong terminal.' 'Check with this command in a terminal.'),\"command\":\"sudo vgs\"}" \
            "findmnt/lsblk/lvs/vgs failed"
        return 0
    fi
    read -r vg lv free <<< "$out"
    [ "$free" -ge "$HEADLESS_LVM_MIN_BYTES" ] || return 0
    gb=$(( free / 1073741824 ))
    cmd="sudo lvextend -r -l +100%FREE /dev/${vg}/${lv}"
    headless_issue DISK_LOW \
        "$(j_t "Ổ hệ thống còn ${gb} GB chưa được dùng" "${gb} GB of the system disk is not used")" \
        "$(j_t 'Ubuntu mới cấp một phần ổ cho hệ thống. Phần còn lại đang bỏ trống.' 'Ubuntu uses only part of the disk for the system. The rest is empty.')" \
        "$(j_t 'Bộ cài Ubuntu Server thường chỉ cấp khoảng 100 GB, nên ổ có thể báo đầy sớm.' 'The Ubuntu Server installer often gives only about 100 GB, so the disk can fill up early.')" \
        "[{\"label\":$(j_t 'Còn trống trong nhóm ổ' 'Free in the volume group'),\"value\":\"${gb} GB (${vg})\"}]" \
        "{\"text\":$(j_t 'Hãy sao lưu trước. Sau đó chạy lệnh này trong terminal để nới ổ. Công cụ không tự làm.' 'Back up first. Then run this command in a terminal to grow the disk. The tool does not do it for you.'),\"command\":$(j_str "$cmd")}" \
        "vg=${vg} lv=${lv} vg_free_bytes=${free}"
}
