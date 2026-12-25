# izz-immich

**Công cụ quản lý máy chủ ảnh Immich tại nhà, v4.1.0**

[English](README.md) | [Tiếng Việt](README.vi.md)  
[Lịch sử thay đổi](CHANGELOG.md) | [Technical Specification](TECHNICAL-SPECIFICATION.md) | [Đặc tả kỹ thuật](TECHNICAL-SPECIFICATION.vi.md)

`izz-immich` giúp bạn cài, sao lưu, cập nhật và sửa máy chủ ảnh Immich. Có hai cách dùng, chung một công cụ:

- **Trang điều khiển** mở bằng trình duyệt, cho việc hằng ngày.
- **Menu trong terminal** (`sudo izz-immich`), cho mọi việc, kể cả khôi phục.

Công cụ chạy bằng quyền root và có thể làm mất dữ liệu nếu dùng sai. Hãy có bản sao lưu trước khi làm việc lớn.

> **v4.1.0 là bản thử nghiệm.** Đã qua các bài thử tự động, gồm cả Immich thật trên máy của GitHub, và tác giả đã dùng đủ tính năng trên một máy chủ thật ở nhà: khởi động lại máy, bot Telegram, mở trang qua Tailscale, điện thoại. Đó mới là một máy, phần cứng của bạn có thể khác. Nên thử trên máy phụ trước, hoặc dùng [v3.4.1](https://github.com/dhd-voz/izz-immich/tree/404fd3f575fcba7daf89e8e6de704c76e433f3f9) chỉ có menu trong terminal.

## Cần có

- Ubuntu 24.04 LTS và quyền `sudo`.
- Internet để tải Docker, Immich và các gói cần thiết.
- Trang điều khiển cần Python 3.12 trở lên (Ubuntu 24.04 có sẵn) và trình duyệt có WebCrypto.
- Nên có một ổ riêng để sao lưu.

Trên hệ khác vẫn dùng `apt`, công cụ chạy ở chế độ an toàn: không cài hay gỡ gói, không đụng driver.

## Cài đặt

Tải bản phát hành, kiểm tệp, rồi cài trang điều khiển:

```bash
curl -fsSLO https://raw.githubusercontent.com/dhd-voz/izz-immich/main/release/v4.1.0/izz-immich.sh
curl -fsSLO https://raw.githubusercontent.com/dhd-voz/izz-immich/main/release/v4.1.0/SHA256SUMS
sha256sum --ignore-missing -c SHA256SUMS
sudo bash izz-immich.sh web install
```

Dòng thứ ba phải in `izz-immich.sh: OK`. Bước này phát hiện tệp tải hỏng hay thiếu. Nó không cứu được bạn nếu chính kho mã bị chiếm.

Lệnh cuối sẽ lần lượt:

1. Hỏi ngôn ngữ (gợi ý sẵn theo ngôn ngữ của máy bạn) và yêu cầu đồng ý điều khoản.
2. Kiểm tra máy có dấu hiệu bất thường không. Thường bạn sẽ được hỏi xem lại, gõ `cai` để cài tiếp (xem mục "Kiểm tra dấu hiệu bất thường").
3. Chép công cụ vào `/usr/local/bin/izz-immich` và bật trang. Từ đây bạn gõ `sudo izz-immich`.
4. Hỏi mã PIN 6 số.
5. In mã ghép thiết bị và dòng lệnh `ssh` để mở trang.

Chỉ muốn dùng menu thì chạy `sudo bash izz-immich.sh`. Khi chưa cài trang điều khiển, chỗ nào dưới đây ghi `sudo izz-immich` thì bạn chạy `sudo bash izz-immich.sh`.

Lưu ý: tệp `izz-immich.sh` ở gốc kho mã là mã nguồn, không cài được trang điều khiển. Hãy dùng tệp trong thư mục [release/](release/), hoặc tự dựng bằng `build/build.sh` rồi chạy `dist/izz-immich.sh`.

## Mở trang từ Windows hoặc macOS

Trang chỉ nghe trong chính máy chủ (`127.0.0.1:8686`), không mở ra mạng. Muốn vào từ máy tính khác, bạn đi qua SSH.

Vì sao gõ `http://<IP-máy-chủ>:8686` không vào được: trình duyệt chỉ cấp khoá thiết bị cho địa chỉ `https` hoặc `localhost`, còn qua `http` thường thì mã PIN đi trên mạng mà không được che. Vì vậy có hai cách vào: đường hầm SSH hoặc Tailscale (xem bên dưới). Máy chủ có nhiều địa chỉ IP thì dùng đúng địa chỉ bạn vẫn `ssh` vào.

**Cách dễ nhất:** dán khối lệnh kết nối (Windows: PowerShell, macOS: Terminal). Khối này tạo khoá SSH riêng, cài công cụ lên máy chủ nếu chưa có, giữ đường nối và mở trang. Xem [client/README.vi.md](client/README.vi.md).

**Cách tự gõ:** trên máy tính của bạn, chạy rồi để yên cửa sổ đó, sau đó mở `http://127.0.0.1:8686`:

```bash
ssh -N -L 127.0.0.1:8686:127.0.0.1:8686 ten-dang-nhap@IP-may-chu
```

**Qua Tailscale** (mở được trên điện thoại): máy chủ cần đã đăng nhập Tailscale và bật HTTPS Certificates. Sau đó chạy trên máy chủ:

```bash
sudo izz-immich web tailscale
```

Trang sẽ ở `https://<tên-máy>.<tailnet>.ts.net:10443`. Bỏ đi bằng `sudo izz-immich web tailscale off`.

## Ghép thiết bị và mã PIN

Thiết bị mới phải ghép một lần. Lấy mã trên máy chủ rồi nhập vào trang:

```bash
sudo izz-immich web pair
```

- Mã dùng một lần, hết hạn sau 10 phút. Ai có mã này sẽ điều khiển được máy, đừng gửi cho ai.
- Thiết bị đã ghép được nhớ 30 ngày tính từ lần vào gần nhất. Lâu hơn thì ghép lại.
- Mỗi thiết bị gắn với đúng địa chỉ lúc ghép. Đổi cổng, đổi tên tailnet, hay chuyển giữa `127.0.0.1`, `localhost` và địa chỉ Tailscale đều phải ghép lại.
- Trình duyệt phải có WebCrypto. Trình duyệt quá cũ sẽ bị từ chối.

**Mã PIN** chỉ đặt được trong terminal, không đặt trên trang. Đặt lúc `web install`, đặt lại hoặc quên mã thì:

```bash
sudo izz-immich web pin-reset
sudo izz-immich web review    # xem các thay đổi lạ trên máy chủ và chấp nhận những thay đổi bình thường
```

Trang hỏi PIN khi cài Immich, cập nhật Immich, chọn ổ sao lưu, cập nhật công cụ và gỡ thiết bị khác. Sai 5 lần thì khoá 15 phút, lần sau khoá lâu gấp đôi. Ai cầm một thiết bị đã ghép và đang mở khoá vẫn xem được mọi thứ và làm được các việc nhẹ mà không cần PIN.

## Tắt, bật, kiểm tra, gỡ

```bash
sudo izz-immich web status    # trang có chạy tốt không
sudo izz-immich web off       # tắt trang, kể cả sau khi khởi động lại
sudo izz-immich web on        # bật lại
sudo izz-immich web remove    # gỡ trang, giữ ảnh, sao lưu và lịch sử
```

`web off` gỡ luôn địa chỉ Tailscale của trang, `web on` đặt lại. Khi trang tắt, cổng vẫn được giữ và chỉ hiện thông báo, nên chương trình khác không giả làm trang được. Nếu chuyện đó từng xảy ra, mọi thiết bị phải ghép lại. Bot Telegram chỉ được ra Internet và tới máy chủ DNS đang dùng: đổi mạng hoặc DNS thì chạy lại `sudo izz-immich telegram on`. Sao lưu và cảnh báo vẫn chạy khi trang tắt.

Cổng 8686 bận thì chọn cổng khác: `sudo izz-immich web install --port 8687`. Khi đó phải ghép lại thiết bị. Nếu đang mở qua Tailscale, chạy `web tailscale off` trước. Khối lệnh trong `client/` chỉ nối tới cổng 8686.

## Nút sửa lỗi

Trang nêu từng vấn đề, giải thích ngắn và, khi làm được an toàn, có nút xử lý: bật Docker, bật hoặc sửa Immich, dọn ổ (image cũ, nhật ký, bộ đệm apt), gắn lại ổ dữ liệu hay ổ sao lưu, bật lại lịch sao lưu, sao lưu ngay, kiểm tra bộ sao lưu, khôi phục thử, nối Tailscale. Trước khi làm, trang cho xem sẽ thay đổi gì. Làm xong công cụ đo lại, chưa đạt thì không báo thành công.

Trang không khôi phục, không xoá, không định dạng ổ, không hạ phiên bản và không sửa tường lửa. Với những việc đó, trang chỉ đưa lệnh để bạn chạy trong terminal.

Cài Immich lần đầu cũng làm được trên trang.

## Cảnh báo ra điện thoại

**Mặc định tắt.** Cần đã cài trang điều khiển. Cách dễ nhất: `sudo izz-immich`, chọn **Trang điều khiển, cảnh báo, bảo mật, cập nhật**, rồi **Cảnh báo ra điện thoại**. Ở đó thiết lập ntfy, gửi tin thử, tạm im, tắt, và mở menu của bot Telegram. Trang cho xem tình trạng bot Telegram ở mục Cài đặt, nhưng không đổi được.

### Bot Telegram

Bot báo khi có vấn đề và trả lời khi bạn hỏi. **Bot chỉ xem**, không có lệnh nào sửa, cập nhật hay khởi động lại máy.

```bash
sudo izz-immich telegram setup           # nối bot: tạo bằng @BotFather, dán token, ghép điện thoại
sudo izz-immich telegram pair            # thêm một người, ví dụ vợ hoặc chồng
sudo izz-immich telegram people          # ai đang được ghép; gỡ: telegram unpair N
sudo izz-immich telegram summary 07:00   # tóm tắt mỗi ngày, off để tắt (mặc định tắt)
sudo izz-immich telegram status          # bot có hoạt động không
sudo izz-immich telegram test            # gửi tin thử
sudo izz-immich telegram off             # tắt, on để bật lại, remove để gỡ và xoá token
```

Trong Telegram, bấm nút dưới tin nhắn hoặc gửi: `/tinhtrang`, `/loi`, `/saoluu`, `/odia`, `/capnhat`, `/tatthongbao 8`, `/batthongbao`, `/ngonngu`, `/trogiup`. Tên tiếng Anh (`/status`, `/issues`...) cũng dùng được. Mỗi người chọn ngôn ngữ riêng.

- Tin nào có số đo cũng ghi giờ đo. Số đo cũ quá 3 phút hoặc không đọc được thì bot nói KHÔNG RÕ.
- Chọn thêm loại thông báo: `telegram notify backup|security|jobs on|off`.
- Chỉ người đã ghép bằng mã dùng một lần mới được trả lời, và chỉ trong chat riêng. Người lạ và nhóm không nhận được gì.
- Tin nhắn đi qua và được lưu trên máy chủ của Telegram, không mã hoá đầu cuối. Tin không có ảnh, tên tệp, email, IP, mật khẩu, đường dẫn hay nhật ký. Nếu trang mở qua Tailscale, tin có địa chỉ Tailscale của trang.
- Bot chỉ nối ra ngoài, không mở cổng, chạy bằng người dùng riêng không có quyền quản trị.

### ntfy

Dùng [ntfy](https://ntfy.sh):

```bash
sudo python3 -I /opt/izz-immich/web/collector.py --setup-ntfy
sudo python3 -I /opt/izz-immich/web/collector.py --test-alert
```

Lệnh đầu in ra tên chủ đề, bạn đăng ký chủ đề đó trong ứng dụng ntfy. Ai biết tên chủ đề đều đọc được tin, nên giữ kín. Có thể đưa địa chỉ máy chủ ntfy riêng sau `--setup-ntfy`.

Tạm im hoặc tắt ntfy:

```bash
sudo python3 -I /opt/izz-immich/web/collector.py --mute 8      # im 8 giờ, 0 để bỏ im
sudo python3 -I /opt/izz-immich/web/collector.py --alerts-off
```

Tin ntfy là câu cố định kèm mã lỗi, không có tên máy, địa chỉ hay đường dẫn. Với cả hai cách, một lỗi phải thấy 3 lần đo liên tiếp mới báo, còn lỗi thì nhắc lại mỗi ngày, hết thì báo đã ổn. Máy chủ tắt hẳn thì không có gì gửi tin cho bạn.

## Sao lưu

Thiết lập trong trang (mục Sao lưu) hoặc trong menu. Ổ sao lưu phải đã định dạng ext4, xfs hoặc btrfs. Lịch chạy mỗi đêm lúc 03:17.

Mỗi lần sao lưu gồm database, ảnh và video, cấu hình.

- **Giữ bản cũ:** ảnh đã xoá trong Immich vẫn còn trên ổ sao lưu. Tệp bị thay đổi thì bản cũ được chuyển vào `versions/` trước khi chép bản mới. Ảnh gốc cũ không bao giờ tự xoá. Bộ database cũ hơn 14 ngày được dọn, nhưng luôn giữ 3 bộ tốt mới nhất.
- **Thay đổi bất thường:** hơn 20 ảnh gốc bị sửa hay biến mất, số ảnh hoặc người dùng tụt mạnh, thì công cụ giữ mọi thứ, không xoá gì và báo cho bạn. Nếu chính bạn làm: vào menu, **Kiểm tra bản sao lưu**, chọn chấp nhận (hoặc `sudo /usr/local/bin/izz-immich-backup.sh accept`). Nếu không phải, đừng chấp nhận và đừng xoá gì.
- **Kiểm mã băm:** mỗi đêm đọc lại một phần ổ sao lưu (khoảng 20 phút). Muốn đọc toàn bộ thì chọn kiểm tra bộ sao lưu trên trang hoặc trong menu.
- **Khôi phục thử:** mỗi tháng nạp bản database mới nhất vào một database tạm, không nối mạng, rồi đếm ảnh, người dùng và tìm tệp ảnh. Thiếu chỗ thì bỏ qua và báo. Menu và trang cho chạy ngay. Khôi phục thử không đạt, có tệp hỏng hay có thay đổi bất thường đều hiện ở màn hình chính của menu.
- **Bản rút khỏi máy:** cắm ổ thứ ba, vào menu, **Kiểm tra bản sao lưu**, chọn chép bản rút khỏi máy. Hoặc chạy lệnh dưới để xem UUID, rồi chạy lại kèm UUID. Chép xong thì rút ra, cất nơi khác. Công cụ không định dạng ổ. Quá 35 ngày chưa chép sẽ được nhắc.

```bash
sudo /usr/local/bin/izz-immich-backup.sh offline
sudo /usr/local/bin/izz-immich-backup.sh offline <UUID>
```

**Ổ sao lưu chứa mật khẩu database, vị trí GPS trong ảnh và dữ liệu khuôn mặt.** Công cụ không mã hoá ổ. Ai cầm ổ là đọc được. Muốn mã hoá, dùng LUKS (ví dụ bằng ứng dụng Disks) và mở khoá trước khi dùng.

Sao lưu không phải ảnh chụp tại một thời điểm: database được lưu trước, ảnh chép sau.

## Khôi phục

Chỉ làm trong terminal, và không chạy trong phiên SSH thường. Mở `tmux` trước để rớt mạng không làm database bị nạp dở:

```bash
tmux new -s izz
sudo izz-immich
```

Vào chế độ nâng cao, "Sao lưu & khôi phục", "Khôi phục từ một bộ sao lưu". Database cũ được giữ lại để quay về nếu khôi phục lỗi.

## Cập nhật

**Immich:** bấm trên trang (cần PIN) hoặc chọn trong menu. Công cụ sao lưu mới và đầy đủ trước, rồi mới nâng, rồi kiểm lại. Nếu bản mới đã chạy mà kiểm không đạt, công cụ không tự hạ phiên bản; hãy dùng Sửa lỗi. Nên dùng Immich từ v3.4.3, bản vá một lỗi cho phép chạy mã qua tệp tải lên.

**izz-immich:** tự cập nhật đang **tắt** vì bản này chưa có khoá kiểm chữ ký. Muốn lên bản mới, tải như mục "Cài đặt" rồi chạy `sudo bash izz-immich.sh web install`. Xem [docs/SIGNING.md](docs/SIGNING.md).

**Đang dùng v3.x:** sau khi lên v4, mở `sudo izz-immich` một lần để tác vụ sao lưu được thay bằng bản mới.

## Lên Immich v4

Bấm trên trang Cập nhật (cần PIN) hoặc chọn **Cập nhật Immich** trong menu. Máy cần đang chạy Immich v3.4.3 trở lên.

Công cụ sao lưu, khôi phục thử đúng bản đó, rồi mới nâng và đếm lại ảnh, người dùng, album. **Lên v4 rồi không quay lại v3 được**, trừ khi khôi phục bản sao lưu. Ứng dụng Immich trên mọi điện thoại phải từ v3 trở lên. Cài mới vẫn bắt đầu ở v3. Chuyển database sang PostgreSQL 19 là bước riêng, không bắt buộc, chỉ có trong menu terminal.

## Kiểm tra dấu hiệu bất thường

Công cụ xem một số thứ hay bị lợi dụng: tài khoản lạ có quyền root, `ld.so.preload`, chương trình chạy từ thư mục tạm, Docker API mở, container đặc quyền lạ. Nó cũng xem phần mềm có chờ vá không. Công cụ chỉ đọc và báo, không xoá gì.

**Không thấy gì không có nghĩa là máy sạch.** Kẻ đã chiếm quyền root có thể giấu được.

Thấy dấu hiệu đáng ngờ thì công cụ từ chối cài trang điều khiển.

**Mốc so sánh:** khi chưa có mốc, công cụ không biết khoá SSH, dịch vụ hay cổng nào là mới, nên trang báo "Chưa kiểm được đủ" và lúc cài bạn được hỏi xem lại. Muốn lưu mốc: trong menu chọn **Kiểm tra dấu hiệu bất thường**, đọc kết quả, rồi gõ `luu`. Chỉ lưu trên máy bạn tin là sạch. Máy đang đáng ngờ thì công cụ không cho lưu, trừ khi bạn gõ xác nhận riêng. Sau khi chính bạn thêm dịch vụ, khoá, hoặc cập nhật công cụ, hãy xem lại và lưu mốc mới.

## Menu trong terminal

`sudo izz-immich` có chế độ đơn giản và nâng cao, tiếng Việt và tiếng Anh. Đổi ngôn ngữ ở mục **Đổi ngôn ngữ / Change language**. Ngoài những việc trên, menu còn: cài, tắt, bật, gỡ trang điều khiển và tạo mã ghép, nhập ảnh từ ổ cứng ngoài (APFS, NTFS, exFAT, ext4, btrfs, ổ Synology; chỉ đọc), cấu hình GPU (NVIDIA, Intel, AMD), chỉ cho truy cập Immich qua Tailscale, sửa lỗi, chuyển sang máy khác, chẩn đoán.

## Giới hạn đã biết

- Bản này mới được dùng thật trên một máy chủ. Phần cứng khác có thể gặp lỗi chưa biết, hãy giữ sao lưu.
- Chưa tự cập nhật được (chưa có khoá ký).
- Cảnh báo thiết lập trong menu hoặc bằng lệnh. Trang chưa cho biết ntfy đang bật hay tắt.
- Tin ntfy viết bằng cả hai ngôn ngữ.
- Không khôi phục được từ trang điều khiển.
- Mỗi lúc trang chỉ chạy một việc.
- Từ Immich v4 muốn về v3 phải khôi phục bản sao lưu.
- "Hoàn tác" chế độ chỉ Tailscale trả `docker-compose.yml` về bản chụp trước đó, nên chỉnh sửa sau này sẽ mất.

## Đường dẫn chính

| Mục đích | Đường dẫn |
|---|---|
| Immich | `/opt/immich-app` |
| Trạng thái của công cụ | `/var/lib/izz-immich` |
| Nhật ký | `/var/log/izz-immich.log` |
| Ổ sao lưu | `/mnt/immich-backup` |
| Trang điều khiển | `/opt/izz-immich` |

## Giấy phép

MIT. Xem [LICENSE](LICENSE). Tác giả: **DHD@VOZ**
