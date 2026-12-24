# Chữ ký bản phát hành / Release signing

## Tiếng Việt

Công cụ chỉ tự cập nhật khi tệp `izz-immich.sh` có chữ ký của bạn. Ai chiếm được GitHub hay trang tải cũng không tạo được chữ ký đó, miễn là khoá riêng không nằm trên máy nối mạng.

**Hiện trạng:** `SU_PUBLIC_KEYS` trong `lib/60-selfupdate.sh` đang để trống. Khi còn trống, tự cập nhật tắt và công cụ nói rõ điều đó. Chỉ bạn được tạo khoá.

### 1. Tạo hai khoá (một lần)

Dùng một máy sạch, đã rút mạng. Không dùng máy chủ ảnh, và không dùng máy từng bị nghi có mã độc.

```bash
ssh-keygen -t ed25519 -C izz-immich-release-1 -f izz-release-1
ssh-keygen -t ed25519 -C izz-immich-release-2 -f izz-release-2
```

Đặt mật khẩu khác nhau cho mỗi khoá. Khoá 1 dùng hằng ngày, khoá 2 để dành.

### 2. Sao lưu

- Khoá 1: hai USB, cất ở hai nơi.
- Khoá 2: một USB riêng, cất khác nơi với khoá 1.
- Mật khẩu: ghi giấy hoặc trình quản lý mật khẩu, không để cùng USB.
- Thử đọc lại từng bản: `ssh-keygen -y -f <tệp khoá>` phải in ra đúng khoá công khai.
- Không đưa khoá riêng lên GitHub, GitHub Actions, đám mây, email hay chat.

### 3. Đưa khoá công khai vào công cụ

Chép nội dung hai tệp `.pub`, mỗi khoá một dòng:

```bash
SU_PUBLIC_KEYS="ssh-ed25519 AAAA... izz-immich-release-1
ssh-ed25519 AAAA... izz-immich-release-2"
```

Đăng cùng hai dòng này ở README và trang tải, để người dùng đối chiếu được.

### 4. Ký mỗi bản phát hành

1. `build/build.sh`, rồi chạy bộ kiểm thử trên `dist/izz-immich.sh`.
2. Chép kho mã và `dist/` sang máy ngoại tuyến. Đối chiếu SHA-256 in ra ở hai máy.
3. `build/sign.sh /đường/dẫn/izz-release-1`
4. Đăng ba tệp vào bản phát hành GitHub `vX.Y.Z`: `izz-immich.sh`, `izz-immich.sh.sig`, `SHA256SUMS`. Các khối kết nối trong `dist/client/` cũng lấy từ đúng lần dựng này: chúng chứa SHA-256 của tệp vừa ký.

Dựng lại thì phải ký lại: `build.sh` xoá chữ ký cũ.

### 5. Thay khoá

- **Mất khoá 1, không lộ:** ký bằng khoá 2, vì mọi máy đã tin khoá 2. Trong bản đó, bỏ khoá 1 và thêm khoá dự phòng mới.
- **Khoá 1 bị lộ:** làm như trên ngay, và báo công khai. Máy chưa cập nhật vẫn tin khoá 1, nên hãy yêu cầu người dùng cập nhật sớm. Tự cập nhật không chữa được một máy đã nhận bản giả.
- **Mất cả hai khoá:** không cập nhật tự động được nữa. Người dùng phải tải tay một bản có khoá mới.

### Chữ ký không bảo vệ điều gì

Lần tải đầu tiên: khi đó máy chưa có khoá để kiểm. Người dùng đối chiếu SHA-256 từ hai nơi, GitHub và trang tải.

## English

The tool updates itself only when `izz-immich.sh` carries your signature. Whoever takes over GitHub or the download page cannot make one, as long as the private key is not on a connected machine.

**Today** `SU_PUBLIC_KEYS` in `lib/60-selfupdate.sh` is empty. While it is, self-update is off and the tool says so. Only the project owner creates the keys.

1. **Create two keys** on a clean machine without network (commands above), each with its own passphrase. Key 1 is for daily use, key 2 is the reserve.
2. **Back up**: key 1 on two USB sticks in two places, key 2 on another stick elsewhere, passphrases apart from them. Test each copy with `ssh-keygen -y -f <key file>`. Never upload a private key, nor use it in GitHub Actions.
3. **Embed** both public keys in `SU_PUBLIC_KEYS`, one per line. Publish the same lines in the README and on the download page.
4. **Sign each release**: `build/build.sh`, test, move to the offline machine, compare the SHA-256, `build/sign.sh <key 1>`. Publish `izz-immich.sh`, `izz-immich.sh.sig` and `SHA256SUMS` under the tag `vX.Y.Z`. Take the connect blocks from `dist/client/` of the same build: they hold the SHA-256 of the signed file.
5. **Replace a key**: sign with key 2, which every machine already trusts, and in that release drop key 1 and add a new reserve. If key 1 leaked, announce it: machines that have not updated still trust it. If both are lost, users must download a new version by hand.

A signature does not protect the very first download: that machine has no key yet. Compare the SHA-256 from GitHub and from the download page.

## Kỹ thuật / Details

`ssh-keygen -Y`, danh tính / identity `release@izz-immich`, không gian tên / namespace `izz-immich-release`. Số phiên bản nằm trong tệp đã ký; bản cũ hơn bị từ chối dù chữ ký đúng. / The version number is inside the signed file; an older version is refused even with a valid signature.
