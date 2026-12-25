& {
  # Copy a photo folder to the server inbox, then compare every file by SHA-256.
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
  $src = "$(Read-Host (T 'Kéo thả thư mục ảnh vào đây rồi Enter' 'Drag the photo folder here, then press Enter'))".Trim().Trim('"', "'")
  if (-not $src -or -not (Test-Path -LiteralPath $src -PathType Container)) { throw (T "Không thấy thư mục: $src" "Folder not found: $src") }
  $src = (Get-Item -LiteralPath $src).FullName.TrimEnd('\', '/')
  $sha = [System.Security.Cryptography.SHA256]::Create()
  $tag = -join ($sha.ComputeHash($utf8.GetBytes($src))[0..5] | ForEach-Object { $_.ToString('x2') })
  Write-Host (T 'Đang đọc ảnh trên máy này...' 'Reading the photos on this computer...')
  $files = @(Get-ChildItem -LiteralPath $src -Recurse -File -Force)
  if ($files.Count -eq 0) { throw (T 'Thư mục không có tệp' 'The folder has no files') }
  # .NET, not Get-FileHash: Windows PowerShell loses that command when started from PowerShell 7.
  $local = @($files | ForEach-Object {
    $stream = [IO.File]::OpenRead($_.FullName)
    try { [BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-', '').ToLower() } finally { $stream.Dispose() }
  })
  $size = ($files | Measure-Object Length -Sum).Sum
  $prefix = "TAG='$tag'`n"
  $free = ssh -n -F $conf izz-immich (& $command $prefix 'bash $f space')
  if ($LASTEXITCODE -ne 0 -or "$free".Trim() -notmatch '^[0-9]+$') { throw (T 'Không đo được chỗ trống trên máy chủ' 'Could not measure the free space on the server') }
  $freeBytes = [int64]"$free".Trim() * 1024
  if ($freeBytes -lt 2 * $size + 10GB) { throw (T "Máy chủ còn $([math]::Round($freeBytes / 1GB)) GB, cần gấp đôi dung lượng ảnh + 10 GB." "Not enough space: the server has $([math]::Round($freeBytes / 1GB)) GB free. Twice the size of the photos + 10 GB is needed.") }
  $dest = "izz-inbox/$tag/"
  scp -F $conf -r $src "izz-immich:$dest"
  if ($LASTEXITCODE -ne 0) { throw (T 'Chép bị gián đoạn. Dán lại để chép lại.' 'The copy was interrupted. Paste this again to start over.') }
  Write-Host (T 'Đang đối chiếu trên máy chủ...' 'Verifying on the server...')
  $remoteList = @(ssh -n -F $conf izz-immich (& $command $prefix 'bash $f hashes'))
  if ($LASTEXITCODE -ne 0) { throw (T 'Không kiểm được trên máy chủ. CHƯA coi là đã chép xong.' 'Could not verify on the server. Do NOT treat the photos as copied.') }
  $have = @{}
  foreach ($line in $remoteList) { $k = "$line".Trim(); $have[$k] = 1 + $have[$k] }
  $missing = 0
  for ($i = 0; $i -lt $local.Count; $i++) {
    $k = $local[$i]
    if ($have[$k] -gt 0) { $have[$k]-- } else { $missing++; Write-Host (T "  thiếu hoặc sai: $($files[$i].FullName)" "  missing or wrong: $($files[$i].FullName)") }
  }
  if ($missing -gt 0) { throw (T "KHÔNG khớp: $missing / $($files.Count) tệp. Dán lại để chép lại." "Mismatch: $missing of $($files.Count) files are missing or wrong on the server. Paste this again.") }
  Write-Host (T "OK: $($files.Count) tệp đã đối chiếu SHA-256, nằm ở ~/$dest trên máy chủ." "OK: $($files.Count) files verified by SHA-256, now in ~/$dest on the server.") -ForegroundColor Green
  Write-Host (T 'Tiếp theo: trong izz-immich chọn Nhập một thư mục. Ảnh gốc trên máy này không bị đổi.' 'Next: in izz-immich, choose Import a folder. The originals on this computer are not changed.')
}
