# Copy a photo folder to the server inbox, then compare every file by SHA-256.
# Needs: the connect script has worked once on this computer.
(
set -u
# Vietnamese on a computer set to Vietnamese, else English. IZZ_LANG=vi or en decides.
LNG=${IZZ_LANG:-${LC_ALL:-${LC_MESSAGES:-${LANG:-}}}}
if [ -z "${IZZ_LANG:-}" ] && [ "$(uname -s)" = Darwin ]; then LNG=$(defaults read -g AppleLocale 2>/dev/null) || LNG=${LANG:-}; fi
case $LNG in vi*) LNG=vi ;; *) LNG=en ;; esac
t() { if [ "$LNG" = vi ]; then printf '%s' "$1"; else printf '%s' "$2"; fi; }
if [ -n "${IZZ_SSH_DIR:-}" ]; then DIR=$IZZ_SSH_DIR; else DIR=$HOME/.ssh; fi
CONF=$DIR/izz-immich.conf
die() { echo "$(t 'LỖI' 'ERROR'): $*" >&2; exit 1; }
[ -f "$CONF" ] || die "$(t "Chưa có $CONF. Chạy khối kết nối trước." "$CONF does not exist yet. Run the connect block first.")"
remote_script() {
cat <<'IZZ_REMOTE'
set -u
box=$HOME/izz-inbox/$TAG
case ${1:-} in
space)
  mkdir -p "$box" || exit 30
  df -Pk "$box" | awk 'NR==2 {print $4}' ;;
hashes)
  # One line per file, hash only: file names never cross a console encoding.
  find "$box" -type f -exec sh -c 'for f; do sha256sum < "$f" || exit 1; done' sh {} + | cut -c1-64 ;;
*) exit 2 ;;
esac
IZZ_REMOTE
}
printf '%s' "$(t 'Kéo thả thư mục ảnh vào đây rồi Enter: ' 'Drag the photo folder here, then press Enter: ')"
read -r src || src=''
# Dragging a folder into Terminal adds backslashes or quotes around the path.
case $src in \'*\'|\"*\") src=${src#?}; src=${src%?} ;; *) src=$(printf '%s' "$src" | sed 's/ *$//; s/\\\(.\)/\1/g') ;; esac
src=${src%/}
[ -n "$src" ] && [ -d "$src" ] || die "$(t "Không thấy thư mục: $src" "Folder not found: $src")"
if command -v sha256sum >/dev/null 2>&1; then hasher=sha256sum; else hasher='shasum -a 256'; fi
tag=$(printf '%s' "$src" | $hasher | cut -c1-12)
payload=$( { printf "TAG='%s'\n" "$tag"; remote_script; } | base64 | tr -d '\n' )
on_server() { ssh -n -F "$CONF" izz-immich "f=\$(mktemp) && echo $payload | base64 -d > \$f && bash \$f $1; r=\$?; rm -f \$f; exit \$r"; }
list=$(mktemp) || die "mktemp"
trap 'rm -f "$list" "$list.server" "$list.sorted"' EXIT
echo "$(t "Đang đọc ảnh trên máy này..." "Reading the photos on this computer...")"
find "$src" -type f -exec sh -c 'h=$1; shift; for f; do $h < "$f" || exit 1; done' sh "$hasher" {} + > "$list" || die "$(t "Có tệp không đọc được, chưa chép gì." "A file cannot be read. Nothing was copied.")"
count=$(wc -l < "$list" | tr -d ' ')
[ "$count" -gt 0 ] || die "$(t "Thư mục không có tệp" "The folder has no files")"
need=$(( $(du -sk "$src" | cut -f1) * 2 + 10485760 ))
free=$(on_server space) || die "$(t "Không kết nối được máy chủ" "Cannot reach the server")"
free=$(printf '%s' "$free" | tr -d ' \r\n')
case $free in *[!0-9]*|'') die "$(t "Không đo được chỗ trống trên máy chủ" "Could not measure the free space on the server")" ;; esac
[ "$free" -ge "$need" ] || die "$(t "Máy chủ còn $((free / 1048576)) GB, cần $((need / 1048576)) GB (gấp đôi ảnh + 10 GB)." "Not enough space: the server has $((free / 1048576)) GB free, $((need / 1048576)) GB are needed (twice the photos + 10 GB).")"
dest="izz-inbox/$tag/"
if command -v rsync >/dev/null 2>&1; then
  rsync -rt --partial --progress -e "ssh -F '$CONF'" "$src" "izz-immich:$dest" || die "$(t "Chép bị gián đoạn. Chạy lại để chép tiếp." "The copy was interrupted. Run this again to continue.")"
else
  scp -F "$CONF" -r "$src" "izz-immich:$dest" || die "$(t "Chép bị gián đoạn. Chạy lại." "The copy was interrupted. Run this again.")"
fi
echo "$(t "Đang đối chiếu trên máy chủ..." "Verifying on the server...")"
on_server hashes > "$list.server" || die "$(t "Không kiểm được trên máy chủ. CHƯA coi là đã chép xong." "Could not verify on the server. Do NOT treat the photos as copied.")"
# Every local file must be there; leftovers from earlier runs do not count.
tr -d '\r' < "$list.server" | LC_ALL=C sort > "$list.sorted"
count_missing() { cut -c1-64 "$list" | LC_ALL=C sort | LC_ALL=C comm -23 - "$list.sorted" | wc -l | tr -d ' '; }
missing=$(count_missing)
# rsync skips a file whose size and time look right: compare contents once.
if [ "$missing" -ne 0 ] && command -v rsync >/dev/null 2>&1; then
  echo "$(t "Có $missing tệp chưa đúng, chép lại theo nội dung..." "$missing files are not right yet, copying them again by content...")"
  rsync -rtc --partial -e "ssh -F '$CONF'" "$src" "izz-immich:$dest" || die "$(t "Chép bị gián đoạn. Chạy lại." "The copy was interrupted. Run this again.")"
  on_server hashes > "$list.server" || die "$(t "Không kiểm được trên máy chủ." "Could not verify on the server.")"
  tr -d '\r' < "$list.server" | LC_ALL=C sort > "$list.sorted"
  missing=$(count_missing)
fi
[ "$missing" -eq 0 ] || die "$(t "KHÔNG khớp: $missing / $count tệp thiếu hoặc sai trên máy chủ. Chạy lại." "Mismatch: $missing of $count files are missing or wrong on the server. Run this again.")"
echo "$(t "OK: $count tệp đã đối chiếu SHA-256, nằm ở ~/$dest trên máy chủ." "OK: $count files verified by SHA-256, now in ~/$dest on the server.")"
echo "$(t "Tiếp theo: trong izz-immich chọn Nhập một thư mục. Ảnh gốc trên máy này không bị đổi." "Next: in izz-immich, choose Import a folder. The originals on this computer are not changed.")"
)
