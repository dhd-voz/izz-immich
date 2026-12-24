& {
  # Copy a photo folder to the server inbox, then compare every file by SHA-256.
  # Needs: the connect block has worked once on this computer.
  $ErrorActionPreference = 'Stop'
  $PSNativeCommandUseErrorActionPreference = $false
  if ($env:IZZ_SSH_DIR) { $dir = $env:IZZ_SSH_DIR } else { $dir = Join-Path $HOME '.ssh' }
  $conf = Join-Path $dir 'izz-immich.conf'
  if (-not (Test-Path -LiteralPath $conf)) { throw "Chưa có $conf. Chạy khối kết nối trước. / Run the connect block first." }
  $utf8 = New-Object System.Text.UTF8Encoding($false)
  $remote = @'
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
'@
  # Sends the server script as base64: no quoting can damage it on the way.
  $command = {
    param($Prefix, $Call)
    $text = ($Prefix + $remote + "`n").Replace("`r", '')
    $payload = [Convert]::ToBase64String($utf8.GetBytes($text))
    'f=$(mktemp) && echo ' + $payload + ' | base64 -d > $f && ' + $Call + '; r=$?; rm -f $f; exit $r'
  }
  $src = "$(Read-Host 'Kéo thả thư mục ảnh vào đây rồi Enter / drag the photo folder here')".Trim().Trim('"', "'")
  if (-not $src -or -not (Test-Path -LiteralPath $src -PathType Container)) { throw "Không thấy thư mục / folder not found: $src" }
  $src = (Get-Item -LiteralPath $src).FullName.TrimEnd('\', '/')
  $sha = [System.Security.Cryptography.SHA256]::Create()
  $tag = -join ($sha.ComputeHash($utf8.GetBytes($src))[0..5] | ForEach-Object { $_.ToString('x2') })
  Write-Host 'Đang đọc ảnh trên máy này... / Reading local files...'
  $files = @(Get-ChildItem -LiteralPath $src -Recurse -File -Force)
  if ($files.Count -eq 0) { throw 'Thư mục không có tệp / empty folder' }
  # .NET, not Get-FileHash: Windows PowerShell loses that command when started from PowerShell 7.
  $local = @($files | ForEach-Object {
    $stream = [IO.File]::OpenRead($_.FullName)
    try { [BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-', '').ToLower() } finally { $stream.Dispose() }
  })
  $size = ($files | Measure-Object Length -Sum).Sum
  $prefix = "TAG='$tag'`n"
  $free = ssh -n -F $conf izz-immich (& $command $prefix 'bash $f space')
  if ($LASTEXITCODE -ne 0 -or "$free".Trim() -notmatch '^[0-9]+$') { throw 'Không đo được chỗ trống trên máy chủ / free space unknown' }
  $freeBytes = [int64]"$free".Trim() * 1024
  if ($freeBytes -lt 2 * $size + 10GB) { throw "Máy chủ còn $([math]::Round($freeBytes / 1GB)) GB, cần gấp đôi dung lượng ảnh + 10 GB. / Not enough space." }
  $dest = "izz-inbox/$tag/"
  scp -F $conf -r $src "izz-immich:$dest"
  if ($LASTEXITCODE -ne 0) { throw 'Chép bị gián đoạn. Dán lại để chép lại. / Interrupted, run again.' }
  Write-Host 'Đang đối chiếu trên máy chủ... / Verifying...'
  $remoteList = @(ssh -n -F $conf izz-immich (& $command $prefix 'bash $f hashes'))
  if ($LASTEXITCODE -ne 0) { throw 'Không kiểm được trên máy chủ. CHƯA coi là đã chép xong. / Not verified.' }
  $have = @{}
  foreach ($line in $remoteList) { $k = "$line".Trim(); $have[$k] = 1 + $have[$k] }
  $missing = 0
  for ($i = 0; $i -lt $local.Count; $i++) {
    $k = $local[$i]
    if ($have[$k] -gt 0) { $have[$k]-- } else { $missing++; Write-Host "  thiếu hoặc sai / missing: $($files[$i].FullName)" }
  }
  if ($missing -gt 0) { throw "KHÔNG khớp: $missing / $($files.Count) tệp. Dán lại để chép lại. / Mismatch." }
  Write-Host "OK: $($files.Count) tệp đã đối chiếu SHA-256, nằm ở ~/$dest trên máy chủ." -ForegroundColor Green
  Write-Host 'Tiếp theo: trong izz-immich chọn Nhập một thư mục. Ảnh gốc trên máy này không bị đổi.'
}
