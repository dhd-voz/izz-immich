mkdir -p ~/.ssh && chmod 700 ~/.ssh && cat > ~/.ssh/izz-immich-connect.sh <<'IZZ_CLIENT' && bash ~/.ssh/izz-immich-connect.sh
# izz-immich @@VERSION@@ - connect from macOS or Linux. Works with bash 3.2 and zsh.
# Run again with: bash ~/.ssh/izz-immich-connect.sh
set -u
VER='@@VERSION@@'
SHA='@@SHA256@@'
URL='@@URL@@'
# The IZZ_* variables are for unusual setups and for the automated tests.
SSH_PORT=${IZZ_SSH_PORT:-22}
PANEL=${IZZ_LOCAL_PANEL:-8686}
PHOTO=${IZZ_LOCAL_PHOTO:-2283}
if [ -n "${IZZ_SSH_DIR:-}" ]; then DIR=$IZZ_SSH_DIR; CFGDIR=$IZZ_SSH_DIR; else DIR=$HOME/.ssh; CFGDIR='~/.ssh'; fi
KEY=$DIR/izz_immich_ed25519
CONF=$DIR/izz-immich.conf
KNOWN=$DIR/izz-immich.known_hosts

die() { echo "LỖI / ERROR: $*" >&2; exit 1; }

