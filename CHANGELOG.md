# Changelog / Lịch sử thay đổi

## v4.1.0

### Tiếng Việt

**Bản thử nghiệm.**

**Mới**
- Nâng Immich v3 lên v4 bằng nút trên trang Cập nhật hoặc trong menu, không cần bật gì thêm. Cần đang chạy từ v3.4.3. Công cụ sao lưu, khôi phục thử bản sao lưu đó, rồi mới nâng và đếm lại ảnh, người dùng, album. Nâng xong không quay về v3 được, trừ khi khôi phục bản sao lưu. Mọi điện thoại cần ứng dụng Immich từ v3. Cài mới vẫn là Immich v3. Nâng PostgreSQL lên 19 vẫn là mục riêng trong menu, không bắt buộc.
- Nút cài bản cập nhật Ubuntu, Docker và Tailscale. Cần PIN. Tệp cấu hình bạn đã sửa được giữ nguyên, không gỡ gói nào, không tự khởi động lại máy. Lệnh để tự chạy vẫn còn, gập ở dưới nút.
- Trang tổng quan mới: biểu đồ chỗ trống và CPU trong 24 giờ, 7 hoặc 30 ngày, dự đoán còn đủ chỗ bao lâu, đồng hồ CPU, RAM, nhiệt độ, 30 đêm sao lưu. Thanh chuyển trang luôn ở dưới cùng.
- Hình máy chủ nắp phẳng, ổ sao lưu đặt ngay trên máy.

**Sửa lỗi**
- Máy có nhiều địa chỉ IP: dòng lệnh `ssh` in ra dùng đúng địa chỉ bạn đang kết nối. Trước đây công cụ lấy địa chỉ đầu tiên của máy, có thể là card mạng khác. Khi không chắc, các địa chỉ còn lại cũng được liệt kê.
- Biểu đồ dung lượng ghi sai số ngày khi có nhiều số đo.

Từ v4.0.x: tải `release/v4.1.0/izz-immich.sh`, rồi chạy `sudo bash izz-immich.sh web install`.

### English

**Experimental.**

**New**
- Upgrade Immich v3 to v4 with a button on the Updates page or in the menu, with nothing to switch on first. v3.4.3 or later must be running. The tool makes a backup, test-restores that backup, then upgrades and counts photos, users and albums again. There is no way back to v3 except restoring the backup. Every phone needs the Immich app v3 or later. A new installation still gets Immich v3. Moving PostgreSQL to 19 stays a separate, optional menu item.
- Buttons that install updates for Ubuntu, Docker and Tailscale. They need the PIN. Configuration files you edited are kept, no package is removed, and the machine is never restarted by itself. The commands to do it yourself are folded below the button.
- A new overview: a curve of free space or CPU over 24 hours, 7 or 30 days, a forecast of how long the space lasts, dials for CPU, RAM and temperature, and the last 30 nights of backups. The pages are always in the bar at the bottom.
- The server in the picture has a flat lid, and the backup disk stands on top of it.

**Fixed**
- On a machine with several IP addresses, the printed `ssh` line uses the address you are connected to. It used to take the first address of the machine, which can belong to another network card. When it cannot be sure, the other addresses are listed too.
- The free space chart showed a wrong number of days when there were many measurements.

Coming from v4.0.x: download `release/v4.1.0/izz-immich.sh`, then run `sudo bash izz-immich.sh web install`.

## v4.0.1

### Tiếng Việt

**Bản thử nghiệm**, như v4.0.0.

