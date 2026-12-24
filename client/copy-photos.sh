# Copy a photo folder to the server inbox, then compare every file by SHA-256.
# Needs: the connect script has worked once on this computer.
(
set -u
if [ -n "${IZZ_SSH_DIR:-}" ]; then DIR=$IZZ_SSH_DIR; else DIR=$HOME/.ssh; fi
CONF=$DIR/izz-immich.conf
die() { echo "LỖI / ERROR: $*" >&2; exit 1; }
[ -f "$CONF" ] || die "Chưa có $CONF. Chạy khối kết nối trước. / Run the connect block first."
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
printf 'Kéo thả thư mục ảnh vào đây rồi Enter / drag the photo folder here: '
read -r src || src=''
# Dragging a folder into Terminal adds backslashes or quotes around the path.
case $src in \'*\'|\"*\") src=${src#?}; src=${src%?} ;; *) src=$(printf '%s' "$src" | sed 's/ *$//; s/\\\(.\)/\1/g') ;; esac
src=${src%/}
[ -n "$src" ] && [ -d "$src" ] || die "Không thấy thư mục / folder not found: $src"
if command -v sha256sum >/dev/null 2>&1; then hasher=sha256sum; else hasher='shasum -a 256'; fi
tag=$(printf '%s' "$src" | $hasher | cut -c1-12)
payload=$( { printf "TAG='%s'\n" "$tag"; remote_script; } | base64 | tr -d '\n' )
on_server() { ssh -n -F "$CONF" izz-immich "f=\$(mktemp) && echo $payload | base64 -d > \$f && bash \$f $1; r=\$?; rm -f \$f; exit \$r"; }
list=$(mktemp) || die "mktemp"
trap 'rm -f "$list" "$list.server" "$list.sorted"' EXIT
echo "Đang đọc ảnh trên máy này... / Reading local files..."
find "$src" -type f -exec sh -c 'h=$1; shift; for f; do $h < "$f" || exit 1; done' sh "$hasher" {} + > "$list" || die "Có tệp không đọc được, chưa chép gì. / A file cannot be read."
count=$(wc -l < "$list" | tr -d ' ')
[ "$count" -gt 0 ] || die "Thư mục không có tệp / empty folder"
need=$(( $(du -sk "$src" | cut -f1) * 2 + 10485760 ))
free=$(on_server space) || die "Không kết nối được máy chủ / cannot reach the server"
free=$(printf '%s' "$free" | tr -d ' \r\n')
case $free in *[!0-9]*|'') die "Không đo được chỗ trống trên máy chủ / free space unknown" ;; esac
[ "$free" -ge "$need" ] || die "Máy chủ còn $((free / 1048576)) GB, cần $((need / 1048576)) GB (gấp đôi ảnh + 10 GB). / Not enough space."
dest="izz-inbox/$tag/"
if command -v rsync >/dev/null 2>&1; then
  rsync -rt --partial --progress -e "ssh -F '$CONF'" "$src" "izz-immich:$dest" || die "Chép bị gián đoạn. Chạy lại để chép tiếp. / Interrupted, run again."
else
  scp -F "$CONF" -r "$src" "izz-immich:$dest" || die "Chép bị gián đoạn. Chạy lại. / Interrupted, run again."
fi
echo "Đang đối chiếu trên máy chủ... / Verifying..."
on_server hashes > "$list.server" || die "Không kiểm được trên máy chủ. CHƯA coi là đã chép xong. / Not verified."
# Every local file must be there; leftovers from earlier runs do not count.
tr -d '\r' < "$list.server" | LC_ALL=C sort > "$list.sorted"
count_missing() { cut -c1-64 "$list" | LC_ALL=C sort | LC_ALL=C comm -23 - "$list.sorted" | wc -l | tr -d ' '; }
missing=$(count_missing)
# rsync skips a file whose size and time look right: compare contents once.
if [ "$missing" -ne 0 ] && command -v rsync >/dev/null 2>&1; then
  echo "Có $missing tệp chưa đúng, chép lại theo nội dung... / Copying by content..."
  rsync -rtc --partial -e "ssh -F '$CONF'" "$src" "izz-immich:$dest" || die "Chép bị gián đoạn. Chạy lại. / Interrupted, run again."
  on_server hashes > "$list.server" || die "Không kiểm được trên máy chủ. / Not verified."
  tr -d '\r' < "$list.server" | LC_ALL=C sort > "$list.sorted"
  missing=$(count_missing)
fi
[ "$missing" -eq 0 ] || die "KHÔNG khớp: $missing / $count tệp thiếu hoặc sai trên máy chủ. Chạy lại. / Mismatch."
echo "OK: $count tệp đã đối chiếu SHA-256, nằm ở ~/$dest trên máy chủ."
echo "Tiếp theo: trong izz-immich chọn Nhập một thư mục. Ảnh gốc trên máy này không bị đổi."
)
