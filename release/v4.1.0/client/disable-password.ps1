& {
  # Turn SSH password login off. It comes back by itself unless a key login is proven.
  # Needs: the connect block has worked once on this computer.
  $ErrorActionPreference = 'Stop'
  $PSNativeCommandUseErrorActionPreference = $false
  # Vietnamese on a computer set to Vietnamese, else English. IZZ_LANG=vi or en decides.
  $Lng = $env:IZZ_LANG; if (-not $Lng) { $Lng = (Get-UICulture).Name }
  if ("$Lng" -like 'vi*') { $Lng = 'vi' } else { $Lng = 'en' }
  function T($Vi, $En) { if ($Lng -eq 'vi') { $Vi } else { $En } }
  if ($env:IZZ_SSH_DIR) { $dir = $env:IZZ_SSH_DIR } else { $dir = Join-Path $HOME '.ssh' }
  $conf = Join-Path $dir 'izz-immich.conf'
  if (-not (Test-Path -LiteralPath $conf)) { throw (T "Chưa có $conf. Chạy khối kết nối trước." "$conf does not exist yet. Run the connect block first.") }
  $utf8 = New-Object System.Text.UTF8Encoding($false)
  $remote = @'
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
'@
  # Sends the server script as base64: no quoting can damage it on the way.
  $command = {
    param($Prefix, $Call)
    $text = ($Prefix + $remote + "`n").Replace("`r", '')
    $payload = [Convert]::ToBase64String($utf8.GetBytes($text))
    'f=$(mktemp) && echo ' + $payload + ' | base64 -d > $f && ' + $Call + '; r=$?; rm -f $f; exit $r'
  }
  $left = T 'CHƯA tắt hẳn: mật khẩu vẫn mở cho những mục in ở trên, thường do một khối Match trong /etc/ssh. Trên máy chủ, đổi các dòng đó thành ''no'', chạy ''sudo sshd -t && sudo systemctl reload ssh'', rồi chạy lại khối này.' 'NOT fully off: passwords still work for the items listed above, usually because of a Match block in /etc/ssh. On the server change those lines to ''no'', run ''sudo sshd -t && sudo systemctl reload ssh'', then run this block again.'
  $min = 10; if ($env:IZZ_ROLLBACK_MIN) { $min = [int]$env:IZZ_ROLLBACK_MIN }
  $keyOnly = '-o','PasswordAuthentication=no','-o','KbdInteractiveAuthentication=no'
  ssh -n -F $conf $keyOnly izz-immich true
  if ($LASTEXITCODE -ne 0) { throw (T 'Đăng nhập bằng khoá chưa chạy. Không đổi gì.' 'Logging in with the key does not work yet. Nothing was changed.') }
  ssh -t -F $conf izz-immich (& $command "LNG='$Lng'`n" "sudo bash `$f apply $min")
  if ($LASTEXITCODE -eq 16) { throw $left }
  if ($LASTEXITCODE -eq 10) { Write-Host (T 'Đăng nhập bằng mật khẩu đã tắt từ trước.' 'Password login was already off.'); return }
  if ($LASTEXITCODE -ne 0) { throw (T "Không tắt được (mã $LASTEXITCODE). Nếu đã đổi, máy chủ tự trả lại sau $min phút." "Could not turn it off (code $LASTEXITCODE). If anything changed, the server undoes it within $min minutes.") }
  Write-Host (T 'Đang thử đăng nhập lại bằng khoá...' 'Testing a new login with the key...')
  ssh -n -F $conf $keyOnly izz-immich true
  if ($LASTEXITCODE -ne 0) { throw (T "Không đăng nhập lại được. Đừng làm gì: máy chủ tự bật lại mật khẩu sau $min phút." "The new login failed. Do nothing: the server allows passwords again within $min minutes.") }
  ssh -t -F $conf izz-immich (& $command "LNG='$Lng'`n" 'sudo bash $f confirm')
  if ($LASTEXITCODE -eq 16) { throw $left }
  if ($LASTEXITCODE -ne 0) { throw (T "Chưa xác nhận được. Máy chủ tự bật lại mật khẩu sau tối đa $min phút." "Not confirmed. The server allows passwords again within $min minutes at most.") }
  Write-Host (T 'OK: đã tắt đăng nhập bằng mật khẩu. Giữ kỹ máy này; mất khoá thì phải dùng màn hình máy chủ.' 'OK: password login is off. Keep this computer safe; without its key you need the screen of the server.') -ForegroundColor Green
  Write-Host (T 'Bật lại (trên máy chủ): sudo rm /etc/ssh/sshd_config.d/10-izz-immich.conf && sudo systemctl reload ssh' 'To undo it (on the server): sudo rm /etc/ssh/sshd_config.d/10-izz-immich.conf && sudo systemctl reload ssh')
}
