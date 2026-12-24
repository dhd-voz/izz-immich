# Turn SSH password login off. It comes back by itself unless a key login is proven.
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
# IZZ_ROOT is only set by the tests; sudo clears it on a real server.
R=${IZZ_ROOT:-}
drop=$R/etc/ssh/sshd_config.d/10-izz-immich.conf
roll=$R/usr/local/sbin/izz-ssh-rollback.sh
units=$R/etc/systemd/system
say() { printf '%s\n' "$*"; }
t() { if [ "${LNG:-en}" = vi ]; then printf '%s' "$1"; else printf '%s' "$2"; fi; }
off() { t=$(sshd -T) || return 2; printf '%s\n' "$t" | grep -qx 'passwordauthentication no' && printf '%s\n' "$t" | grep -qx 'kbdinteractiveauthentication no'; }
# A Match block turns passwords on again for some accounts or addresses, and plain
# "sshd -T" does not show it. So every account that can log in is asked for, and
# the files are searched for blocks that depend on something else.
passwords_left() {
  { getent passwd || echo '?:'; } | while IFS=: read -r u _ _ _ _ _ shell; do
    [ "$u" != '?' ] || { say "  ? getent passwd"; continue; }
    case $shell in */nologin|*/false|*/sync|*/shutdown|*/halt) continue ;; esac
    c=$(sshd -T -C "user=$u,host=client.invalid,addr=203.0.113.9,laddr=203.0.113.1,lport=22" 2>/dev/null) || { say "  ? $u"; continue; }
    if printf '%s\n' "$c" | grep -qxE '(passwordauthentication|kbdinteractiveauthentication) yes'; then say "  $u"; fi
  done
  search "$R/etc/ssh/sshd_config" 0 0
}
search() {  # search <file> <1: included from inside a Match block> <depth>
  [ -r "$1" ] && [ "$3" -lt 10 ] || { say "  ? $1"; return 0; }
  awk -v f="$1" -v m="$2" '
    { l = $0; sub(/^[ \t]+/, "", l); if (l == "" || l ~ /^#/) next
      k = l; sub(/[ \t=].*/, "", k); v = substr(l, length(k) + 1); k = tolower(k)
      sub(/^[ \t]*=?[ \t]*/, "", v); sub(/[ \t]#.*$/, "", v); gsub(/"/, "", v); sub(/[ \t\r]+$/, "", v)
      if (k == "match") m = 1
      else if (k == "include") print "I " m " " v
      else if (m == 1 && k ~ /^(password|kbdinteractive|challengeresponse|skey)authentication$/ && tolower(v) == "yes") print "Y " f ":" NR ": " l }' "$1" |
  while read -r what rest; do
    if [ "$what" = Y ]; then say "  $rest"; continue; fi
    set -f   # the pattern belongs to the server root, so it is expanded below, not here
    for p in ${rest#* }; do
      set +f
      case $p in /*) p=$R$p ;; *) p=$R/etc/ssh/$p ;; esac
      for g in $p; do [ ! -e "$g" ] || search "$g" "${rest%% *}" $(($3 + 1)); done
    done
  done
}
# Never say "off" while somebody can still use a password.
report_left() {
  left=$(passwords_left)
  [ -n "$left" ] || return 0
  say "$(t "Mật khẩu vẫn dùng được với (? = không kiểm được):" "Passwords still work for (? = could not be checked):")"
  say "$left"
  exit 16
}
disarm() {
  systemctl stop izz-ssh-rollback.timer
  systemctl disable izz-ssh-rollback.service
  rm -f "$units/izz-ssh-rollback.service" "$units/izz-ssh-rollback.timer" "$roll"
  systemctl daemon-reload
}
undo() {
  rm -f "$drop" && systemctl --no-block try-reload-or-restart ssh.service && disarm
}
case ${1:-} in
apply)
  min=${2:-10}
  off; rc=$?
  [ "$rc" -eq 2 ] && { say "$(t "Không đọc được cấu hình SSH, không đổi gì." "Could not read the SSH settings, nothing was changed.")"; exit 11; }
  [ "$rc" -eq 0 ] && { report_left; exit 10; }
  # The rollback is armed BEFORE the change. The timer covers a lost session;
  # the enabled service covers a reboot, which would forget a running timer.
  cat > "$roll" <<X || exit 12
#!/bin/sh
rm -f $drop || exit 1
systemctl --no-block try-reload-or-restart ssh.service || exit 1
systemctl stop izz-ssh-rollback.timer
systemctl disable izz-ssh-rollback.service
rm -f $units/izz-ssh-rollback.service $units/izz-ssh-rollback.timer $roll
systemctl daemon-reload
X
  chmod 755 "$roll" || exit 12
  cat > "$units/izz-ssh-rollback.service" <<X || exit 12
[Unit]
Description=izz-immich: allow SSH passwords again (change not confirmed)
[Service]
Type=oneshot
ExecStart=/bin/sh $roll
[Install]
WantedBy=multi-user.target
X
  cat > "$units/izz-ssh-rollback.timer" <<X || exit 12
[Unit]
Description=izz-immich: SSH rollback countdown
[Timer]
OnActiveSec=${min}min
AccuracySec=1s
X
  if ! { systemctl daemon-reload && systemctl enable izz-ssh-rollback.service && systemctl restart izz-ssh-rollback.timer \
         && systemctl is-active --quiet izz-ssh-rollback.timer && systemctl is-enabled --quiet izz-ssh-rollback.service; }; then
    say "$(t "Không đặt được hẹn giờ quay lui, không đổi gì." "Could not set the rollback timer, nothing was changed.")"
    disarm; exit 12
  fi
  # 10- sorts before 50-cloud-init.conf, and sshd keeps the FIRST value it reads.
  if ! printf '%s\n' 'PasswordAuthentication no' 'KbdInteractiveAuthentication no' 'PermitRootLogin prohibit-password' > "$drop" \
     || ! sshd -t || ! systemctl try-reload-or-restart ssh.service || ! off; then
    say "$(t "Cấu hình mới không có tác dụng, đã trả lại như cũ." "The new settings had no effect, so they were undone.")"
    undo; exit 13
  fi
  exit 0 ;;
confirm)
  if [ ! -f "$drop" ] || ! off; then say "$(t "Đã quay lui trước khi xác nhận." "It was already rolled back before the confirmation.")"; exit 14; fi
  disarm
  [ -f "$drop" ] && [ ! -e "$units/izz-ssh-rollback.timer" ] || exit 15
  report_left
  exit 0 ;;
*) exit 2 ;;
esac
IZZ_REMOTE
}
LEFT=$(t "CHƯA tắt hẳn: mật khẩu vẫn mở cho những mục in ở trên, thường do một khối Match trong /etc/ssh. Trên máy chủ, đổi các dòng đó thành 'no', chạy 'sudo sshd -t && sudo systemctl reload ssh', rồi chạy lại khối này." "NOT fully off: passwords still work for the items listed above, usually because of a Match block in /etc/ssh. On the server change those lines to 'no', run 'sudo sshd -t && sudo systemctl reload ssh', then run this block again.")
MIN=${IZZ_ROLLBACK_MIN:-10}
case $MIN in *[!0-9]*|'') die "IZZ_ROLLBACK_MIN" ;; esac
login() { ssh -n -F "$CONF" -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no izz-immich true; }
login || die "$(t "Đăng nhập bằng khoá chưa chạy. Không đổi gì." "Logging in with the key does not work yet. Nothing was changed.")"
payload=$( { printf "LNG='%s'\n" "$LNG"; remote_script; } | base64 | tr -d '\n')
on_server() { ssh -t -F "$CONF" izz-immich "f=\$(mktemp) && echo $payload | base64 -d > \$f && sudo bash \$f $1; r=\$?; rm -f \$f; exit \$r"; }
on_server "apply $MIN"
rc=$?
case $rc in
  0) ;;
  16) die "$LEFT" ;;
  10) echo "$(t "Đăng nhập bằng mật khẩu đã tắt từ trước." "Password login was already off.")"; exit 0 ;;
  *) die "$(t "Không tắt được (mã $rc). Nếu đã đổi, máy chủ tự trả lại sau $MIN phút." "Could not turn it off (code $rc). If anything changed, the server undoes it within $MIN minutes.")" ;;
esac
echo "$(t "Đang thử đăng nhập lại bằng khoá..." "Testing a new login with the key...")"
login || die "$(t "Không đăng nhập lại được. Đừng làm gì: máy chủ tự bật lại mật khẩu sau $MIN phút." "The new login failed. Do nothing: the server allows passwords again within $MIN minutes.")"
on_server confirm
rc=$?
[ "$rc" -ne 16 ] || die "$LEFT"
[ "$rc" -eq 0 ] || die "$(t "Chưa xác nhận được. Máy chủ tự bật lại mật khẩu sau tối đa $MIN phút." "Not confirmed. The server allows passwords again within $MIN minutes at most.")"
echo "$(t "OK: đã tắt đăng nhập bằng mật khẩu. Giữ kỹ máy này; mất khoá thì phải dùng màn hình máy chủ." "OK: password login is off. Keep this computer safe; without its key you need the screen of the server.")"
echo "$(t "Bật lại (trên máy chủ): sudo rm /etc/ssh/sshd_config.d/10-izz-immich.conf && sudo systemctl reload ssh" "To undo it (on the server): sudo rm /etc/ssh/sshd_config.d/10-izz-immich.conf && sudo systemctl reload ssh")"
)