**Thay đổi trên trang điều khiển**
- Đèn trên ảnh máy chủ theo quy ước quen thuộc: xanh lá là ổn hoặc chưa thấy lỗi, vàng là nên xem, đỏ là lỗi, tắt là không có ổ hoặc trang không đo được máy.
- Số đèn sáng bằng số ổ lắp trong máy (không tính ổ sao lưu), nhiều nhất bốn. Khay đầu là ổ chính, đèn của nó báo cả dung lượng và database. Có hơn bốn ổ thì đèn cuối báo tình trạng xấu nhất của các ổ còn lại.
- Mỗi khay đổi màu theo sức khoẻ của chính ổ trong khay đó. Công cụ đọc SMART của từng ổ mỗi giờ, không đánh thức ổ đang ngủ. Bấm mục Ổ đĩa để xem từng ổ. Ổ không cho đọc SMART thì đèn vẫn xanh và trang ghi "chưa đo được".
- Cảnh báo mới khi ổ sắp hỏng, xuống cấp hoặc quá nóng, cho cả ổ trong máy và ổ sao lưu. Có gửi qua Telegram và ntfy nếu đã bật.
- `web install` cài thêm gói `smartmontools` của Ubuntu (khoảng 2 MB) và tắt dịch vụ chạy nền của gói này.
- Ổ sao lưu có đèn riêng. Sao lưu hỏng không làm đổi màu đèn của máy chủ.
- Khay ổ không còn bị kéo ra khi có lỗi, và không còn sợi dây giữa máy chủ và ổ sao lưu.

Cách cài, sao lưu và khôi phục không đổi. Đang dùng v4.0.0: tải `release/v4.0.1/izz-immich.sh`, rồi chạy `sudo bash izz-immich.sh web install` để trang điều khiển được thay.

### English

**Experimental**, like v4.0.0.

**Changed in the control panel**
- The lights on the picture of the server follow the usual code: green is fine or nothing bad reported, amber needs a look, red is broken, dark means no disk or that the page could not check the server.
- As many lights are lit as there are disks inside the server (not counting the backup disk), four at most. The first bay is the main disk; its light also covers space and the database. With more than four disks the last light shows the worst of the rest.
- Every bay takes the colour of the health of its own disk. The tool reads the SMART data of each disk once an hour and never wakes a sleeping disk. Open Disks to see each one. A disk that gives no SMART data keeps a green light, and the page says "not known".
- New warnings when a disk is failing, shows wear or is too hot, for the disks inside and for the backup disk. They also go to Telegram and ntfy when those are on.
- `web install` also installs the Ubuntu package `smartmontools` (about 2 MB) and switches off its background service.
- The backup disk has its own lights. A failed backup does not change the lights of the server.
- A bay no longer slides out when something is wrong, and there is no cable between the server and the backup disk.

Installing, backup and restore are unchanged. Coming from v4.0.0: download `release/v4.0.1/izz-immich.sh`, then run `sudo bash izz-immich.sh web install` to replace the control panel.

## v4.0.0

### Tiếng Việt

**Bản thử nghiệm.** Đã qua các bài thử tự động, gồm cả Immich thật trên máy của GitHub. Chưa thử: khởi động lại cả máy chủ tại nhà, bot Telegram thật, mở trang qua Tailscale, điện thoại thật.

**Mới**
- Trang điều khiển trên trình duyệt: `sudo izz-immich web install`. Ghép thiết bị bằng mã dùng một lần, mã PIN 6 số đặt trong terminal, `web off` và `web on`, mở qua Tailscale.
- Khối lệnh kết nối và chép ảnh cho Windows, macOS (thư mục `client/`), kèm tắt đăng nhập SSH bằng mật khẩu có tự quay lui.
- Nút sửa lỗi trên trang, có xem trước thay đổi và đo lại sau khi làm.
- Cài Immich, cập nhật Immich và thiết lập sao lưu làm được trên trang.
- Sao lưu 2.0: giữ bản cũ của tệp bị thay đổi, dừng dọn khi thấy bất thường, kiểm mã băm, khôi phục thử hằng tháng, chép ra ổ rút khỏi máy.
- Bot Telegram: báo khi có vấn đề và trả lời khi hỏi tình trạng, sao lưu, ổ đĩa, bản cập nhật. Chỉ xem, tiếng Việt và tiếng Anh, ghép từng người bằng mã dùng một lần: `sudo izz-immich telegram setup`.
- Cảnh báo ra điện thoại qua ntfy. Mặc định tắt, thiết lập trong menu hoặc bằng lệnh.
- Menu terminal có thêm: trang điều khiển, cảnh báo, kiểm tra dấu hiệu bất thường và lưu mốc so sánh, cập nhật công cụ, kiểm tra bản sao lưu, khôi phục thử, chép bản rút khỏi máy. Màn hình chính báo tệp hỏng, khôi phục thử không đạt và thay đổi bất thường.
- Ngôn ngữ ban đầu theo ngôn ngữ của người dùng. Khi chọn tiếng Anh thì công cụ và khối lệnh kết nối không còn lẫn tiếng Việt.
- Kiểm tra dấu hiệu bất thường và bản vá còn chờ. Không thấy gì không có nghĩa là máy sạch.
- Báo phần ổ LVM còn bỏ trống.
- Driver card đồ hoạ hay Tailscale bị treo không còn làm treo menu.
- Nâng lên Immich v4 ở mức thử nghiệm, mặc định tắt (`sudo IZZ_ENABLE_V4=1 izz-immich`).

