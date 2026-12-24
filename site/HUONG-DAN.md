# Đăng trang izz-immich v{{version}}

Cần Node.js 22 trở lên. Giải nén tệp zip vào thư mục Tải xuống (Downloads).

Khi chạy, trình duyệt mở trang Cloudflare: đăng nhập, bấm **Allow**. Máy hỏi chọn tài khoản thì chọn tài khoản đang có `izz-immich`. Nếu có cảnh báo rằng Worker từng được sửa trên trang Cloudflare, hãy trả lời **n** và xem phần Settings của Worker trước.

Dòng cuối phải là **DUNG**. Nếu là **SAI**, chờ một phút rồi kiểm lại; vẫn sai thì quay lui.

## Windows PowerShell

Chưa có Node.js: chạy `winget install OpenJS.NodeJS.LTS`, rồi mở lại PowerShell. Dán cả khối dưới đây, nhấn Enter.

```powershell
& {
  $ErrorActionPreference = 'Stop'
  Set-Location (Split-Path (Get-ChildItem "$HOME\Downloads\site-v{{version}}" -Recurse -Filter wrangler.jsonc | Select-Object -First 1).FullName)
  npx.cmd --yes wrangler@4 login; if ($LASTEXITCODE) { 'DUNG LAI: chua dang nhap duoc'; return }
  npx.cmd --yes wrangler@4 deploy; if ($LASTEXITCODE) { 'DUNG LAI: chua dang duoc'; return }
  curl.exe -fsS -o kiem-tra.sh https://izz-immich.dhd-690.workers.dev/install; if ($LASTEXITCODE) { 'SAI: khong tai duoc'; return }
  if ((Get-FileHash kiem-tra.sh -Algorithm SHA256).Hash -eq '{{sha256}}') { 'DUNG' } else { 'SAI' }
}
```

## Ubuntu

Chưa có Node.js: chạy `sudo snap install node --classic --channel=22/stable`. Dán cả khối dưới đây, nhấn Enter.

```bash
( cd ~/Downloads/site-v{{version}} &&
  npx --yes wrangler@4 login &&
  npx --yes wrangler@4 deploy &&
  curl -fsS -o kiem-tra.sh https://izz-immich.dhd-690.workers.dev/install &&
  echo "{{sha256}}  kiem-tra.sh" | sha256sum -c - && echo DUNG || echo SAI )
```

## Quay lui

Vào dash.cloudflare.com > **Workers & Pages** > **izz-immich** > **Deployments**. Ở bản trước đó, bấm dấu ba chấm > **Rollback**. Không cần dòng lệnh, dùng được cả trên điện thoại.
