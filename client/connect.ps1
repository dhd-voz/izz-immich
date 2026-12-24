& {
  # izz-immich @@VERSION@@ - connect from Windows. Windows PowerShell 5.1 or PowerShell 7.
  # Paste the whole block into a normal PowerShell window (no administrator needed).
  $ErrorActionPreference = 'Stop'
  $PSNativeCommandUseErrorActionPreference = $false
  $Ver = '@@VERSION@@'
  $Sha = '@@SHA256@@'
  $Url = '@@URL@@'
  # The IZZ_* variables are for unusual setups and for the automated tests.
  $SshPort = 22;  if ($env:IZZ_SSH_PORT)    { $SshPort = [int]$env:IZZ_SSH_PORT }
  $Panel = 8686;  if ($env:IZZ_LOCAL_PANEL) { $Panel = [int]$env:IZZ_LOCAL_PANEL }
  $Photo = 2283;  if ($env:IZZ_LOCAL_PHOTO) { $Photo = [int]$env:IZZ_LOCAL_PHOTO }

  if ($Sha -cnotmatch '^[0-9a-f]{64}$') { throw 'Tệp này chưa được dựng từ bản phát hành (thiếu mã SHA-256). Hãy lấy khối lệnh ở trang phát hành. / Unbuilt script.' }
  if ($Ver -notmatch '^[0-9]+(\.[0-9]+)+$') { throw 'Phiên bản không hợp lệ / bad version' }
  if ($Url -notmatch '^(https|file)://[^ '']+$') { throw 'Địa chỉ tải không hợp lệ / bad URL' }
  foreach ($t in 'ssh','ssh-keygen') {
    if (-not (Get-Command $t -ErrorAction SilentlyContinue)) {
      throw "Thiếu $t. Mở Settings > Optional features, thêm 'OpenSSH Client' rồi dán lại khối này."
    }
  }
  if ($env:IZZ_SSH_DIR) { $dir = $env:IZZ_SSH_DIR; $cfgDir = $env:IZZ_SSH_DIR.Replace('\','/') }
  else { $dir = Join-Path $HOME '.ssh'; $cfgDir = '~/.ssh' }
  $null = New-Item -ItemType Directory -Force -Path $dir
  $key = Join-Path $dir 'izz_immich_ed25519'
  $conf = Join-Path $dir 'izz-immich.conf'
  $known = Join-Path $dir 'izz-immich.known_hosts'
  $utf8 = New-Object System.Text.UTF8Encoding($false)

  # 1. Address and user name. Next time, Enter keeps the saved values.
  $oldH = ''; $oldU = ''
  if (Test-Path -LiteralPath $conf) {
    $txt = [IO.File]::ReadAllText($conf)
    if ($txt -match '(?m)^\s*HostName (\S+)') { $oldH = $Matches[1] }
    if ($txt -match '(?m)^\s*User (\S+)')     { $oldU = $Matches[1] }
  }
  $h = Read-Host "Địa chỉ IP máy chủ / server IP [$oldH]"; if (-not $h) { $h = $oldH }
  $u = Read-Host "Tên đăng nhập Ubuntu / user name [$oldU]"; if (-not $u) { $u = $oldU }
  if ($h -notmatch '^[A-Za-z0-9][A-Za-z0-9.:-]*$') { throw "Địa chỉ không hợp lệ / bad address: $h" }
  if ($u -cnotmatch '^[a-z_][a-z0-9_-]*$')         { throw "Tên đăng nhập không hợp lệ / bad user name: $u" }

  # 2. A key only for this server
  if (-not (Test-Path -LiteralPath $key)) {
    Write-Host 'Tạo khoá SSH cho máy chủ này. Bấm Enter 2 lần để bỏ qua mật khẩu khoá. Nếu đặt, Windows sẽ hỏi lại mỗi lần kết nối.'
    ssh-keygen -q -t ed25519 -C izz-immich -f $key
    if ($LASTEXITCODE -ne 0) { throw 'Không tạo được khoá / key not created' }
  }

  # 3. Private configuration files. ~/.ssh/config is never touched.
  $writeConf = {
    param($File, $KnownPath, $Strict)
    $lines = @(
      'Host izz-immich izz-immich-web'
      "  HostName $h"
      "  User $u"
      "  Port $SshPort"
      "  IdentityFile `"$cfgDir/izz_immich_ed25519`""
      '  IdentitiesOnly yes'
      "  UserKnownHostsFile `"$KnownPath`""
      '  GlobalKnownHostsFile NUL'
      "  StrictHostKeyChecking $Strict"
      '  HostKeyAlgorithms ssh-ed25519'
      '  ForwardAgent no'
      '  ConnectTimeout 10'
      '  ServerAliveInterval 15'
      '  ServerAliveCountMax 3'
      'Host izz-immich-web'
      "  LocalForward 127.0.0.1:$Panel 127.0.0.1:8686"
      "  LocalForward 127.0.0.1:$Photo 127.0.0.1:2283"
      '  ExitOnForwardFailure yes'
    )
    [IO.File]::WriteAllText($File, (($lines -join "`n") + "`n"), $utf8)
  }
  & $writeConf $conf "$cfgDir/izz-immich.known_hosts" 'yes'

  # 4. First time only: the person compares the server's fingerprint.
  $entry = $h; if ($SshPort -ne 22) { $entry = "[$h]:$SshPort" }
  $seen = $false
  if (Test-Path -LiteralPath $known) { $null = ssh-keygen -F $entry -f $known; $seen = ($LASTEXITCODE -eq 0) }
  if (-not $seen) {
    $probe = Join-Path $dir 'izz-immich.probe'
    Remove-Item -LiteralPath $probe, "$probe.conf" -Force -ErrorAction SilentlyContinue
    & $writeConf "$probe.conf" "$cfgDir/izz-immich.probe" 'accept-new'
    # No authentication here: the only purpose is to receive the host key.
    ssh -n -F "$probe.conf" -o PreferredAuthentications=none -o BatchMode=yes -o LogLevel=QUIET izz-immich true
    Remove-Item -LiteralPath "$probe.conf" -Force
    if (-not (Test-Path -LiteralPath $probe) -or (Get-Item -LiteralPath $probe).Length -eq 0) {
      throw "Không kết nối được tới $h cổng $SshPort. Kiểm tra IP, dây mạng, và OpenSSH trên máy chủ. / Cannot reach the server."
    }
    $fp = ((ssh-keygen -lf $probe | Select-Object -First 1) -split ' ')[1]
    Write-Host ''
    Write-Host 'Kiểm tra xem đây có đúng là máy của bạn không. Trên MÀN HÌNH MÁY CHỦ, gõ lệnh này:'
    Write-Host 'Make sure that this is really your server. On the SCREEN OF THE SERVER, run:'
    Write-Host '    ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub'
    Write-Host 'Dán hoặc gõ TOÀN BỘ chuỗi bắt đầu bằng SHA256: vào đây. Dán cả dòng cũng được. Phân biệt chữ hoa, chữ thường.'
    Write-Host 'Paste or type the WHOLE text that starts with SHA256: here. The whole line is fine too. Upper and lower case matter.'
    $match = $false
    foreach ($try in 1..3) {
      $words = "$(Read-Host 'Vân tay / fingerprint')" -split '\s+'
      # A few characters are not enough: a key with the same ending is made in hours.
      if ($words -ccontains $fp -or $words -ccontains $fp.Substring(7)) { $match = $true; break }
      Write-Host 'Chưa khớp / does not match.'
    }
    if (-not $match) {
      Remove-Item -LiteralPath $probe -Force
      throw "Dấu vân tay KHÔNG khớp. Có thể bạn đang nối nhầm máy, hoặc có máy khác đứng giữa. Chưa làm gì cả. / Fingerprint mismatch. This may be another machine, or one in between. Nothing was done."
    }
    [IO.File]::AppendAllText($known, [IO.File]::ReadAllText($probe), $utf8)
    Remove-Item -LiteralPath $probe -Force
  }

  # 5. Log in with the key; the first time, copy it with the Ubuntu password.
  $keyOnly = '-o','PasswordAuthentication=no','-o','KbdInteractiveAuthentication=no'
  ssh -n -F $conf $keyOnly izz-immich true
  if ($LASTEXITCODE -ne 0) {
    Write-Host "Lần đầu dòng 'Permission denied' ở trên là bình thường. / Normal on the first run."
    $pub = (Get-Content -LiteralPath "$key.pub" -TotalCount 1).Trim()
    if ($pub -cnotmatch '^ssh-ed25519 [A-Za-z0-9+/=]+ izz-immich$') { throw 'Khoá công khai có định dạng lạ / unexpected public key' }
    # No double quotes in here: Windows PowerShell 5.1 damages them when calling programs.
    $add = "umask 077; mkdir -p ~/.ssh && touch ~/.ssh/authorized_keys && { grep -qxF '$pub' ~/.ssh/authorized_keys || { tail -c1 ~/.ssh/authorized_keys | read -r _ || echo >> ~/.ssh/authorized_keys; echo '$pub' >> ~/.ssh/authorized_keys; }; }"
    Write-Host 'Gõ mật khẩu Ubuntu (màn hình không hiện ký tự) / Ubuntu password:'
    ssh -F $conf -o PubkeyAuthentication=no izz-immich $add
    if ($LASTEXITCODE -ne 0) { throw "Chưa đăng nhập được. Kiểm tra tên, mật khẩu. Nếu máy chủ VỪA CÀI LẠI và ssh báo HOST IDENTIFICATION HAS CHANGED, xoá tệp $known rồi chạy lại. / Login failed." }
    ssh -n -F $conf $keyOnly izz-immich true
    if ($LASTEXITCODE -ne 0) { throw 'Đã chép khoá nhưng đăng nhập bằng khoá vẫn lỗi / key login still fails' }
  }
  Write-Host 'OK: đăng nhập bằng khoá / key login works' -ForegroundColor Green

  # 6. Install on the server. Nothing is installed unless the SHA-256 matches.
  $remote = @'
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
'@
  $script = ("WANT='$Sha'`nVER='$Ver'`nURL='$Url'`n" + $remote + "`n").Replace("`r", '')
  $payload = [Convert]::ToBase64String($utf8.GetBytes($script))
  ssh -t -F $conf izz-immich ('f=$(mktemp) && echo ' + $payload + ' | base64 -d > $f && bash $f; r=$?; rm -f $f; exit $r')
  switch ($LASTEXITCODE) {
    0   { }
    20  { throw 'Máy chủ không tải được công cụ. Kiểm tra Internet của máy chủ. CHƯA cài gì. / Download failed.' }
    21  { throw 'Tệp tải về SAI mã SHA-256. CHƯA cài gì. Đừng chạy lại cho tới khi hỏi người hỗ trợ. / Checksum mismatch.' }
    22  { throw 'Không cài được tệp vào máy chủ (sai mật khẩu sudo?). / Install failed.' }
    23  { throw "Cài trang điều khiển thất bại, xem thông báo ở trên. Vẫn dùng được menu: ssh -t -F `"$conf`" izz-immich sudo izz-immich" }
    24  { throw 'Trang điều khiển trên máy chủ không trả lời. / The web page on the server does not answer.' }
    255 { throw 'Mất kết nối SSH. Dán lại khối này. / SSH connection lost.' }
    default { throw "Bước cài trên máy chủ lỗi, mã $LASTEXITCODE / server step failed" }
  }

  # 7. Tunnel and browser. Reconnects by itself after a network drop.
  foreach ($port in $Panel, $Photo) {
    try { $l = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, $port); $l.Start(); $l.Stop() }
    catch { throw "Cổng $port trên máy này đang bận. Đóng cửa sổ kết nối cũ rồi dán lại. / Local port busy." }
  }
  $page = "http://127.0.0.1:$Panel/"
  $answers = {
    try {
      $req = [System.Net.WebRequest]::Create($page); $req.Proxy = $null; $req.Timeout = 2000
      $req.GetResponse().Close(); $true
    } catch {
      $e = $_.Exception; while ($e.InnerException) { $e = $e.InnerException }
      [bool]($e -is [System.Net.WebException] -and $e.Response)
    }
  }
  $p = $null; $opened = $false; $delay = 2
  try {
    while ($true) {
      $p = Start-Process ssh -NoNewWindow -PassThru -ArgumentList '-n', '-N', '-F', "`"$conf`"", 'izz-immich-web'
      $up = $false
      foreach ($i in 1..45) {
        if ($p.HasExited) { break }
        if (& $answers) { $up = $true; break }
        Start-Sleep -Seconds 1
      }
      if ($up) {
        $delay = 2
        if (-not $opened) {
          $opened = $true
          Write-Host "Đã kết nối / connected: $page   (Immich: http://127.0.0.1:$Photo/)" -ForegroundColor Green
          Write-Host 'Giữ cửa sổ này mở. Ctrl+C để ngắt; việc trên máy chủ vẫn chạy. / Keep this window open.'
          Write-Host "Nếu trang hỏi mã ghép mới / for a new pairing code: ssh -t -F `"$conf`" izz-immich sudo izz-immich web pair"
          if ($env:IZZ_BROWSER) { & $env:IZZ_BROWSER $page } else { Start-Process $page }
        } else { Write-Host 'Đã kết nối lại / reconnected' -ForegroundColor Green }
        while (-not $p.HasExited) { Start-Sleep -Seconds 1 }
      } else {
        if (-not $opened) { throw 'Không mở được đường hầm tới trang điều khiển / tunnel failed' }
        if (-not $p.HasExited) { $p.Kill() }
      }
      Write-Host "Mất kết nối. Thử lại sau $delay giây. / Connection lost, retrying."
      Start-Sleep -Seconds $delay
      $delay = [Math]::Min($delay * 2, 30)
    }
  } finally {
    if ($p -and -not $p.HasExited) { $p.Kill() }
  }
}