**Bảo mật**
- Ổ dữ liệu, ổ sao lưu và ổ nguồn được gắn với `nosuid,nodev`.
- Trang chỉ nghe trong máy chủ, chạy bằng người dùng riêng không có quyền quản trị. Thiết bị ký mỗi phiên bằng khoá không xuất ra được.
- Việc khó quay lại và gỡ thiết bị khác cần PIN.

**Cần biết khi nâng từ v3.x**
- Mở menu của bản mới một lần (`sudo izz-immich`, hoặc `sudo bash izz-immich.sh` nếu chưa cài trang) để tác vụ sao lưu được thay bằng bản mới.
- Tệp `izz-immich.sh` cài đặt nằm trong thư mục `release/v4.0.0/`. Tệp ở gốc kho mã giờ chỉ là mã nguồn.

**Chưa có:** tự cập nhật (chưa có khoá ký), bật cảnh báo từ trang.

### English

**Experimental.** It passed the automated tests, including real Immich servers on GitHub's machines. Not yet tried: a full reboot of a home server, a real Telegram bot, the page through Tailscale, real phones.

**New**
- A control panel in the browser: `sudo izz-immich web install`. Devices pair with a one-time code, a 6-digit PIN set in the terminal, `web off` and `web on`, access through Tailscale.
- Blocks for Windows and macOS to connect and copy photos (`client/`), and to turn SSH password login off with an automatic rollback.
- Fix buttons on the page, showing the changes first and measuring afterwards.
- Installing Immich, updating it and setting up backup can be done from the page.
- Backup 2.0: old copies of changed files are kept, cleanup stops on unusual changes, hash checks, a monthly restore test, a copy to an unplugged disk.
- A Telegram bot: tells you about problems and answers questions about status, backups, disk space and updates. It only looks, speaks English and Vietnamese, and each person is paired with a one-time code: `sudo izz-immich telegram setup`.
- Phone alerts through ntfy. Off by default, set up in the menu or by command.
- New in the terminal menu: control panel, alerts, check for unusual signs with a saved baseline, tool update, backup check, restore test, offline copy. The main screen shows damaged files, a failed restore test and unusual changes.
- The first language follows the one of the user. In English, the tool and the connect blocks no longer mix in Vietnamese.
- A check for unusual signs and waiting updates. Finding nothing does not mean the machine is clean.
- Unused LVM space is reported.
- A graphics driver or Tailscale that hangs no longer freezes the menu.
- Experimental upgrade to Immich v4, off by default (`sudo IZZ_ENABLE_V4=1 izz-immich`).

**Security**
- Data, backup and source disks are mounted `nosuid,nodev`.
- The page listens on the server only and runs as its own user without administrator rights. A device signs every session with a key that cannot be exported.
- Hard-to-undo actions and removing another device need the PIN.

**Coming from v3.x**
- Open the new menu once (`sudo izz-immich`, or `sudo bash izz-immich.sh` without the control panel) so that the backup job is replaced.
- Install with the file in `release/v4.0.0/`. The file in the repository root is now source code only.

**Not yet:** self-update (no signing key), turning alerts on from the page.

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
