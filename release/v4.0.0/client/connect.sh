mkdir -p ~/.ssh && chmod 700 ~/.ssh && cat > ~/.ssh/izz-immich-connect.sh <<'IZZ_CLIENT' && bash ~/.ssh/izz-immich-connect.sh
# izz-immich 4.0.0 - connect from macOS or Linux. Works with bash 3.2 and zsh.
# Run again with: bash ~/.ssh/izz-immich-connect.sh
set -u
# Vietnamese on a computer set to Vietnamese, else English. IZZ_LANG=vi or en decides.
LNG=${IZZ_LANG:-${LC_ALL:-${LC_MESSAGES:-${LANG:-}}}}
if [ -z "${IZZ_LANG:-}" ] && [ "$(uname -s)" = Darwin ]; then LNG=$(defaults read -g AppleLocale 2>/dev/null) || LNG=${LANG:-}; fi
case $LNG in vi*) LNG=vi ;; *) LNG=en ;; esac
t() { if [ "$LNG" = vi ]; then printf '%s' "$1"; else printf '%s' "$2"; fi; }
VER='4.0.0'
SHA='75e82ebbea88cd21d21ae7f7f232b25dc99d48a7e18080e71095c483d811d0a0'
URL='https://raw.githubusercontent.com/dhd-voz/izz-immich/main/release/v4.0.0/izz-immich.sh'
# The IZZ_* variables are for unusual setups and for the automated tests.
SSH_PORT=${IZZ_SSH_PORT:-22}
PANEL=${IZZ_LOCAL_PANEL:-8686}
PHOTO=${IZZ_LOCAL_PHOTO:-2283}
if [ -n "${IZZ_SSH_DIR:-}" ]; then DIR=$IZZ_SSH_DIR; CFGDIR=$IZZ_SSH_DIR; else DIR=$HOME/.ssh; CFGDIR='~/.ssh'; fi
KEY=$DIR/izz_immich_ed25519
CONF=$DIR/izz-immich.conf
KNOWN=$DIR/izz-immich.known_hosts

die() { echo "$(t 'LỖI' 'ERROR'): $*" >&2; exit 1; }

