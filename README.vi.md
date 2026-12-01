# Android Device Hub

[English](README.md) · [Tiếng Việt](README.vi.md)

Ứng dụng macOS để xem và điều khiển **nhiều điện thoại Android thật trong một cửa sổ**, thay vì mở một cửa sổ scrcpy cho mỗi máy.

Chọn máy ở sidebar, bấm **Start**, màn hình máy hiện ở vùng chính. Các máy đã Start vẫn tiếp tục stream ngầm khi bạn chuyển qua lại.

## Ảnh minh họa

> Ảnh minh họa giao diện (tạo bằng AI, tên máy và nội dung màn hình là dữ liệu mẫu), không phải ảnh chụp từ điện thoại thật.

| Chọn máy và bấm Start | Màn hình máy đang stream | Hiển thị mọi ứng dụng |
|---|---|---|
| ![Màn hình chờ](docs/images/start.png) | ![Màn hình stream](docs/images/mirror.png) | ![Màn hình cài đặt](docs/images/settings.png) |

## Tính năng

- Danh sách máy theo thời gian thực qua USB hoặc Wi-Fi, có tìm kiếm.
- Hiển thị màn hình ngay trong app (H.264, hệ thống giải mã bằng VideoToolbox).
- Điều khiển bằng chuột, trackpad, bàn phím: chạm, kéo, cuộn, pinch, gõ chữ (gõ tiếng Việt Telex được).
- Đồng bộ clipboard: `Cmd+C` / `Cmd+X` lấy từ máy, `Cmd+V` dán từ Mac.
- Thanh công cụ: Back, Home, Recents, chụp ảnh (PNG), quay video (MP4), zoom, Stop.
- Menu thiết bị: Nguồn, Âm lượng, Thông báo, Cài đặt nhanh, Xoay, Tắt màn hình, Giữ máy không ngủ, Hiện dấu chạm.
- Kéo file `.apk` vào máy để cài (nhiều file cùng lúc được cài như split APK). File khác được đẩy vào `/sdcard/Download`.
- Wi-Fi: kết nối bằng `IP:cổng`, ghép nối bằng mã (Android 11 trở lên), hoặc chuột phải máy USB rồi chọn **Switch to Wi-Fi**.
- Giới hạn video trong Settings: kích thước tối đa, bitrate, FPS tối đa.

## Yêu cầu

- macOS 26 trở lên.
- `adb` và `scrcpy` cài bằng Homebrew. App dùng file `scrcpy-server` đi kèm scrcpy, không đóng gói sẵn.

```bash
brew install scrcpy android-platform-tools
```

- Trên mỗi máy: bật **Tùy chọn nhà phát triển → Gỡ lỗi USB**. Chấp nhận hộp thoại RSA ở lần kết nối đầu.
- Xiaomi / Redmi (MIUI/HyperOS): bật thêm **Gỡ lỗi USB (Cài đặt bảo mật)**, nếu không máy sẽ bỏ qua thao tác chạm.

## Cài đặt

Chưa có bản build sẵn. Hãy tự build bằng Xcode 26 trở lên và [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```bash
brew install xcodegen
git clone git@github.com:ThuanPx/android-device-hub.git
cd android-device-hub
xcodegen generate
xcodebuild -scheme AndroidDeviceHub -destination 'platform=macOS' build
```

Mở project bằng `open AndroidDeviceHub.xcodeproj` để chạy từ Xcode.

## Cách dùng

1. Cắm điện thoại (hoặc kết nối Wi-Fi) rồi mở app.
2. Bấm **▶** ở dòng máy, hoặc chọn máy rồi bấm **Start**.
3. Dùng chuột trên màn hình như ngón tay. Bấm vào màn hình một lần trước khi gõ phím.
4. Dùng thanh công cụ và menu `…` cho phím điều hướng, chụp ảnh, quay video và các tùy chọn máy.
5. Bấm **■** để dừng. Khi dừng, app trả lại các cài đặt đã đổi trên máy (Stay Awake, Show Touches, nguồn màn hình).

| Thao tác | Kết quả |
|---|---|
| Bấm / kéo chuột trái | Chạm / vuốt, giữ để nhấn giữ |
| Lăn chuột / cuộn hai ngón | Cuộn |
| Pinch trên trackpad | Phóng to thu nhỏ trên máy |
| Chữ, số | Gõ vào ô đang focus |
| `Return`, `Delete`, `Tab`, mũi tên | Enter, xóa lùi, Tab, phím điều hướng |
| `Esc` | Back |
| `Cmd+C`, `Cmd+X`, `Cmd+V` | Copy / cắt từ máy, dán từ Mac |

### Settings (`Cmd+,`)

| Mục | Mặc định |
|---|---|
| Đường dẫn adb | `/opt/homebrew/bin/adb` |
| Đường dẫn scrcpy-server | `/opt/homebrew/share/scrcpy/scrcpy-server` |
| Max size / Bit rate / Max FPS | mặc định của máy / 8 Mbps / không giới hạn |

Tùy chọn video áp dụng ở lần **Start** kế tiếp.

## Xử lý sự cố

- **Không thấy máy:** kiểm tra cáp USB và Gỡ lỗi USB, rồi chạy `adb devices`. Trạng thái "unauthorized" nghĩa là chưa chấp nhận hộp thoại trên máy.
- **"adb unavailable":** đặt đúng đường dẫn adb trong Settings.
- **Start báo lỗi phiên bản:** app dùng giao thức scrcpy **4.1**. Cài đúng bản scrcpy (`scrcpy --version`) hoặc trỏ Settings tới `scrcpy-server` bản 4.1.
- **Chạm không ăn trên Xiaomi:** bật *Gỡ lỗi USB (Cài đặt bảo mật)*.
- **Gõ ký tự ngoài ASCII:** chữ được đưa qua clipboard của máy rồi dán, nên clipboard trên máy bị ghi đè.
- **Không có âm thanh:** chưa hỗ trợ truyền âm thanh.

## Ghi công

Dự án này không thể có nếu thiếu **[scrcpy](https://github.com/Genymobile/scrcpy)** của Genymobile và Romain Vimont, theo giấy phép Apache 2.0. Android Device Hub chạy `scrcpy-server` chính thức trên điện thoại và tự viết client cho giao thức scrcpy. Cảm ơn các tác giả và người đóng góp scrcpy vì server mã nguồn mở và tài liệu giao thức.

Android Device Hub là dự án độc lập, không liên kết hay được Genymobile bảo trợ. Android là nhãn hiệu của Google LLC.

## Giấy phép

[MIT](LICENSE) © 2026 ThuanPx