case $SHA in *[!0-9a-f]*|'') die "Tệp này chưa được dựng từ bản phát hành (thiếu mã SHA-256). Hãy lấy khối lệnh ở trang phát hành. / Unbuilt script." ;; esac
[ ${#SHA} -eq 64 ] || die "Mã SHA-256 sai độ dài / bad SHA-256 length"
case $VER in *[!0-9.]*|'') die "Phiên bản không hợp lệ / bad version" ;; esac
case $URL in https://*|file://*) ;; *) die "Địa chỉ tải không hợp lệ / bad URL" ;; esac
case $URL in *[\'\ ]*) die "Địa chỉ tải không hợp lệ / bad URL" ;; esac
for tool in ssh ssh-keygen curl base64; do command -v "$tool" >/dev/null 2>&1 || die "Thiếu / missing: $tool"; done
mkdir -p "$DIR" && chmod 700 "$DIR" || die "Không tạo được $DIR"

# 1. Address and user name. Next time, Enter keeps the saved values.
oldh=''; oldu=''
if [ -f "$CONF" ]; then
  oldh=$(awk '$1=="HostName"{print $2; exit}' "$CONF")
  oldu=$(awk '$1=="User"{print $2; exit}' "$CONF")
fi
printf 'Địa chỉ IP máy chủ / server IP [%s]: ' "$oldh"; read -r h || h=''; h=${h:-$oldh}
printf 'Tên đăng nhập Ubuntu / user name [%s]: ' "$oldu"; read -r u || u=''; u=${u:-$oldu}
printf '%s' "$h" | LC_ALL=C grep -Eq '^[A-Za-z0-9][A-Za-z0-9.:-]*$' || die "Địa chỉ không hợp lệ / bad address: $h"
printf '%s' "$u" | LC_ALL=C grep -Eq '^[a-z_][a-z0-9_-]*$' || die "Tên đăng nhập không hợp lệ / bad user name: $u"

# 2. A key only for this server
if [ ! -f "$KEY" ]; then
  echo "Tạo khoá SSH cho máy chủ này. Đặt mật khẩu cho khoá thì an toàn hơn; bấm Enter 2 lần để bỏ qua."
  ssh-keygen -q -t ed25519 -C izz-immich -f "$KEY" || die "Không tạo được khoá / key not created"
fi

# 3. Private configuration files. ~/.ssh/config is never touched.
write_conf() {  # write_conf <file> <known_hosts path> <StrictHostKeyChecking>
  cat > "$1" <<EOF
Host izz-immich izz-immich-web
  HostName $h
  User $u
  Port $SSH_PORT
  IdentityFile "$CFGDIR/izz_immich_ed25519"
  IdentitiesOnly yes
  UserKnownHostsFile "$2"
  GlobalKnownHostsFile /dev/null
  StrictHostKeyChecking $3
  HostKeyAlgorithms ssh-ed25519
  ForwardAgent no
  ConnectTimeout 10
  ServerAliveInterval 15
  ServerAliveCountMax 3
  IgnoreUnknown UseKeychain
  UseKeychain yes
  AddKeysToAgent yes
Host izz-immich-web
  LocalForward 127.0.0.1:$PANEL 127.0.0.1:8686
  LocalForward 127.0.0.1:$PHOTO 127.0.0.1:2283
  ExitOnForwardFailure yes
EOF
}
write_conf "$CONF" "$CFGDIR/izz-immich.known_hosts" yes || die "Không ghi được / cannot write $CONF"

# 4. First time only: the person compares the server's fingerprint.
if [ "$SSH_PORT" = 22 ]; then entry=$h; else entry="[$h]:$SSH_PORT"; fi
if [ ! -f "$KNOWN" ] || ! ssh-keygen -F "$entry" -f "$KNOWN" >/dev/null 2>&1; then
  probe=$DIR/izz-immich.probe
  rm -f "$probe" "$probe.conf"
  write_conf "$probe.conf" "$CFGDIR/izz-immich.probe" accept-new || die "Không ghi được tệp tạm"
  # No authentication here: the only purpose is to receive the host key.
  ssh -n -F "$probe.conf" -o PreferredAuthentications=none -o BatchMode=yes izz-immich true >/dev/null 2>&1
  rm -f "$probe.conf"
  [ -s "$probe" ] || die "Không kết nối được tới $h cổng $SSH_PORT. Kiểm tra IP, dây mạng, và OpenSSH trên máy chủ. / Cannot reach the server."
  fp=$(ssh-keygen -lf "$probe" | awk '{print $2; exit}')
  echo
  echo "Kiểm tra xem đây có đúng là máy của bạn không. Trên MÀN HÌNH MÁY CHỦ, gõ lệnh này:"
  echo "Make sure that this is really your server. On the SCREEN OF THE SERVER, run:"
  echo "    ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub"
  echo "Dán hoặc gõ TOÀN BỘ chuỗi bắt đầu bằng SHA256: vào đây. Dán cả dòng cũng được. Phân biệt chữ hoa, chữ thường."
  echo "Paste or type the WHOLE text that starts with SHA256: here. The whole line is fine too. Upper and lower case matter."
  ok=no
  for try in 1 2 3; do
    printf 'Vân tay / fingerprint: '
    read -r ans || break
    # A few characters are not enough: a key with the same ending is made in hours.
    case " $(printf '%s' "$ans" | tr '\r\t' '  ') " in *" $fp "*|*" ${fp#SHA256:} "*) ok=yes; break ;; esac
    echo "Chưa khớp / does not match."
  done
  if [ "$ok" != yes ]; then
    rm -f "$probe"
    die "Dấu vân tay KHÔNG khớp. Có thể bạn đang nối nhầm máy, hoặc có máy khác đứng giữa. Chưa làm gì cả. / Fingerprint mismatch. This may be another machine, or one in between. Nothing was done."
  fi
  cat "$probe" >> "$KNOWN" && rm -f "$probe" || die "Không lưu được dấu vân tay"
fi

# 5. Log in with the key; the first time, copy it with the Ubuntu password.
key_login() { ssh -n -F "$CONF" -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no izz-immich true; }
if ! key_login; then
  echo "Lần đầu dòng 'Permission denied' ở trên là bình thường. / Normal on the first run."
  pub=$(head -n 1 "$KEY.pub")
  printf '%s' "$pub" | LC_ALL=C grep -Eq '^ssh-ed25519 [A-Za-z0-9+/=]+ izz-immich$' || die "Khoá công khai có định dạng lạ / unexpected public key"
  echo "Gõ mật khẩu Ubuntu (màn hình không hiện ký tự) / Ubuntu password:"
  ssh -F "$CONF" -o PubkeyAuthentication=no izz-immich "umask 077; mkdir -p ~/.ssh && touch ~/.ssh/authorized_keys && { grep -qxF '$pub' ~/.ssh/authorized_keys || { tail -c1 ~/.ssh/authorized_keys | read -r _ || echo >> ~/.ssh/authorized_keys; echo '$pub' >> ~/.ssh/authorized_keys; }; }" \
    || die "Chưa đăng nhập được. Kiểm tra tên, mật khẩu. Nếu máy chủ VỪA CÀI LẠI và ssh báo HOST IDENTIFICATION HAS CHANGED, xoá tệp $KNOWN rồi chạy lại. / Login failed."
  key_login || die "Đã chép khoá nhưng đăng nhập bằng khoá vẫn lỗi / key login still fails"
fi
echo "OK: đăng nhập bằng khoá / key login works"

# 6. Install on the server. Nothing is installed unless the SHA-256 matches.
remote_script() {
cat <<'IZZ_REMOTE'
set -u
say() { printf '%s\n' "$*"; }
bin=${IZZ_BIN:-/usr/local/bin/izz-immich}
panel() { curl -s -o /dev/null --max-time 3 http://127.0.0.1:8686/; }
sha_of() { [ -f "$1" ] && sha256sum "$1" | cut -c1-64; }
have=''
[ -f "$bin" ] && have=$(sed -n 's/^VERSION="\([0-9.]*\)"$/\1/p' "$bin" | head -n 1)
if [ "$(sha_of "$bin")" = "$WANT" ]; then
  say "OK: izz-immich $VER đã có và đúng mã SHA-256 / already installed and verified"
elif [ -n "$have" ] && [ "$have" != "$VER" ] && [ "$(printf '%s\n%s\n' "$have" "$VER" | sort -V | tail -n 1)" = "$have" ]; then
  say "Máy chủ đang có bản $have, mới hơn $VER. Giữ nguyên, không hạ cấp. / Newer version kept."
else
  command -v curl >/dev/null 2>&1 || sudo apt-get install -y curl || exit 20
  d=$(mktemp -d) || exit 20
  trap 'rm -rf "$d"' EXIT
  curl -fsSL -o "$d/izz" "$URL" || exit 20
  got=$(sha_of "$d/izz")
  if [ "$got" != "$WANT" ]; then
    say "SHA-256 KHÔNG khớp, không cài gì. / SHA-256 mismatch, nothing installed."
    say "  cần / expected: $WANT"
    say "  nhận / received: $got"
    exit 21
  fi
  sudo install -o root -g root -m 755 "$d/izz" "$bin" || exit 22
  [ "$(sha_of "$bin")" = "$WANT" ] || exit 22
  say "OK: đã cài izz-immich $VER / installed"
fi
# The web page is installed again when it does not answer or the tool changed.
cur=$(sha_of "$bin")
mark=$HOME/.izz-immich-web-sha
if ! panel || [ "$(cat "$mark" 2>/dev/null)" != "$cur" ]; then
  sudo "$bin" web install || exit 23
  n=0
  until panel; do
    n=$((n + 1)); [ "$n" -ge 30 ] && exit 24
    sleep 1
  done
  printf '%s\n' "$cur" > "$mark"
fi
exit 0
IZZ_REMOTE
}
payload=$( { printf "WANT='%s'\nVER='%s'\nURL='%s'\n" "$SHA" "$VER" "$URL"; remote_script; } | base64 | tr -d '\n' )
ssh -t -F "$CONF" izz-immich "f=\$(mktemp) && echo $payload | base64 -d > \$f && bash \$f; r=\$?; rm -f \$f; exit \$r"
rc=$?
case $rc in
  0) ;;
  20) die "Máy chủ không tải được công cụ. Kiểm tra Internet của máy chủ. CHƯA cài gì. / Download failed." ;;
  21) die "Tệp tải về SAI mã SHA-256. CHƯA cài gì. Đừng chạy lại cho tới khi hỏi người hỗ trợ. / Checksum mismatch." ;;
  22) die "Không cài được tệp vào máy chủ (sai mật khẩu sudo?). / Install failed." ;;
  23) die "Cài trang điều khiển thất bại, xem thông báo ở trên. Vẫn dùng được menu: ssh -t -F \"$CONF\" izz-immich sudo izz-immich" ;;
  24) die "Trang điều khiển trên máy chủ không trả lời. / The web page on the server does not answer." ;;
  255) die "Mất kết nối SSH. Chạy lại khối này. / SSH connection lost." ;;
  *) die "Bước cài trên máy chủ lỗi, mã $rc / server step failed" ;;