case $SHA in *[!0-9a-f]*|'') die "$(t "Tệp này chưa được dựng từ bản phát hành (thiếu mã SHA-256). Hãy lấy khối lệnh ở trang phát hành." "Unbuilt script: this is a template without version and SHA-256. Copy the block from the release page.")" ;; esac
[ ${#SHA} -eq 64 ] || die "$(t "Mã SHA-256 sai độ dài" "The SHA-256 has the wrong length")"
case $VER in *[!0-9.]*|'') die "$(t "Phiên bản không hợp lệ" "Invalid version")" ;; esac
case $URL in https://*|file://*) ;; *) die "$(t "Địa chỉ tải không hợp lệ" "Invalid download address")" ;; esac
case $URL in *[\'\ ]*) die "$(t "Địa chỉ tải không hợp lệ" "Invalid download address")" ;; esac
for tool in ssh ssh-keygen curl base64; do command -v "$tool" >/dev/null 2>&1 || die "$(t "Thiếu: $tool" "Missing program: $tool")"; done
mkdir -p "$DIR" && chmod 700 "$DIR" || die "$(t "Không tạo được $DIR" "Could not create $DIR")"

# 1. Address and user name. Next time, Enter keeps the saved values.
oldh=''; oldu=''
if [ -f "$CONF" ]; then
  oldh=$(awk '$1=="HostName"{print $2; exit}' "$CONF")
  oldu=$(awk '$1=="User"{print $2; exit}' "$CONF")
fi
printf '%s' "$(t "Địa chỉ IP máy chủ [$oldh]: " "IP address of the server [$oldh]: ")"; read -r h || h=''; h=${h:-$oldh}
printf '%s' "$(t "Tên đăng nhập Ubuntu [$oldu]: " "Ubuntu user name [$oldu]: ")"; read -r u || u=''; u=${u:-$oldu}
printf '%s' "$h" | LC_ALL=C grep -Eq '^[A-Za-z0-9][A-Za-z0-9.:-]*$' || die "$(t "Địa chỉ không hợp lệ: $h" "Invalid address: $h")"
printf '%s' "$u" | LC_ALL=C grep -Eq '^[a-z_][a-z0-9_-]*$' || die "$(t "Tên đăng nhập không hợp lệ: $u" "Invalid user name: $u")"

# 2. A key only for this server
if [ ! -f "$KEY" ]; then
  echo "$(t "Tạo khoá SSH cho máy chủ này. Đặt mật khẩu cho khoá thì an toàn hơn; bấm Enter 2 lần để bỏ qua." "Creating an SSH key for this server. A passphrase is safer; press Enter twice to go without one.")"
  ssh-keygen -q -t ed25519 -C izz-immich -f "$KEY" || die "$(t "Không tạo được khoá" "Could not create the key")"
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
write_conf "$CONF" "$CFGDIR/izz-immich.known_hosts" yes || die "$(t "Không ghi được $CONF" "Could not write $CONF")"

# 4. First time only: the person compares the server's fingerprint.
if [ "$SSH_PORT" = 22 ]; then entry=$h; else entry="[$h]:$SSH_PORT"; fi
if [ ! -f "$KNOWN" ] || ! ssh-keygen -F "$entry" -f "$KNOWN" >/dev/null 2>&1; then
  probe=$DIR/izz-immich.probe
  rm -f "$probe" "$probe.conf"
  write_conf "$probe.conf" "$CFGDIR/izz-immich.probe" accept-new || die "$(t "Không ghi được tệp tạm" "Could not write a temporary file")"
  # No authentication here: the only purpose is to receive the host key.
  ssh -n -F "$probe.conf" -o PreferredAuthentications=none -o BatchMode=yes izz-immich true >/dev/null 2>&1
  rm -f "$probe.conf"
  [ -s "$probe" ] || die "$(t "Không kết nối được tới $h cổng $SSH_PORT. Kiểm tra IP, dây mạng, và OpenSSH trên máy chủ." "Cannot reach $h on port $SSH_PORT. Check the IP address, the network cable, and OpenSSH on the server.")"
  fp=$(ssh-keygen -lf "$probe" | awk '{print $2; exit}')
  echo
  echo "$(t "Kiểm tra xem đây có đúng là máy của bạn không. Trên MÀN HÌNH MÁY CHỦ, gõ lệnh này:" "Make sure that this is really your server. On the SCREEN OF THE SERVER, type this command:")"
  echo "    ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub"
  echo "$(t "Dán hoặc gõ TOÀN BỘ chuỗi bắt đầu bằng SHA256: vào đây. Dán cả dòng cũng được. Phân biệt chữ hoa, chữ thường." "Paste or type the WHOLE text that starts with SHA256: here. The whole line is fine too. Upper and lower case matter.")"
  ok=no
  for try in 1 2 3; do
    printf '%s' "$(t 'Vân tay: ' 'Fingerprint: ')"
    read -r ans || break
    # A few characters are not enough: a key with the same ending is made in hours.
    case " $(printf '%s' "$ans" | tr '\r\t' '  ') " in *" $fp "*|*" ${fp#SHA256:} "*) ok=yes; break ;; esac
    echo "$(t "Chưa khớp." "That does not match.")"
  done
  if [ "$ok" != yes ]; then
    rm -f "$probe"
    die "$(t "Dấu vân tay KHÔNG khớp. Có thể bạn đang nối nhầm máy, hoặc có máy khác đứng giữa. Chưa làm gì cả." "Fingerprint mismatch. This may be another machine, or one in between. Nothing was done.")"
  fi
  cat "$probe" >> "$KNOWN" && rm -f "$probe" || die "$(t "Không lưu được dấu vân tay" "Could not save the fingerprint")"
fi

# 5. Log in with the key; the first time, copy it with the Ubuntu password.
key_login() { ssh -n -F "$CONF" -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no izz-immich true; }
if ! key_login; then
  echo "$(t "Lần đầu dòng 'Permission denied' ở trên là bình thường." "The first time, the line 'Permission denied' above is normal.")"
  pub=$(head -n 1 "$KEY.pub")
  printf '%s' "$pub" | LC_ALL=C grep -Eq '^ssh-ed25519 [A-Za-z0-9+/=]+ izz-immich$' || die "$(t "Khoá công khai có định dạng lạ" "The public key has an unexpected format")"
  echo "$(t "Gõ mật khẩu Ubuntu (màn hình không hiện ký tự):" "Type your Ubuntu password (nothing is shown while you type):")"
  ssh -F "$CONF" -o PubkeyAuthentication=no izz-immich "umask 077; mkdir -p ~/.ssh && touch ~/.ssh/authorized_keys && { grep -qxF '$pub' ~/.ssh/authorized_keys || { tail -c1 ~/.ssh/authorized_keys | read -r _ || echo >> ~/.ssh/authorized_keys; echo '$pub' >> ~/.ssh/authorized_keys; }; }" \
    || die "$(t "Chưa đăng nhập được. Kiểm tra tên, mật khẩu. Nếu máy chủ VỪA CÀI LẠI và ssh báo HOST IDENTIFICATION HAS CHANGED, xoá tệp $KNOWN rồi chạy lại." "Login failed. Check the user name and password. If the server was JUST REINSTALLED and ssh says HOST IDENTIFICATION HAS CHANGED, delete the file $KNOWN and run this again.")"
  key_login || die "$(t "Đã chép khoá nhưng đăng nhập bằng khoá vẫn lỗi" "The key was copied, but logging in with it still fails")"
fi
echo "$(t "OK: đăng nhập bằng khoá" "OK: logged in with the key")"

# 6. Install on the server. Nothing is installed unless the SHA-256 matches.
remote_script() {
cat <<'IZZ_REMOTE'
set -u
say() { printf '%s\n' "$*"; }
t() { if [ "${LNG:-en}" = vi ]; then printf '%s' "$1"; else printf '%s' "$2"; fi; }
bin=${IZZ_BIN:-/usr/local/bin/izz-immich}
panel() { curl -s -o /dev/null --max-time 3 http://127.0.0.1:8686/; }
sha_of() { [ -f "$1" ] && sha256sum "$1" | cut -c1-64; }
have=''
[ -f "$bin" ] && have=$(sed -n 's/^VERSION="\([0-9.]*\)"$/\1/p' "$bin" | head -n 1)
if [ "$(sha_of "$bin")" = "$WANT" ]; then
  say "$(t "OK: izz-immich $VER đã có và đúng mã SHA-256" "OK: izz-immich $VER is already installed and its SHA-256 is right")"
elif [ -n "$have" ] && [ "$have" != "$VER" ] && [ "$(printf '%s\n%s\n' "$have" "$VER" | sort -V | tail -n 1)" = "$have" ]; then
  say "$(t "Máy chủ đang có bản $have, mới hơn $VER. Giữ nguyên, không hạ cấp." "The server has version $have, newer than $VER. It is kept; nothing is downgraded.")"
else
  command -v curl >/dev/null 2>&1 || sudo apt-get install -y curl || exit 20
  d=$(mktemp -d) || exit 20
  trap 'rm -rf "$d"' EXIT
  curl -fsSL -o "$d/izz" "$URL" || exit 20
  got=$(sha_of "$d/izz")
  if [ "$got" != "$WANT" ]; then
    say "$(t "SHA-256 KHÔNG khớp, không cài gì." "SHA-256 mismatch, nothing was installed.")"
    say "$(t "  cần: $WANT" "  expected: $WANT")"
    say "$(t "  nhận: $got" "  received: $got")"
    exit 21
  fi
  sudo install -o root -g root -m 755 "$d/izz" "$bin" || exit 22
  [ "$(sha_of "$bin")" = "$WANT" ] || exit 22
  say "$(t "OK: đã cài izz-immich $VER" "OK: izz-immich $VER is installed")"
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
payload=$( { printf "WANT='%s'\nVER='%s'\nURL='%s'\nLNG='%s'\n" "$SHA" "$VER" "$URL" "$LNG"; remote_script; } | base64 | tr -d '\n' )
ssh -t -F "$CONF" izz-immich "f=\$(mktemp) && echo $payload | base64 -d > \$f && bash \$f; r=\$?; rm -f \$f; exit \$r"
rc=$?
case $rc in
  0) ;;
  20) die "$(t "Máy chủ không tải được công cụ. Kiểm tra Internet của máy chủ. CHƯA cài gì." "The server could not download the tool. Check its internet connection. NOTHING was installed.")" ;;
  21) die "$(t "Tệp tải về SAI mã SHA-256. CHƯA cài gì. Đừng chạy lại cho tới khi hỏi người hỗ trợ." "Checksum mismatch: the downloaded file is not the right one. NOTHING was installed. Ask for help before you run this again.")" ;;
  22) die "$(t "Không cài được tệp vào máy chủ (sai mật khẩu sudo?)." "Could not install the file on the server (wrong sudo password?).")" ;;
  23) die "$(t "Cài trang điều khiển thất bại, xem thông báo ở trên. Vẫn dùng được menu: ssh -t -F \"$CONF\" izz-immich sudo izz-immich" "Installing the control panel failed, see the message above. The menu still works: ssh -t -F \"$CONF\" izz-immich sudo izz-immich")" ;;
  24) die "$(t "Trang điều khiển trên máy chủ không trả lời." "The control panel on the server does not answer.")" ;;
  255) die "$(t "Mất kết nối SSH. Chạy lại khối này." "SSH connection lost. Run this block again.")" ;;
  *) die "$(t "Bước cài trên máy chủ lỗi, mã $rc" "The installation step on the server failed, code $rc")" ;;
