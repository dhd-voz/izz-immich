# Trang phát hành izz-immich

Trang https://izz-immich.dhd-690.workers.dev/ và Worker trả script của đúng một thẻ phiên bản.

| Tệp | Việc |
|---|---|
| `release.json` | Nơi duy nhất ghi phiên bản, ngày, commit, mã băm và mục "Có gì mới" |
| `public/` | Mẫu trang (`{{version}}`, `{{sha256}}`...), CSS, JS, phông |
| `build.mjs` | Ghim thẻ, build ra `dist/`, kiểm lại sau khi đăng |
| `worker.js` | `/install`, `/izz-immich.sh`, `/SHA256SUMS`, liên kết cũ, tiêu đề bảo mật |
| `serve.mjs` | Xem thử trên máy, không cần Cloudflare |

Script và `SHA256SUMS` lấy từ commit của thẻ, không lấy từ thư mục đang sửa. Worker băm lại script ở mỗi lượt tải; lệch thì trả lỗi 503.

## Xem thử

```bash
node site/build.mjs --preview   # chưa cần thẻ; trang hiện dải "Bản xem trước"
node site/serve.mjs             # http://127.0.0.1:8787
node --test tests/site.test.mjs
```

Ảnh lấy từ `web/ui/img/` (`base`, `disk`, `copy`). Ở thư mục khác thì đặt biến `IZZ_IMG_DIR`.

## Đăng bản mới

1. Tạo thẻ `vX.Y.Z` và đẩy lên GitHub. `SHA256SUMS` trong thẻ phải có đúng mã băm của `izz-immich.sh`.
2. `node site/build.mjs pin vX.Y.Z`
3. Sửa `whats_new` trong `release.json`: nội dung và `version`.
4. `node site/build.mjs`. Lệnh này dừng nếu thẻ, commit, mã băm hoặc `whats_new` không khớp.
5. Commit `release.json`.
6. Lần đăng đầu tiên: mở Cloudflare, xem Worker `izz-immich` đang có biến, liên kết dữ liệu hay tên miền nào, và ghi lại mã phiên bản đang chạy để quay lui.
7. Trong thư mục `site/`: `npx wrangler deploy`. Chọn đúng tài khoản chứa `dhd-690.workers.dev`. Wrangler tự chạy lại bước 4. Không đăng `dist/` build bằng `--preview`.
8. `node site/build.mjs verify https://izz-immich.dhd-690.workers.dev`. Cả ba dòng (hai đường tải và GitHub) phải là `OK` rồi mới thông báo.

## Quay lui

- Nhanh nhất: Cloudflare > Workers & Pages > `izz-immich` > Deployments > chọn bản trước > Rollback. Hoặc `npx wrangler rollback <mã phiên bản>` trong `site/`.
- Sau đó đưa `release.json` về commit tương ứng, chạy lại bước 4 và bước 8.
- Bản v3.3.6 và cũ hơn không ghim được bằng `pin` nếu `SHA256SUMS` thiếu dòng của script; hãy dùng Rollback.

## Riêng tư

Không cookie, không mã theo dõi, không ghi nhật ký lượt truy cập (`observability` tắt). Cloudflare vẫn có số liệu tổng hợp của riêng họ.
