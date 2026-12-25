# Điều khiển máy chủ từ Windows hoặc macOS

[English](README.md)

Máy chủ Ubuntu không cần màn hình sau lần cài đầu. Bạn dán một khối lệnh trên máy tính của mình, trang điều khiển tự mở.

## Chuẩn bị (một lần, tại máy chủ)

1. Khi cài Ubuntu Server, chọn **Install OpenSSH server**.
2. Gõ hai lệnh sau và chụp lại kết quả:
   ```
   hostname -I
   ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
   ```
   Lệnh đầu cho địa chỉ IP. Lệnh sau cho chuỗi `SHA256:...` (dấu vân tay của máy chủ).
3. Nên đặt IP cố định cho máy chủ trong trang quản trị router (DHCP reservation).

Nếu `hostname -I` in ra nhiều địa chỉ, dùng đúng địa chỉ bạn vẫn `ssh` vào. Gõ `http://<IP-máy-chủ>:8686` vào trình duyệt sẽ không vào được: trình duyệt chỉ cấp khoá thiết bị cho địa chỉ `https` hoặc `localhost`, còn qua `http` thường thì mã PIN đi trên mạng mà không được che. Có hai cách vào: đường hầm SSH bên dưới, hoặc [Tailscale](../README.vi.md).

## Kết nối

Lấy khối lệnh ở **trang phát hành** (khối ở đó đã điền phiên bản và mã SHA-256). Tệp trong thư mục này chưa được điền nên sẽ từ chối chạy. `build/build.sh` ghi bản đã điền vào `dist/client/`.

Khối lệnh nói tiếng Việt khi máy của bạn dùng tiếng Việt, còn lại là tiếng Anh. Muốn tự chọn: đặt biến `IZZ_LANG` là `vi` hoặc `en` trước khi dán.

| Máy của bạn | Tệp | Cách dùng |
|---|---|---|
| Windows 10, 11 | `connect.ps1` | Mở PowerShell (không cần quyền quản trị), dán cả khối |
| macOS, Linux | `connect.sh` | Mở Terminal, dán cả khối. Lần sau: `bash ~/.ssh/izz-immich-connect.sh` |

Lần đầu khối lệnh sẽ:

1. Hỏi IP và tên đăng nhập.
2. Tạo khoá SSH riêng cho máy chủ này.
3. Yêu cầu bạn nhập **toàn bộ** dấu vân tay `SHA256:...`, lấy từ màn hình máy chủ (dán được). Không khớp thì dừng.
4. Hỏi mật khẩu Ubuntu để chép khoá.
5. Cài công cụ trên máy chủ. Mã SHA-256 không khớp thì không cài gì.
6. Mở trang điều khiển ở `http://127.0.0.1:8686/` và Immich ở `http://127.0.0.1:2283/`.

Lần sau dán lại khối đó rồi bấm Enter hai lần. Giữ cửa sổ mở. Mất mạng thì nó tự nối lại. Đóng cửa sổ chỉ ngắt kết nối, việc trên máy chủ vẫn chạy.

Công cụ chỉ ghi các tệp `izz-immich*` và `izz_immich*` trong thư mục `.ssh`. Tệp `~/.ssh/config` của bạn không bị sửa.

## Chép ảnh lên máy chủ

Dùng `copy-photos.ps1` hoặc `copy-photos.sh` sau khi đã kết nối được một lần. Ảnh nằm trong `~/izz-inbox/` trên máy chủ, từng tệp được đối chiếu SHA-256. Sau đó chọn **Nhập một thư mục** trong izz-immich. Ảnh gốc trên máy bạn không bị đổi. Hộp chuyển ảnh chiếm thêm dung lượng cho tới khi bạn tự dọn.

Ảnh trên điện thoại thì dùng ứng dụng Immich.

## Tắt đăng nhập bằng mật khẩu

`disable-password.ps1` hoặc `disable-password.sh`. Khối này đặt hẹn giờ quay lui trước, rồi mới đổi cấu hình, rồi thử đăng nhập lại bằng khoá. Không thử được thì sau 10 phút (hoặc ngay khi máy chủ khởi động lại) mật khẩu được bật lại.

Sau khi tắt, nếu mất khoá trên máy tính này thì bạn phải dùng màn hình và bàn phím của máy chủ.

## Lưu ý khi dùng Tailscale

Khoá của máy chủ trên Tailscale mặc định hết hạn sau 180 ngày. Vào trang quản trị Tailscale, chọn máy chủ, bấm **Disable key expiry**.

## Gặp lỗi

- **HOST IDENTIFICATION HAS CHANGED:** thường do cài lại máy chủ. Kiểm tra đúng là máy của bạn, rồi xoá tệp `.ssh/izz-immich.known_hosts` và chạy lại.
- **Cổng đang bận:** còn một cửa sổ kết nối cũ, hoặc máy này đang chạy Immich. Đóng nó rồi chạy lại.
- **Windows thiếu ssh:** Settings > Optional features > thêm **OpenSSH Client**.