esac

# 7. Tunnel and browser. Reconnects by itself after a network drop.
busy() { curl -s -o /dev/null --max-time 2 "http://127.0.0.1:$1/"; [ $? -ne 7 ]; }
for p in "$PANEL" "$PHOTO"; do
  busy "$p" && die "$(t "Cổng $p trên máy này đang bận. Đóng cửa sổ kết nối cũ rồi chạy lại." "Port $p on this computer is in use. Close the old connection window and run this again.")"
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
      echo "$(t "Đã kết nối: $page   (Immich: http://127.0.0.1:$PHOTO/)" "You are connected: $page   (Immich: http://127.0.0.1:$PHOTO/)")"
      echo "$(t "Giữ cửa sổ này mở. Ctrl+C để ngắt; việc trên máy chủ vẫn chạy." "Keep this window open. Ctrl+C disconnects; work on the server goes on.")"
      echo "$(t "Nếu trang hỏi mã ghép mới: ssh -t -F \"$CONF\" izz-immich sudo izz-immich web pair" "If the page asks for a new pairing code: ssh -t -F \"$CONF\" izz-immich sudo izz-immich web pair")"
      if [ -n "${IZZ_BROWSER:-}" ]; then "$IZZ_BROWSER" "$page"
      elif [ "$(uname -s)" = Darwin ]; then open "$page"
      elif command -v xdg-open >/dev/null 2>&1; then xdg-open "$page" >/dev/null 2>&1 &
      fi
    else
      echo "$(t "Đã kết nối lại" "The connection is back (reconnected)")"
    fi
    wait "$pid"
  else
    [ "$opened" = yes ] || die "$(t "Không mở được đường hầm tới trang điều khiển" "Could not open the tunnel to the control panel")"
  fi
  stop_tunnel
  echo "$(t "Mất kết nối. Thử lại sau $delay giây." "Connection lost. Trying again in $delay seconds.")"
  sleep "$delay"
  delay=$((delay * 2)); [ "$delay" -le 30 ] || delay=30
done
IZZ_CLIENT
