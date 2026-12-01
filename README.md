# Android Device Hub

[English](README.md) · [Tiếng Việt](README.vi.md)

A native macOS app that shows and controls **all your real Android phones in one window**, instead of one scrcpy window per device.

Pick a device in the sidebar, press **Start**, and its screen appears in the main pane. Started devices keep streaming in the background while you switch between them.

## Screenshots

> Illustrations of the interface (AI-generated, with placeholder device names and sample screen content), not captures of a real phone.

| Pick a device and press Start | Live mirrored screen | Mirroring any app |
|---|---|---|
| ![Start screen](docs/images/start.png) | ![Mirrored screen](docs/images/mirror.png) | ![Mirrored settings](docs/images/settings.png) |

## Features

- Live device list over USB or Wi-Fi, with search.
- Mirror the screen inside the app (H.264, decoded by the system with VideoToolbox).
- Control the phone with mouse, trackpad and keyboard: tap, drag, scroll, pinch, typing (Vietnamese Telex works).
- Clipboard sync: `Cmd+C` / `Cmd+X` copy from the phone, `Cmd+V` pastes from the Mac.
- Toolbar: Back, Home, Recents, screenshot (PNG), screen recording (MP4), zoom, Stop.
- Device menu: Power, Volume, Notifications, Quick Settings, Rotate, Screen Off, Stay Awake, Show Touches.
- Drag an `.apk` onto a device to install it (several files are installed as split APKs). Any other file is pushed to `/sdcard/Download`.
- Wi-Fi: connect by `IP:port`, pair with a code (Android 11+), or right-click a USB device and choose **Switch to Wi-Fi**.
- Video limits in Settings: max size, bit rate, max FPS.

## Requirements

- macOS 26 or later.
- `adb` and `scrcpy` installed with Homebrew. The app uses the `scrcpy-server` file shipped with scrcpy and does not bundle it.

```bash
brew install scrcpy android-platform-tools
```

- On each phone: enable **Developer options → USB debugging**. Accept the RSA prompt on first connection.
- Xiaomi / Redmi (MIUI/HyperOS): also enable **USB debugging (Security settings)**, otherwise touch input is ignored.

## Install

There is no prebuilt release yet. Build it with Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```bash
brew install xcodegen
git clone git@github.com:ThuanPx/android-device-hub.git
cd android-device-hub
xcodegen generate
xcodebuild -scheme AndroidDeviceHub -destination 'platform=macOS' build
```

Open the project with `open AndroidDeviceHub.xcodeproj` to run it from Xcode.

## Usage

1. Plug in your phones (or connect over Wi-Fi) and open the app.
2. Press **▶** on a device row, or select it and press **Start**.
3. Use the mouse on the mirrored screen like a finger. Click the screen once before typing.
4. Use the toolbar and the `…` menu for navigation keys, screenshot, recording and device options.
5. Press **■** to stop. Stopping restores the settings the app changed on the phone (Stay Awake, Show Touches, screen power).

| Input | Result |
|---|---|
| Left click / drag | Tap / swipe, long press by holding |
| Scroll wheel / two-finger scroll | Scroll |
| Pinch on trackpad | Pinch zoom on the phone |
| Letters, numbers | Typed into the focused field |
| `Return`, `Delete`, `Tab`, arrows | Enter, Backspace, Tab, D-pad |
| `Esc` | Back |
| `Cmd+C`, `Cmd+X`, `Cmd+V` | Copy / cut from phone, paste from Mac |

### Settings (`Cmd+,`)

| Setting | Default |
|---|---|
| adb path | `/opt/homebrew/bin/adb` |
| scrcpy-server path | `/opt/homebrew/share/scrcpy/scrcpy-server` |
| Max size / Bit rate / Max FPS | device default / 8 Mbps / unlimited |

Video options apply on the next **Start**.

## Troubleshooting

- **No devices listed:** check the USB cable and USB debugging, then run `adb devices`. "unauthorized" means the prompt on the phone has not been accepted.
- **"adb unavailable":** set the correct adb path in Settings.
- **Start fails with a version error:** the app speaks scrcpy **4.1**. Install the matching scrcpy (`scrcpy --version`) or point Settings to a 4.1 `scrcpy-server`.
- **Touch does nothing on Xiaomi:** turn on *USB debugging (Security settings)*.
- **Non-ASCII text:** typing goes through the phone clipboard, so the phone clipboard is overwritten.
- **No audio:** audio forwarding is not supported.

## Credits

This project would not exist without **[scrcpy](https://github.com/Genymobile/scrcpy)** by Genymobile and Romain Vimont, licensed under the Apache License 2.0. Android Device Hub runs the official `scrcpy-server` on the phone and implements its own client for the scrcpy protocol. Thanks to the scrcpy authors and contributors for the open-source server and protocol documentation.

Android Device Hub is an independent project and is not affiliated with or endorsed by Genymobile. Android is a trademark of Google LLC.

## License

[MIT](LICENSE) © 2026 ThuanPx