esac

# 7. Tunnel and browser. Reconnects by itself after a network drop.
busy() { curl -s -o /dev/null --max-time 2 "http://127.0.0.1:$1/"; [ $? -ne 7 ]; }
for p in "$PANEL" "$PHOTO"; do
  busy "$p" && die "Cổng $p trên máy này đang bận. Đóng cửa sổ kết nối cũ rồi chạy lại. / Local port busy."
done
pid=''
stop_tunnel() { if [ -n "$pid" ]; then kill "$pid" 2>/dev/null; pid=''; fi; }
trap stop_tunnel EXIT
trap 'exit 130' INT TERM HUP
page="http://127.0.0.1:$PANEL/"
opened=no
delay=2
while :; do
  ssh -n -N -F "$CONF" izz-immich-web &
  pid=$!
  up=no
  i=0
  while [ $i -lt 45 ] && kill -0 "$pid" 2>/dev/null; do
    if curl -s -o /dev/null --max-time 2 "$page"; then up=yes; break; fi
    sleep 1; i=$((i + 1))
  done
  if [ "$up" = yes ]; then
    delay=2
    if [ "$opened" = no ]; then
      opened=yes
      echo "Đã kết nối / connected: $page   (Immich: http://127.0.0.1:$PHOTO/)"
      echo "Giữ cửa sổ này mở. Ctrl+C để ngắt; việc trên máy chủ vẫn chạy. / Keep this window open."
      echo "Nếu trang hỏi mã ghép mới / for a new pairing code: ssh -t -F \"$CONF\" izz-immich sudo izz-immich web pair"
      if [ -n "${IZZ_BROWSER:-}" ]; then "$IZZ_BROWSER" "$page"
      elif [ "$(uname -s)" = Darwin ]; then open "$page"
      elif command -v xdg-open >/dev/null 2>&1; then xdg-open "$page" >/dev/null 2>&1 &
      fi
    else
      echo "Đã kết nối lại / reconnected"
    fi
    wait "$pid"
  else
    [ "$opened" = yes ] || die "Không mở được đường hầm tới trang điều khiển / tunnel failed"
  fi
  stop_tunnel
  echo "Mất kết nối. Thử lại sau $delay giây. / Connection lost, retrying."
  sleep "$delay"
  delay=$((delay * 2)); [ "$delay" -le 30 ] || delay=30
done
IZZ_CLIENT
