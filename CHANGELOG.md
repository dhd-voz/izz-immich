# Changelog / Lịch sử thay đổi

## v3.4.1

### Tiếng Việt

**Nên cập nhật ngay nếu bạn đang dùng v3.4.0.** Bản này chỉ sửa lỗi và vá bảo mật.

**Sửa lỗi**
- Cài đặt "Tuỳ chỉnh" không còn làm công cụ tự thoát sau khi nhập thư mục.
- Nhập tay phiên bản khi cập nhật Immich đã hoạt động.
- Bảng trạng thái không còn báo "Mọi thứ đang hoạt động tốt" khi Docker hoặc Immich đã dừng. Đèn ổ đĩa đổi theo dung lượng thật.
- Sao lưu lại bằng tay thành công thì báo lỗi cũ biến mất. Bộ sao lưu tốt không còn bị ẩn sau nhiều lần hỏng.
- Bảng trạng thái hiện được trên cửa sổ nhỏ 80×24. Đường dẫn có dấu cách được theo dõi đúng.
- Chế độ đơn giản có thêm Cài đặt, Sửa lỗi, Cập nhật và thiết lập sao lưu.

**Bảo vệ dữ liệu**
- Chỉ cập nhật trong thế hệ Immich v3. Immich v4 đổi database và không quay lại được, nên tạm thời bị chặn cho tới khi được thử xong.
- Cảnh báo khi Immich cũ hơn v3.4.3, bản vá một lỗi nghiêm trọng cho phép chạy mã qua tệp tải lên.
- Khôi phục bị ngắt giữa chừng được nhận ra, và Sửa lỗi đưa bạn về database cũ. Không xoá gì.
- Khôi phục từ chối chạy trong phiên SSH thường, vì rớt mạng sẽ làm database bị nạp dở. Hãy dùng `tmux`.
- Khôi phục về bản cũ sau một lần cập nhật lỗi không còn bị Sửa lỗi nâng cấp lại.
- Không khởi động database khi ổ dữ liệu chưa gắn, thư mục database thiếu hoặc trống, hoặc khôi phục còn dở. Kiểm tra này chạy cả trước khi bật Docker.
- Khôi phục dở nhận đúng database cũ, in lệnh thủ công an toàn và có thêm lựa chọn giữ database hiện tại.
- Chọn ổ đã có sẵn bộ sao lưu (ví dụ sau khi cài lại máy): các bộ cũ được giữ nguyên, không bị tự xoá.
- Sao lưu hằng đêm bỏ qua khi khôi phục còn dở.
- **Lỗi mất dữ liệu có từ v3.4.0:** khi ổ ảnh không gắn được, sao lưu hằng đêm có thể chụp một database trống, vẫn báo thành công, rồi dần xoá các bộ sao lưu thật. Nay tác vụ dừng, báo lỗi và không xoá bộ nào. Hãy mở công cụ một lần sau khi cập nhật để tác vụ mới có hiệu lực.
- Cài mới khi ổ sao lưu đã có bản cũ: công cụ nhắc khôi phục trước và giữ nguyên các bản cũ.
- Docker bị tắt thì được bật lại, chỉ cài lại khi gói thật sự hỏng. Khoá ký của kho Docker được kiểm trước khi gỡ bất cứ thứ gì.
- Chế độ chỉ-Tailscale tự hoàn tác nếu bạn không xác nhận, kể cả khi máy khởi động lại giữa chừng.

**Bảo mật**
- Tạo lối tắt và báo cáo không còn ghi bằng quyền root vào thư mục người dùng. Trước đây có thể bị lợi dụng để ghi đè tệp hệ thống.
- API key đã lưu không còn lộ qua danh sách tiến trình.
- Báo cáo che thêm email, tên máy, địa chỉ IP và mật khẩu dạng JSON.
- `SHA256SUMS` có lại dòng của `izz-immich.sh`.

**Chưa có trong bản này:** hỗ trợ Immich v4, chữ ký số cho bản phát hành, sao lưu giữ nhiều phiên bản của ảnh.

### English

**Update now if you use v3.4.0.** This release only fixes bugs and security issues.

**Fixes**
- "Custom" setup no longer quits the tool after you type a folder.
- Typing an exact version in Update Immich works.
- The dashboard no longer says "Everything looks healthy" when Docker or Immich is stopped. The disk light follows the real free space.
- A successful manual backup clears an older failure. Good backup sets are no longer hidden behind many failed ones.
- The dashboard is readable in an 80×24 window. Paths containing spaces are monitored.
- Simple mode gains Setup, Repair, Update and backup setup.

**Data protection**
- Updates stay within Immich v3. Immich v4 changes the database with no way back and is blocked until it has been tested.
- A warning appears below Immich v3.4.3, which fixes a critical flaw allowing code execution through an uploaded file.
- An interrupted restore is recognised, and Repair returns you to the old database. Nothing is deleted.
- Restore refuses to run in a plain SSH session, where a dropped connection would leave the database half-loaded. Use `tmux`.
- After restoring an older version, Repair no longer upgrades the database again.
- The database is not started when the data disk is not mounted, the database folder is missing or empty, or a restore is unfinished. This is checked before Docker is started too.
- An unfinished restore finds the right old database, prints safe manual commands, and offers to keep the current database.
- Choosing a disk that already holds backups (for example after a reinstall) keeps the old sets; they are never deleted automatically.
- The nightly backup is skipped while a restore is unfinished.
- **Data-loss bug since v3.4.0:** when the photo disk was not mounted, the nightly backup could save an empty database, still report success, and slowly delete the real backup sets. The job now stops, reports an error and deletes nothing. Open the tool once after updating so that the new job takes effect.
- A new installation with old backups on the backup disk: the tool suggests restoring first and keeps the old sets.
- A stopped Docker is started again and reinstalled only when its packages are damaged. The Docker signing key is checked before anything is removed.
- Tailscale-only mode undoes itself if you do not confirm it, even after a reboot.

**Security**
- Shortcuts and reports are no longer written into user folders as root, which could be abused to overwrite system files.
- A saved API key is no longer visible in the process list.
- Reports also hide e-mail addresses, host names, IP addresses and JSON passwords.
- `SHA256SUMS` lists `izz-immich.sh` again.

**Not in this release:** Immich v4 support, signed releases, versioned photo backups.
