& {
  # Turn SSH password login off. It comes back by itself unless a key login is proven.
  # Needs: the connect block has worked once on this computer.
  $ErrorActionPreference = 'Stop'
  $PSNativeCommandUseErrorActionPreference = $false
  if ($env:IZZ_SSH_DIR) { $dir = $env:IZZ_SSH_DIR } else { $dir = Join-Path $HOME '.ssh' }
  $conf = Join-Path $dir 'izz-immich.conf'
  if (-not (Test-Path -LiteralPath $conf)) { throw "Chưa có $conf. Chạy khối kết nối trước. / Run the connect block first." }
  $utf8 = New-Object System.Text.UTF8Encoding($false)
  $remote = @'
set -u
# IZZ_ROOT is only set by the tests; sudo clears it on a real server.
R=${IZZ_ROOT:-}
drop=$R/etc/ssh/sshd_config.d/10-izz-immich.conf
roll=$R/usr/local/sbin/izz-ssh-rollback.sh
units=$R/etc/systemd/system
say() { printf '%s\n' "$*"; }
off() { t=$(sshd -T) || return 2; printf '%s\n' "$t" | grep -qx 'passwordauthentication no' && printf '%s\n' "$t" | grep -qx 'kbdinteractiveauthentication no'; }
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
  [ "$rc" -eq 2 ] && { say "Không đọc được cấu hình SSH, không đổi gì. / Cannot read sshd settings."; exit 11; }
  [ "$rc" -eq 0 ] && exit 10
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
    say "Không đặt được hẹn giờ quay lui, không đổi gì. / Could not arm the rollback."
    disarm; exit 12
  fi
  # 10- sorts before 50-cloud-init.conf, and sshd keeps the FIRST value it reads.
  if ! printf '%s\n' 'PasswordAuthentication no' 'KbdInteractiveAuthentication no' 'PermitRootLogin prohibit-password' > "$drop" \
     || ! sshd -t || ! systemctl try-reload-or-restart ssh.service || ! off; then
    say "Cấu hình mới không có tác dụng, đã trả lại như cũ. / Change had no effect, undone."
    undo; exit 13
  fi
  exit 0 ;;
confirm)
  if [ ! -f "$drop" ] || ! off; then say "Đã quay lui trước khi xác nhận. / Already rolled back."; exit 14; fi
  disarm
  [ -f "$drop" ] && [ ! -e "$units/izz-ssh-rollback.timer" ] || exit 15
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
  $min = 10; if ($env:IZZ_ROLLBACK_MIN) { $min = [int]$env:IZZ_ROLLBACK_MIN }
  $keyOnly = '-o','PasswordAuthentication=no','-o','KbdInteractiveAuthentication=no'
  ssh -n -F $conf $keyOnly izz-immich true
  if ($LASTEXITCODE -ne 0) { throw 'Đăng nhập bằng khoá chưa chạy. Không đổi gì. / Key login does not work, nothing changed.' }
  ssh -t -F $conf izz-immich (& $command '' "sudo bash `$f apply $min")
  if ($LASTEXITCODE -eq 10) { Write-Host 'Đăng nhập bằng mật khẩu đã tắt từ trước. / Already off.'; return }
  if ($LASTEXITCODE -ne 0) { throw "Không tắt được (mã $LASTEXITCODE). Nếu đã đổi, máy chủ tự trả lại sau $min phút. / Not applied." }
  Write-Host 'Đang thử đăng nhập lại bằng khoá... / Testing a new key login...'
  ssh -n -F $conf $keyOnly izz-immich true
  if ($LASTEXITCODE -ne 0) { throw "Không đăng nhập lại được. Đừng làm gì: máy chủ tự bật lại mật khẩu sau $min phút. / Wait $min minutes." }
  ssh -t -F $conf izz-immich (& $command '' 'sudo bash $f confirm')
  if ($LASTEXITCODE -ne 0) { throw "Chưa xác nhận được. Máy chủ tự bật lại mật khẩu sau tối đa $min phút. / Not confirmed." }
  Write-Host 'OK: đã tắt đăng nhập bằng mật khẩu. Giữ kỹ máy này; mất khoá thì phải dùng màn hình máy chủ.' -ForegroundColor Green
  Write-Host 'Bật lại (trên máy chủ) / to undo: sudo rm /etc/ssh/sshd_config.d/10-izz-immich.conf && sudo systemctl reload ssh'
}
